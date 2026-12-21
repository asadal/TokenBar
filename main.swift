import Cocoa
import SwiftUI
import ServiceManagement

// Work in screen coordinates, including displays with negative origins.
func panelRect(anchor:NSRect, visible:NSRect, height:CGFloat) -> NSRect {
    let top=floor(min(anchor.minY,visible.maxY))-6
    let width:CGFloat=360
    let x=max(visible.minX+6,min(floor(anchor.midX-width/2),visible.maxX-width-6))
    let h=min(ceil(height),max(0,top-visible.minY-6))
    return NSRect(x:x,y:top-h,width:width,height:h)
}

final class MenuPanel:NSPanel {
    override var canBecomeKey:Bool { true }
    override func cancelOperation(_ sender:Any?) { orderOut(nil) }
}

struct PanelBody:View {
    @ObservedObject var model:Meter
    var body:some View {
        ViewThatFits(in:.vertical) {
            Dashboard(model:model)
            ScrollView { Dashboard(model:model) }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius:15,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.primary.opacity(0.12)))
    }
}


struct Sample: Decodable {
    let count: String
    let daily: [Int?]
    let limits: [String]
    var total: Int? {
        let values = daily.compactMap { $0 }
        return values.isEmpty ? nil : values.reduce(0,+)
    }
}
// The local envelope also contains the Codex fallback snapshot. Swift does
// not interpret it; the original JSON is sent to the quota-only process.
struct LocalResult: Decodable {
    let samples: [Sample]
}

func refreshedSamples(days:Int, online:Bool,
    collect:([String],Data?) -> Data?, publishLocal:([Sample]) -> Void) -> [Sample] {
    let decoder=JSONDecoder()
    guard let data=collect(["--"+String(days),"--local-snapshot"],nil),
          let local=try? decoder.decode(LocalResult.self,from:data),
          local.samples.count==3 else {
        publishLocal([])
        return []
    }
    publishLocal(local.samples)
    guard online else { return local.samples }

    let result=collect(["--quota-only","--snapshot-stdin"],data)
    let limits=result.flatMap { try? decoder.decode([[String]].self,from:$0) }
    guard let limits=limits,limits.count==local.samples.count else {
        return local.samples.map { Sample(count:$0.count,daily:$0.daily,limits:["조회 실패"]) }
    }
    // The online response can never replace counts or chart data.
    return zip(local.samples,limits).map { pair in
        Sample(count:pair.0.count,daily:pair.0.daily,limits:pair.1)
    }
}

func collectMeter(_ arguments:[String], _ input:Data?) -> Data? {
    let p=Process()
    p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
    guard let path=Bundle.main.path(forResource:"meter",ofType:"py") else {return nil}
    p.arguments=["-I",path]+arguments
    var env=ProcessInfo.processInfo.environment
    env["PATH"]=NSHomeDirectory()+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    p.environment=env
    let pipe=Pipe()
    let inputPipe=input.map { _ in Pipe() }
    if let inputPipe=inputPipe {
        p.standardInput=inputPipe
    } else {
        p.standardInput=FileHandle.nullDevice
    }
    p.standardOutput=pipe
    p.standardError=FileHandle.nullDevice
    do {
        try p.run()
        if let input=input,let inputPipe=inputPipe {
            // Only three small chart rows and the fallback snapshot are sent.
            let writer=inputPipe.fileHandleForWriting
            do { try writer.write(contentsOf:input) }
            catch { try? writer.close(); p.waitUntilExit(); return nil }
            try writer.close()
        }
        let data=pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus==0 ? data : nil
    } catch {return nil}
}

struct Limit {
    let label: String
    let remaining: Double?
    let reset: String
    init(_ raw: String) {
        let fields = raw.components(separatedBy:"% 남음")
        if fields.count == 2, let split = fields[0].lastIndex(of:" "),
           let value = Double(fields[0][fields[0].index(after:split)...]), value.isFinite {
            label = String(fields[0][..<split]).trimmingCharacters(in:.whitespaces)
            remaining = max(0,min(100,value))
            reset = fields[1]
        } else { label = raw; remaining = nil; reset = "" }
    }
}
// Template artwork follows the system menu bar appearance.
let tokenBarGlyph: NSImage = {
    let image=NSImage(size:NSSize(width:18,height:18),flipped:false) { _ in
        NSColor.black.setFill()
        for (i,h) in [11,15,8].enumerated() {
            let rect=NSRect(x:1+6*i,y:2,width:4,height:h)
            NSBezierPath(roundedRect:rect,xRadius:2,yRadius:2).fill()
        }
        return true
    }
    image.isTemplate=true
    image.accessibilityDescription="TokenBar"
    return image
}()

