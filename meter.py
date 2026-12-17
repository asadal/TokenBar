import datetime as dt, json, os, pathlib, subprocess, time, sys
from concurrent.futures import ThreadPoolExecutor
home = pathlib.Path.home()
now = time.time()
day = dt.date.today()
days = 30 if '--30' in sys.argv else 7 if '--7' in sys.argv else 1
start = dt.datetime.combine(day-dt.timedelta(days=days-1), dt.time.min).timestamp()
providers = ['codex','claude','gemini']
roots = ['.codex/sessions','.claude/projects','.gemini/tmp']
def stamp(s):
    if isinstance(s,(int,float)): return s
    try: return dt.datetime.fromisoformat(s.replace('Z','+00:00')).timestamp()
    except Exception: return 0
def objects(f):
    if f.name.endswith('.json'):
        yield from json.load(f).get('messages',[])
    else:
        for line in f:
            try: yield json.loads(line)
            except ValueError: continue
snapshot = []
series = [[None]*days for _ in providers]
def local(i):
    root = home / roots[i]
    series[i] = [None]*days
    if not root.is_dir(): return '기록 폴더 없음'
    seen = {}
    times = {}
    incomplete = False
    for path in root.rglob('session-*.json*' if i==2 else '*.jsonl'):
        try:
            if path.is_symlink() or path.stat().st_mtime < start: continue
            with path.open(encoding='utf8') as f:
                prev = 0
                messages = {}
                for n,x in enumerate(objects(f)):
                    if not isinstance(x,dict): continue
                    key = (path,n)
                    if i==2:
                        changes = x.get('$set') or {}
                        if isinstance(changes.get('messages'),list):
                            messages = {m.get('id',j):m for j,m in enumerate(changes['messages']) if isinstance(m,dict)}
                        if x.get('type')=='gemini':
                            k=x.get('id',n)
                            messages.setdefault(k,{}).update(x)
                        continue
                    if i==0:
                        p = x.get('payload') or {}
                        if p.get('type')!='token_count': continue
                        limit = p.get('rate_limits') or {}
                        ts = stamp(x.get('timestamp'))
                        if limit and limit.get('limit_id','codex')=='codex' and now-3600 <= ts <= now and (not snapshot or ts>snapshot[0]):
                            snapshot[:] = [ts,limit]
                        info = p.get('info') or {}
                        total = (info.get('total_token_usage') or {}).get('total_tokens')
                        if total is None: continue
                        value = max(0,total-prev)
                        prev = total
                        if not value: continue
                        key = (x.get('timestamp'),total)
                    else:
                        m = x.get('message') or {}
                        if x.get('type')!='assistant' or not m.get('usage'): continue
                        if m.get('id'): key = (m['id'],x.get('requestId'))
                        value = sum(m['usage'].get(k) or 0 for k in
                            ['input_tokens','output_tokens','cache_creation_input_tokens','cache_read_input_tokens'])
                    if start <= stamp(x.get('timestamp')) <= now:
                        times[key] = stamp(x.get("timestamp"))
                        seen[key] = max(value,seen.get(key,0))
                for k,m in messages.items():
                    u = m.get('tokens') or {}
                    if m.get('type')=='gemini' and u.get('total') is not None and start <= stamp(m.get('timestamp')) <= now:
                        key=m.get('id') or (path,k)
                        times[key]=stamp(m.get('timestamp'))
                        seen[key]=u['total']
        except (OSError,ValueError,TypeError,AttributeError):
            incomplete = True
    for key,value in seen.items():
        idx=days-1-(day-dt.date.fromtimestamp(times[key])).days
        if 0<=idx<days:
            series[i][idx]=(series[i][idx] or 0)+value
    if not seen: return '일부 읽기 실패' if incomplete else '기록 없음'
    return format(sum(seen.values()),',')+' 토큰'+(' · 일부' if incomplete else '')
def codex_live():
    # Local JSON-RPC, no chat requests or direct access to auth files.
    for binary in ['/opt/homebrew/bin/codex','/usr/local/bin/codex',str(home/'.local/bin/codex')]:
        if os.access(binary,os.X_OK): break
    else: return []
    import threading
    with subprocess.Popen([binary,'app-server'],cwd=str(home),stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True) as proc:
        timer=threading.Timer(12,proc.kill)
        timer.start()
        try:
            def send(obj):
                print(json.dumps(obj),file=proc.stdin,flush=True)
            def request(n,method,params):
                send(dict(jsonrpc='2.0',id=n,method=method,params=params))
                for line in proc.stdout:
                    obj=json.loads(line)
                    if obj.get('id')==n: return obj.get('result') or {}
                return {}
            if not request(1,'initialize',dict(clientInfo=dict(name='tokenbar',version='1.0'))): return []
            send(dict(jsonrpc='2.0',method='initialized'))
            reply=request(2,'account/rateLimits/read',{})
            limits=(reply.get('rateLimitsByLimitId') or {}).get('codex') or reply.get('rateLimits') or {}
            return format_limits({'usage':limits})
        finally:
            timer.cancel()
            if proc.poll() is None: proc.kill()

