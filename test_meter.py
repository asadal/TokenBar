import json, tempfile, unittest, pathlib, time, datetime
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
if __name__=='__main__': unittest.main()