let names = ["Codex", "Claude Code", "Antigravity (agy)"]
let colors: [Color] = [.teal, .orange, .blue]
let links = ["https://chatgpt.com/codex/settings/usage","https://claude.ai/settings/usage","https://antigravity.google/"]
func compact(_ n:Int) -> String {
    n >= 1000000 ? String(format:"%.2fM",Double(n)/1e6) :
    n >= 1000 ? String(format:"%.1fK",Double(n)/1e3) : String(n)
}
final class Meter: ObservableObject {
    let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    let panel=MenuPanel(contentRect:NSRect(x:0,y:0,width:360,height:400),
        styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    private var measure:NSHostingView<Dashboard>!
    private var outside:Any?
    @Published var loginStatus=SMAppService.mainApp.status
    @Published var loginError:String?
    var loginRequested:Bool {loginStatus == .enabled || loginStatus == .requiresApproval}
    func syncLogin() { loginStatus=SMAppService.mainApp.status }
    func setLogin(_ value:Bool) {
        loginError=nil
        syncLogin()
        guard value != loginRequested else {return}
        do {
            if value {try SMAppService.mainApp.register()}
            else {try SMAppService.mainApp.unregister()}
        } catch {
            loginError="로그인 항목 변경 실패 · "+error.localizedDescription
        }
        syncLogin()
        if value && !loginRequested && loginError==nil {
            loginError="자동 실행 등록을 확인할 수 없습니다. 로그인 항목 설정 열기 ↗"
        }
        repositionSoon()
    }
    @Published var busy = false
    @Published var online = UserDefaults.standard.object(forKey:"online") as? Bool ?? true
    @Published var days = UserDefaults.standard.object(forKey:"days") as? Int ?? 7
    @Published var onlyIcon = UserDefaults.standard.bool(forKey:"onlyIcon")
    @Published var rows: [Sample] = []
    @Published var last = ""
    var timer: Timer?
    var version = 0
    var sum: Int { rows.compactMap(\.total).reduce(0,+) }
    var known: Bool { rows.contains { $0.total != nil } }
    var period: String { days == 1 ? "오늘" : "최근 "+String(days)+"일" }
    func start() {
        if ![1,7,30].contains(days) { days=7 }
        item.button?.image = tokenBarGlyph
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(show)
        panel.isOpaque=false
        panel.backgroundColor = .clear
        panel.hasShadow=true
        panel.isReleasedWhenClosed=false
        panel.hidesOnDeactivate=false
        panel.isMovable=false
        panel.level = .floating
        panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary,.transient]
        let host=NSHostingView(rootView:PanelBody(model:self))
        host.sizingOptions=[]
        panel.contentView=host
        measure=NSHostingView(rootView:Dashboard(model:self))
        let center=NotificationCenter.default
        center.addObserver(forName:NSWindow.didResignKeyNotification,object:panel,queue:.main) { [weak self] _ in
            self?.panel.orderOut(nil)
        }
        center.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main) { [weak self] _ in
            self?.panel.orderOut(nil)
        }
        center.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
            self?.syncLogin()
            self?.repositionSoon()
        }
        outside=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] _ in
            if self?.panel.isVisible == true { self?.panel.orderOut(nil) }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval:300,repeats:true) { [weak self] _ in self?.refresh() }
    }
    func anchor() -> (NSRect,NSRect)? {
        guard let button=item.button,let window=button.window,let screen=window.screen else {return nil}
        let icon=window.convertToScreen(button.convert(button.bounds,to:nil))
        return (icon,screen.visibleFrame)
    }
    @discardableResult func position() -> Bool {
        guard let (icon,visible)=anchor() else {return false}
        measure.layoutSubtreeIfNeeded()
        let frame=panelRect(anchor:icon,visible:visible,height:measure.fittingSize.height)
        guard frame.height>0 else {return false}
        panel.setFrame(frame,display:true,animate:false)
        return true
    }
    func repositionSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self=self,self.panel.isVisible else {return}
            if !self.position() {self.panel.orderOut(nil)}
        }
    }
    @objc func show() {
        if panel.isVisible {panel.orderOut(nil); return}
        syncLogin()
        guard position() else {return}
        panel.makeKeyAndOrderFront(nil)
        repositionSoon()
    }
    func updateTitle() {
        repositionSoon()
        item.button?.title = known && !onlyIcon ? " "+compact(sum) : ""
        item.button?.toolTip = known ? "\(period) · 이 Mac에서 \(sum.formatted()) 토큰" : "TokenBar"
    }
    func change(_ n:Int) {
        guard n != days else {return}
        days=n
        UserDefaults.standard.set(n,forKey:"days")
        rows=[]
        refresh()
    }
    func refresh() {
        version += 1
        let id=version
        let range=days
        let use=online
        busy=true
        updateTitle()
        DispatchQueue.global(qos:.utility).async {
            let result=refreshedSamples(days:range,online:use,collect:collectMeter) { local in
                DispatchQueue.main.async {
                    guard id==self.version else {return}
                    self.rows=local
                    self.updateTitle()
                }
            }
            DispatchQueue.main.async {
                guard id==self.version else {return}
                self.rows=result
                self.last=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.short)
                self.busy=false
                self.updateTitle()
                if CommandLine.arguments.contains("--check") {
                    print(self.item.button?.title ?? "", self.rows.map(\.count))
                    if CommandLine.arguments.contains("--check-panel") {
                        self.show()
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
                            if let (icon,screen)=self.anchor() {
                                let f=self.panel.frame
                                print("visible",self.panel.isVisible,"icon",icon,"frame",f,"gap",icon.minY-f.maxY,"inside",screen.contains(f),"login",self.loginStatus.rawValue)
                            }
                            self.busy=true
                            self.repositionSoon()
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.3) {
                                if let (icon,screen)=self.anchor() {
                                    let f=self.panel.frame
                                    print("refresh",f,"gap",icon.minY-f.maxY,"inside",screen.contains(f))
                                }
                                self.show()
                                print("closed",!self.panel.isVisible)
                                NSApp.terminate(nil)
                            }
                        }
                        return
                    }
                    if CommandLine.arguments.contains("--preview") {
                        let v=NSHostingView(rootView:Dashboard(model:self).background(Color(nsColor:.windowBackgroundColor)))
                        let window=NSWindow(contentRect:NSRect(origin:.zero,size:v.fittingSize),styleMask:.borderless,backing:.buffered,defer:false)
                        window.contentView=v
                        window.appearance=NSAppearance(named:.aqua)
                        window.layoutIfNeeded()
                        v.layoutSubtreeIfNeeded()
                        if let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) {
                            v.cacheDisplay(in:v.bounds,to:rep)
                            try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("TokenBar-preview.png"))
                        }
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