def format_limits(item):
    rows=[]
    u=item.get('usage') or {}
    labels=item.get('rateWindowLabels') or {}
    if not isinstance(labels,dict): labels={}
    for k,name in zip(['primary','secondary','tertiary'],['기본','추가','기타']):
        w=u.get(k) or {}
        used=w.get('usedPercent')
        reset=stamp(w.get('resetsAt'))
        if used is None or (reset and reset<=time.time()): continue
        minutes=w.get('windowMinutes')
        label=labels.get(k) or {300:'5시간',10080:'주간',1440:'일간'}.get(minutes,name)
        tail=time.strftime(' · %m/%d %H:%M 재설정',time.localtime(reset)) if reset else ''
        rows.append('%s  %.1f%% 남음%s'%(label,max(0,100-float(used)),tail))
    return rows

def quota(i):
    if i==0:
        try:
            result=codex_live()
            if result: return result
        except Exception: pass
    cli = next((p for p in ['/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI',
        str(home/'Applications/CodexBar.app/Contents/Helpers/CodexBarCLI'),
        '/opt/homebrew/bin/codexbar','/usr/local/bin/codexbar'] if os.access(p,os.X_OK)),None)
    if not cli: return ['Codex 조회 실패 · 연결 확인' if i==0 else 'CodexBar 연결 필요']
    try:
        result = subprocess.run([cli,'usage','--provider',providers[i],'--format','json'],
            stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=30)
        data=json.loads(result.stdout)
        rows=[]
        for item in data if isinstance(data,list) else [data]:
            if item.get('provider',providers[i])==providers[i]:
                rows.extend(format_limits(item))
        return rows or ['한도 확인 필요']
    except Exception: return ['조회 실패 · 로그인 확인']
def limits_with_snapshot(jobs, cached_snapshot):
    limits = [j.result() for j in jobs] if jobs else [['실시간 조회 꺼짐'] for _ in providers]
    if cached_snapshot and not any('남음' in row for row in limits[0]):
        ts,limit=cached_snapshot
        current=time.time()
        if current-3600 <= ts <= current:
            for k in ['primary','secondary']:
                w=limit.get(k) or {}
                reset=w.get('resets_at') or 0
                if reset>current and w.get('used_percent') is not None:
                    label={300:'5시간',10080:'주간'}.get(w.get('window_minutes'),k)
                    limits[0].append('%s 기록 · %s %.1f%% 남음 · %s 재설정'%(
                        time.strftime('%H:%M',time.localtime(ts)),label,max(0,100-w['used_percent']),
                        time.strftime('%m/%d %H:%M',time.localtime(reset))))
    return limits

def submit_quotas(pool):
    return [pool.submit(quota,i) for i in range(len(providers))]

def main():
    quota_only = '--quota-only' in sys.argv
    local_snapshot = '--local-snapshot' in sys.argv
    snapshot_stdin = '--snapshot-stdin' in sys.argv
    online = '--online' in sys.argv
    if (local_snapshot and (online or quota_only)) or (snapshot_stdin and not quota_only):
        raise SystemExit('Invalid combination of meter modes')

    if quota_only:
        # No local() calls or log traversal in this mode. The optional input is
        # the JSON emitted by --local-snapshot in the same refresh.
        cached = json.load(sys.stdin).get('codex_snapshot') if snapshot_stdin else None
        with ThreadPoolExecutor(max_workers=3) as pool:
            result = limits_with_snapshot(submit_quotas(pool),cached)
    else:
        # The original combined CLI still runs online lookups alongside local
        # aggregation. The app instead uses separate local and quota modes.
        snapshot.clear()
        with ThreadPoolExecutor(max_workers=3) as pool:
            jobs = submit_quotas(pool) if online else []
            counts = [local(i) for i in range(len(providers))]
            limits = limits_with_snapshot(jobs,snapshot)
        samples = [dict(count=counts[i],daily=series[i],limits=limits[i]) for i in range(len(providers))]
        if local_snapshot:
            # Carry only the Codex fallback data needed by the quota phase.
            cached = None
            if snapshot:
                ts,limit=snapshot
                cached = [ts,{k:{field:(limit.get(k) or {}).get(field)
                    for field in ('resets_at','used_percent','window_minutes')}
                    for k in ('primary','secondary')}]
            result = dict(samples=samples,codex_snapshot=cached)
        elif '--charts' in sys.argv:
            result = samples
        else:
            result = [[counts[i]]+limits[i] for i in range(len(providers))]
    print(json.dumps(result,ensure_ascii=False))

if __name__=='__main__':
    main()
