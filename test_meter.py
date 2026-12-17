import contextlib, io, json, tempfile, unittest, pathlib, time, datetime
from unittest.mock import patch
import meter as m

class MeterTest(unittest.TestCase):
    def setUp(self):
        self.d=tempfile.TemporaryDirectory()
        self.addCleanup(self.d.cleanup)
        m.home=pathlib.Path(self.d.name)
        m.snapshot.clear()
    def log(self,i,rows):
        root=m.home/m.roots[i]
        root.mkdir(parents=True,exist_ok=True)
        (root/'session-a.jsonl').write_text(''.join(json.dumps(x)+'\n' for x in rows))
    def test_codex(self):
        def event(ts,n):
            return dict(timestamp=ts,payload=dict(type='token_count',info=dict(total_token_usage=dict(total_tokens=n))))
        self.log(0,[event(m.start-1,120),event(m.start,150),event(m.start+1,150),event(m.start+2,180)])
        self.assertEqual(m.local(0),'60 토큰')
    def test_claude(self):
        x=dict(timestamp=m.start,type='assistant',message=dict(id='a',usage=dict(input_tokens=12,cache_read_input_tokens=60,cache_creation_input_tokens=10,output_tokens=3)))
        self.log(1,[x,x])
        self.assertEqual(m.local(1),'85 토큰')
    def test_gemini(self):
        x=dict(timestamp=m.start,type='gemini',id='a',tokens=dict(total=96))
        self.log(2,[x,x])
        self.assertEqual(m.local(2),'96 토큰')
        self.log(2,[x,{'$set':{'messages':[]}}])
        self.assertEqual(m.local(2),'기록 없음')
    def test_history(self):
        with patch.object(m,'days',7),patch.object(m,'start',m.start-6*86400):
            self.log(2,[dict(timestamp=m.start+86400*k,type='gemini',id=str(k),tokens=dict(total=n)) for k,n in [(0,12),(2,8),(6,100)]])
            self.assertEqual(m.local(2),'120 토큰')
            self.assertEqual(m.series[2],[12,None,8,None,None,None,100])
            self.log(2,[])
            self.assertEqual(m.local(2),'기록 없음')
            self.assertEqual(m.series[2],[None]*7)
    def test_limits(self):
        x={'usage':{'primary':{'usedPercent':37,'windowMinutes':300},'secondary':{'usedPercent':42,'resetsAt':time.time()-60}}}
        self.assertEqual(m.format_limits(x),['5시간  63.0% 남음'])
    def test_codexbar(self):
        data=[dict(provider='gemini',usage=dict(primary=dict(usedPercent=91)))]
        with patch('os.access',return_value=True),patch('subprocess.run') as run:
            run.return_value.stdout=json.dumps(data)
            self.assertEqual(m.quota(2),['기본  9.0% 남음'])
    def invoke(self,args,input_text=''):
        output=io.StringIO()
        with patch('sys.argv',['meter.py']+args),patch('sys.stdin',io.StringIO(input_text)),contextlib.redirect_stdout(output):
            m.main()
        return json.loads(output.getvalue())

    def fixtures(self):
        ts=m.now-30
        limit=dict(limit_id='codex',primary=dict(used_percent=40,window_minutes=300,resets_at=m.now+600),
                   secondary=dict(used_percent=10,window_minutes=10080,resets_at=m.now+1200))
        self.log(0,[dict(timestamp=ts,payload=dict(type='token_count',rate_limits=limit,
            info=dict(total_token_usage=dict(total_tokens=12))))])
        self.log(1,[dict(timestamp=m.now,type='assistant',message=dict(id='a',usage=dict(input_tokens=20)))])
        self.log(2,[dict(timestamp=m.now,type='gemini',id='g',tokens=dict(total=30))])

    def test_split_refresh_traverses_each_root_once(self):
        self.fixtures()
        scans=[]
        rglob=pathlib.Path.rglob
        def track(path,pattern):
            scans.append(str(path.relative_to(m.home)))
            return rglob(path,pattern)
        with patch.object(pathlib.Path,'rglob',track),patch.object(m,'local',wraps=m.local) as local:
            with patch.object(m,'quota',side_effect=AssertionError('offline quota call')):
                envelope=self.invoke(['--local-snapshot'])
            self.assertEqual(scans,m.roots)
            self.assertEqual(local.call_count,3)
            self.assertEqual(len(envelope['samples']),3)
            self.assertIsNotNone(envelope['codex_snapshot'])
            self.assertEqual([r['daily'][-1] for r in envelope['samples'][1:]],[20,30])
            before=json.dumps(envelope)
            responses=[['조회 실패'],['기본  80.0% 남음'],['기본  70.0% 남음']]
            with patch.object(m,'quota',side_effect=lambda i: responses[i]) as online:
                limits=self.invoke(['--quota-only','--snapshot-stdin'],before)
            self.assertEqual(scans,m.roots)
            self.assertEqual(local.call_count,3)
            self.assertEqual(sorted(x.args[0] for x in online.call_args_list),[0,1,2])
            self.assertEqual(limits[1:],responses[1:])
            self.assertTrue(any('5시간 60.0% 남음' in row for row in limits[0]))
            self.assertTrue(any('주간 90.0% 남음' in row for row in limits[0]))
            self.assertEqual(json.dumps(envelope),before)

    def test_quota_only_never_reads_local_without_snapshot(self):
        with patch.object(m,'local',side_effect=AssertionError('local aggregation')), \
             patch.object(pathlib.Path,'rglob',side_effect=AssertionError('log traversal')), \
             patch.object(m,'quota',side_effect=lambda i:[m.providers[i]]):
            self.assertEqual(self.invoke(['--quota-only']),[[p] for p in m.providers])

    def test_live_codex_wins_over_snapshot(self):
        self.fixtures()
        envelope=self.invoke(['--local-snapshot'])
        with patch.object(m,'local',side_effect=AssertionError('local aggregation')), \
             patch.object(m,'quota',return_value=['기본  99.0% 남음']):
            self.assertEqual(self.invoke(['--quota-only','--snapshot-stdin'],json.dumps(envelope)),
                             [['기본  99.0% 남음']]*3)

    def test_expired_or_old_snapshot_does_not_appear(self):
        now=time.time()
        window=dict(window_minutes=300,used_percent=40,resets_at=now+60)
        cases=[
            [now-3601,dict(primary=window)],
            [now+60,dict(primary=window)],
            [now-30,dict(primary=dict(window,resets_at=now-1))],
            None]
        with patch.object(m,'local',side_effect=AssertionError('local aggregation')), \
             patch.object(m,'quota',return_value=['조회 실패']):
            for cached in cases:
                with self.subTest(cached=cached):
                    self.assertEqual(self.invoke(['--quota-only','--snapshot-stdin'],
                        json.dumps(dict(codex_snapshot=cached))),[['조회 실패']]*3)

    def test_legacy_cli_formats_and_offline_snapshot(self):
        self.fixtures()
        with patch.object(m,'quota',side_effect=AssertionError('offline quota call')):
            classic=self.invoke([])
            charts=self.invoke(['--charts'])
            envelope=self.invoke(['--local-snapshot'])
        self.assertEqual(classic,[[r['count']]+r['limits'] for r in charts])
        self.assertEqual(charts,envelope['samples'])
        self.assertTrue(any('5시간 60.0% 남음' in row for row in charts[0]['limits']))
        self.assertEqual(charts[1]['limits'],['실시간 조회 꺼짐'])
        with patch.object(m,'quota',return_value=['기본  50.0% 남음']), \
             patch.object(m,'local',wraps=m.local) as local:
            combined=self.invoke(['--online','--charts'])
            self.assertEqual(local.call_count,3)
        self.assertEqual([r['count'] for r in combined],[r['count'] for r in charts])
        self.assertEqual([r['daily'] for r in combined],[r['daily'] for r in charts])
        self.assertEqual([r['limits'] for r in combined],[['기본  50.0% 남음']]*3)
        with patch.object(m,'quota',return_value=['기본  50.0% 남음']):
            self.assertEqual(self.invoke(['--online']),[[r['count']]+r['limits'] for r in combined])

    def test_local_snapshot_no_log_directories(self):
        with patch.object(m,'quota',side_effect=AssertionError('offline quota call')):
            envelope=self.invoke(['--local-snapshot'])
        self.assertIsNone(envelope['codex_snapshot'])
        self.assertEqual([r['count'] for r in envelope['samples']],['기록 폴더 없음']*3)
        self.assertEqual([r['daily'] for r in envelope['samples']],[[None]*m.days]*3)

    def test_all_ranges_keep_same_chart_values(self):
        self.fixtures()
        for days in (1,7,30):
            start=datetime.datetime.combine(m.day-datetime.timedelta(days=days-1),datetime.time.min).timestamp()
            with self.subTest(days=days),patch.object(m,'days',days),patch.object(m,'start',start), \
                 patch.object(m,'quota',return_value=['조회 실패']):
                envelope=self.invoke(['--local-snapshot'])
                combined=self.invoke(['--charts','--online'])
                self.assertEqual([r['daily'] for r in envelope['samples']],[r['daily'] for r in combined])
                self.assertEqual([r['count'] for r in envelope['samples']],[r['count'] for r in combined])
                self.assertTrue(all(len(r['daily'])==days for r in combined))

    def test_invalid_mode_does_not_read_logs(self):
        with patch.object(m,'local',side_effect=AssertionError('local aggregation')):
            for args in (['--local-snapshot','--online'],['--local-snapshot','--quota-only'],['--snapshot-stdin']):
                with self.subTest(args=args),self.assertRaises(SystemExit):
                    self.invoke(args)

if __name__=='__main__': unittest.main()