struct History: View {
    let samples:[Sample]
    let days:Int
    func value(_ i:Int,_ d:Int)->Int {
        let a=samples[i].daily
        return a.indices.contains(d) ? (a[d] ?? 0) : 0
    }
    func date(_ d:Int)->String {
        let day=Calendar.current.date(byAdding:.day,value:d-days+1,to:Date())!
        let f=DateFormatter()
        f.dateFormat="M/d"
        return f.string(from:day)
    }
    var body:some View {
        let totals=(0..<days).map { d in samples.indices.reduce(0) { $0+value($1,d) } }
        let peak=max(totals.max() ?? 0,1)
        VStack(spacing:4) {
            HStack(alignment:.bottom,spacing:days==7 ? 8 : 3) {
                ForEach(0..<days,id:\.self) { d in
                    VStack(spacing:0) {
                        Spacer(minLength:0)
                        if totals[d] == 0 {
                            Capsule().fill(Color.secondary.opacity(0.2)).frame(height:2)
                        } else {
                            ForEach(samples.indices.reversed().map{$0},id:\.self) { i in
                                colors[i].frame(height:value(i,d)==0 ? 0 : max(2,52*CGFloat(value(i,d))/CGFloat(peak)))
                            }
                        }
                    }
                    .frame(maxWidth:.infinity).frame(height:54)
                    .clipShape(RoundedRectangle(cornerRadius:3))
                    .help(date(d)+" · "+(totals[d]>0 ? totals[d].formatted()+" 토큰" : "기록 없음"))
                }
            }
            HStack(spacing:days==7 ? 8 : 0) {
                if days==7 {
                    ForEach(0..<7,id:\.self) { d in Text(d==6 ? "오늘":date(d)).frame(maxWidth:.infinity) }
                } else { Text(date(0)); Spacer(); Text("오늘") }
            }.font(.caption2).foregroundStyle(.secondary)
        }
    }
}
struct AccountLine:View {
    let limit:Limit
    var body:some View {
        if let n=limit.remaining {
            VStack(spacing:4) {
                HStack {
                    Text(limit.label+limit.reset).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format:"%.1f%% 남음",n)).monospacedDigit().fontWeight(.medium)
                }.font(.caption)
                GeometryReader { geo in
                    ZStack(alignment:.leading) {
                        Capsule().fill(Color.secondary.opacity(0.14))
                        Capsule().fill(n<=10 ? Color.red : n<=25 ? Color.orange : Color.green)
                            .frame(width:geo.size.width*n/100)
                    }
                }.frame(height:5)
            }
        } else { Text(limit.label).font(.caption).foregroundStyle(.secondary) }
    }
}
struct Dashboard: View {
    @ObservedObject var model: Meter
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                HStack(spacing:6) {
                    Image(nsImage:tokenBarGlyph).renderingMode(.template).accessibilityHidden(true)
                    Text("TokenBar").font(.headline)
                }
                Spacer()
                Picker("",selection:Binding(get:{model.days},set:{model.change($0)})) {
                    Text("오늘").tag(1); Text("7일").tag(7); Text("30일").tag(30)
                }.labelsHidden().pickerStyle(.segmented).frame(width:159)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(model.period+" · 이 Mac의 토큰 사용량").font(.caption).foregroundStyle(.secondary)
                HStack(alignment:.firstTextBaseline) {
                    Text(model.known ? model.sum.formatted() : "—").font(.system(size:29,weight:.semibold,design:.rounded)).monospacedDigit()
                    Text("토큰").foregroundStyle(.secondary)
                    Spacer()
                    if !model.known {Text(model.busy ? "집계 중…" : model.rows.isEmpty ? "집계 실패" : "기록 없음").font(.caption)}
                }
                if model.known && model.days>1 { History(samples:model.rows,days:model.days) }
                if model.sum>0 {
                    GeometryReader { geo in
                        HStack(spacing:0) {
                            ForEach(model.rows.indices,id:\.self) { i in
                                colors[i].frame(width:geo.size.width*CGFloat(model.rows[i].total ?? 0)/CGFloat(max(model.sum,1)))
                            }
                        }.clipShape(Capsule())
                    }.frame(height:9).padding(.top,5)
                }
                ForEach(model.rows.indices,id:\.self) { i in
                    HStack(spacing:7) {
                        Circle().fill(colors[i]).frame(width:8,height:8)
                        Text(names[i])
                        Spacer()
                        Text(model.rows[i].count).monospacedDigit()
                        Group {
                            if let n=model.rows[i].total, model.sum>0 {
                                Text(String(format:"%.1f%%",100*Double(n)/Double(model.sum)))
                            } else { Text("—") }
                        }.font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width:52,alignment:.trailing)
                    }
                }
            }
            Divider()
            HStack {
                Text("계정별 잔여 한도").font(.headline)
                Spacer()
                if model.busy && model.online { ProgressView().controlSize(.small) }
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(model.rows.indices,id:\.self) { i in
                        VStack(alignment:.leading,spacing:5) {
                            HStack {
                                Link(destination:URL(string:links[i])!) {
                                    HStack(spacing:4) {
                                        Text(names[i]).fontWeight(.medium)
                                        Image(systemName:"arrow.up.right").font(.caption2)
                                    }
                                }.foregroundStyle(.primary)
                                Spacer()
                                if model.busy && model.online {Text("조회 중…").font(.caption).foregroundStyle(.secondary)}
                                else if model.rows[i].limits.count==1, let first=model.rows[i].limits.first,Limit(first).remaining==nil {
                                    AccountLine(limit:Limit(first))
                                }
                            }
                            if !model.busy || !model.online {
                                ForEach(model.rows[i].limits.indices,id:\.self) { j in
                                    let limit=Limit(model.rows[i].limits[j])
                                    if limit.remaining != nil || model.rows[i].limits.count>1 {AccountLine(limit:limit)}
                                }
                            }
                        }
                    }
                }.padding(.trailing,4)
            }.frame(height:accountHeight)
            Divider()
            if model.loginStatus == .requiresApproval || model.loginError != nil {
                Button(model.loginError ?? "자동 실행을 위해 로그인 항목 승인 필요 ↗") {
                    SMAppService.openSystemSettingsLoginItems()
                }.buttonStyle(.link).font(.caption).lineLimit(2)
            }
            HStack(spacing:13) {
                Text(model.busy ? "갱신 중…" : model.last+" 갱신 · 5분 간격").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { model.refresh() } label:{Image(systemName:"arrow.clockwise")}.disabled(model.busy).help("새로고침")
                Menu {
                    Toggle("로그인 시 자동 실행",isOn:Binding(get:{model.loginRequested},set:{model.setLogin($0)}))
                    if model.loginStatus == .requiresApproval || model.loginStatus == .notFound || model.loginError != nil {
                        Button("시스템 설정에서 로그인 항목 열기") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    Divider()
                    Toggle("계정 한도 자동 조회",isOn:Binding(get:{model.online},set:{ x in model.online=x; UserDefaults.standard.set(x,forKey:"online"); model.refresh() }))
                    Toggle("메뉴바에 아이콘만 표시",isOn:Binding(get:{model.onlyIcon},set:{ x in model.onlyIcon=x; UserDefaults.standard.set(x,forKey:"onlyIcon"); model.updateTitle() }))
                    Link("CodexBar 연결 안내",destination:URL(string:"https://github.com/steipete/CodexBar")!)
                    Divider()
                    Button("TokenBar 종료"){NSApp.terminate(nil)}
                } label:{Image(systemName:"gearshape")}.menuStyle(.borderlessButton).fixedSize().help("설정")
            }.buttonStyle(.plain)
        }.padding(18).frame(width:360).fixedSize(horizontal:false,vertical:true)
    }
    var accountHeight:CGFloat {
        if model.busy {return 80}
        let extra=model.rows.reduce(0) { sum,row in sum + (row.limits.count==1 && Limit(row.limits[0]).remaining==nil ? 0 : row.limits.count) }
        return min(225,80+CGFloat(extra)*34)
    }
}
if CommandLine.arguments.contains("--test-refresh") {
    let data=Data("""
    {"samples":[{"count":"12 토큰","daily":[12],"limits":["기록"]},
    {"count":"기록 없음","daily":[null],"limits":["실시간 조회 꺼짐"]},
    {"count":"7 토큰","daily":[7],"limits":["실시간 조회 꺼짐"]}],
    "codex_snapshot":null}
    """.utf8)
    let quotas=Data("""
    [["5시간  63.0% 남음"],["한도 확인 필요"],["조회 실패"]]
    """.utf8)
    let failurePayloads:[Data?]=[nil,Data("[]".utf8),Data("{}".utf8)]
    for online in [false,true] {
        for reply in [Optional(quotas)]+failurePayloads {
            var calls=[[String]]()
            var published=[Sample]()
            let result=refreshedSamples(days:1,online:online,collect:{ args,input in
                calls.append(args)
                if args==["--1","--local-snapshot"] {precondition(input==nil); return data}
                precondition(args==["--quota-only","--snapshot-stdin"] && input==data)
                return reply
            },publishLocal:{ published=$0 })
            precondition(calls.count==(online ? 2 : 1))
            precondition(published.count==3 && result.count==3)
            precondition(result.map(\.count)==published.map(\.count))
            precondition(result.map(\.daily)==published.map(\.daily))
            let expected = !online ? published.map(\.limits) :
                reply==quotas ? [["5시간  63.0% 남음"],["한도 확인 필요"],["조회 실패"]] :
                Array(repeating:["조회 실패"],count:3)
            precondition(result.map(\.limits)==expected)
        }
    }
    var calls=0
    let empty=refreshedSamples(days:7,online:true,collect:{ _,_ in calls+=1; return nil },
        publishLocal:{ precondition($0.isEmpty) })
    precondition(calls==1 && empty.isEmpty)
    print("9 refresh checks passed")
    exit(0)
}
if CommandLine.arguments.contains("--test-panel") {
    for screen in [NSRect(x:0,y:30,width:1440,height:830),NSRect(x:-1280,y:-400,width:1280,height:540)] {
        for x in [screen.minX,screen.midX,screen.maxX-72] {
            for h:CGFloat in [250,420,660,1050] {
                let icon=NSRect(x:x,y:screen.maxY-2,width:72,height:26)
                let f=panelRect(anchor:icon,visible:screen,height:h)
                precondition(screen.contains(f) && f.maxY==icon.minY-6 && !f.intersects(icon))
            }
        }
    }
    print("24 panel checks passed")
    exit(0)
}
if CommandLine.arguments.contains("--test-charts") {
    let rows=try JSONDecoder().decode([Sample].self,from:FileHandle.standardInput.readDataToEndOfFile())
    precondition(rows.count==3)
    precondition(Limit("5시간  63.0% 남음 · 12/17 08:30 재설정").remaining==63)
    precondition(Limit("한도 확인 필요").remaining==nil)
    precondition(Limit("주간  0.0% 남음").remaining==0)
    for row in rows {
        if let n=row.total { precondition(row.count.hasPrefix(n.formatted()) || row.count.hasPrefix(String(n))) }
    }
    print(rows.map{$0.daily.count},rows.compactMap(\.total).reduce(0,+))
    exit(0)
}
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let meter=Meter()
meter.start()
app.run()
