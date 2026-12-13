#!/usr/bin/env python3
"""Real iOS sender and AVPlayer. Cast transport, provider and profiles are simulated.
Only numeric evidence leaves the runner; no accounts, media artifacts or screenshots.
The uninstrumented Release build is checked separately.
"""
from pathlib import Path
import argparse,sys,tempfile,hashlib,subprocess as sp,json,time,shutil,os
from media90 import measure
OLD='68569a009db2c80b484c91414d04f2a764f695ee767e85dc1f86845946e2e98b'
TREE='b03a59ae5fc4412bc3cb3318290498ac905aeff8'
MODES=('classic','metered','meteredOff','controls')
EVENTS=('choose','indexDone','bound','doc','loadAck','editAck','requestText','eligibleClock','textFailure','engineRender')
def instruments(out,stage):
    def edit(path,patches):
        code=path.read_text()
        for old,new in patches:code=stage.swap(code,old,new)
        path.write_text(code)
    # Scope the persisted position and indexed cache by test, even when ON/OFF
    # run in the same disposable simulator. Never share movie state across cases.
    env=out/'QAEnvironment.swift'
    src=env.read_text()
    assert src.count('QALab.family')==4
    src=src.replace('QALab.family','QALab.mode')
    env.write_text(src)
    edit(env,[
        ('id:"qa-"+family','id:"qa-"+mode'),
        ('2160p HEVC EAC3','720p HEVC EAC3'),
        ('switch phase {','''switch phase {
        case "choose": event("choose",Double(fields["position"] ?? "") ?? -1)
        case "ack" where fields["kind"]=="load": event("loadAck")
        case "ack" where fields["kind"]=="subtitle": event("editAck")
        case "caption_index_ready": event("indexDone",Double(fields["request"] ?? "") ?? -1,0,Int(fields["bytes"] ?? "") ?? 0)
        case "remote_text_wait_user" where fields["kind"] != nil:
            event("textFailure")
            event("remote_text_wait_user")
        case "start" where fields["mode"] != "copy": event("engineRender")
'''),
        ('    private static let events=', '''    static let captions:URLSession = {
        let c=URLSessionConfiguration.ephemeral
        c.httpCookieStorage=nil; c.urlCredentialStorage=nil; c.urlCache=nil
        c.timeoutIntervalForRequest=3; c.timeoutIntervalForResource=8
        return URLSession(configuration:c)
    }()
    private static let events=''')
    ])
    edit(out/'QAReceiver.swift',[
        ('    func requestStatus(){','    @discardableResult func requestStatus()->QARequest {'),
        ('            self.signal()\n        }\n    }\n    func approximateStreamPosition','            self.signal()\n        }\n        return QARequest()\n    }\n    func approximateStreamPosition'),
        ('    private var attached=false','    private var sawProgress=false\n    private var attached=false'),
        ('        seq+=1;let current=seq','        sawProgress=false;seq+=1;let current=seq'),
        ('        let current=seq\n        signal()', '''        let current=seq
        if !sawProgress,s.playerState == .playing,s.streamPosition>=startAt+0.25 {
            sawProgress=true; QALab.event("eligibleClock",s.streamPosition,seq)
        }
        signal()'''),
        ('let (d,r)=try await QALab.http.data(from:url)','QALab.event("requestText",0,current)\n                let (d,r)=try await QALab.captions.data(from:url)'),
        ('Self.spansResume(text,marker:marker,at:at) &&','Self.spansResume(text,marker:marker,at:at) && Self.spansResume(text,marker:"CBQA ITA 09",at:88.5) &&'),
    ])
    # Wait longer for evidence of continuous motion, never issue a command
    # to jump-start playback. Same source+sink and decoder defaults for ON/OFF.
    edit(out/'QAPlayerUITests.swift',[
        ('&& $0.p>=84.981','&& $0.p>=89.25'),
        ('return visible.count>=5 && moving','return visible.count>=10 && moving'),
    ])
    c=out/'CastRemote/CastController.swift'
    orig=c.read_text();code=orig
    tags=[('let slot=await self.remoteSlots.bind(key,text:text)','QALab.event("doc");'),
          ('self.startupDocument=(slot,key,text,track.language)','QALab.event("bound");')]
    for needle,tag in tags:code=stage.swap(code,needle,tag+needle)
    c.write_text(code)
    for _,tag in tags:code=code.replace(tag,'')
    assert orig==code
    assert 'automaticallyWaitsToMinimizeStalling' not in (out/'QAReceiver.swift').read_text()
    assert 'playImmediately' not in (out/'QAReceiver.swift').read_text()

def analyze(host,tag,basic,cue):
    rows=host.rows(tag)
    def events(k):return [r for r in rows if r['kind']==k]
    def first(k):return next(iter(events(k)),None)
    tap=first('tapped')
    def relative(r):return round(r['at']-tap['at'],3) if r and tap else None
    marks={k:relative(first(k)) for k in ('choose','manifestRequest','remote_text_start','manifest','remoteLoad','loadAck','remote_text_deferred','indexDone','doc','bound','remote_text_at_load','eligibleClock','edit','editAck','requestText','vtt','frame','senderClock')}
    with host.lock:
        net=sorted(host.network[tag])
        attempts=host.media[tag].copy()
    elapsed=(max(t+n for t,_,_,_,_,n in net)-net[0][0])/1000 if net else 0
    body=sum(r[3] for r in net)
    speed=round(body*8/elapsed/1e6,4) if elapsed else None
    seen={r[1] for r in net if r[1]>=0}
    cap=tag.startswith('metered')
    off=tag.endswith('Off')
    # Wait until the second target cue to measure at least 8 s of pre-command playback.
    before=lambda r:not first('userCommand') or r['at']<first('userCommand')['at']
    frames=[r for r in events('frame') if before(r)]
    positions=[round(r['p'],3) for r in frames]
    gap=max([round(b['at']-a['at'],3) for a,b in zip(frames,frames[1:])] or [-1])
    v=first("vtt")
    issue=list(basic['reason'])
    def test(value,label):
        if not value and label not in issue:issue.append(label)
    test(basic['profiles']==[1 if tag!='controls' else 2],'receiver_profile')
    test(first('choose') and abs(first('choose')['p']-80.981)<.02,'cold_resume')
    test(len(events('loadAck'))==1 and not events('engineRender'),'dispatch')
    test(not events('remote_text_cache'),'not_cold')
    test(body>0 and body<=attempts['bytes'] and len(seen)>=4 and any(38<=x<=41 for x in seen),'video_transfer')
    if cap:test(speed and 0<speed<=2.04,'invalid_shaper')
    test(len(frames)>=10 and positions[-1]>=89.0 and positions[-1]-positions[0]>=6.0 and 0<gap<=1.5,'progression')
    test(any(87.21<=p<=90.2 for p in positions),'second_cue_not_reached')
    if off:
        test(not any(events(k) for k in ('indexDone','doc','bound','requestText','vtt','edit')),'unexpected_text_work')
    else:
        test(all(len(events(k))==1 for k in ('indexDone','doc','bound','requestText','vtt')),'index_or_document')
        test(len(events('edit'))==len(events('editAck'))<=1,'edit_ack')
        test(v and v['p']<cue[1] and any(cue[0]<=r['p']<cue[1] and r['at']>=v['at'] for r in frames),'missed_initial_cue')
        test(v and frames and v['at']<=frames[0]['at'],'not_ready_by_first_observed_playing_sample')
    measured={'mode':tag,'gate':not issue,'issues':issue,'loads':basic['loads'],'tapSeconds':marks,
              'firstVideo':positions[0] if positions else None,'lastPreCommand':positions[-1] if positions else None,
              'samples':len(frames),'maxPreCommandGap':gap,'framesVsClock':basic['aligned'],
              'activeTextAt':round(v['p'],3) if v else None,'textLead':basic['firstVTTBeforePlayingFrame'],
              'indexBytes':first('indexDone')['v'] if first('indexDone') else 0,
              'indexRanges':first('indexDone')['p'] if first('indexDone') else 0,
              'hlsBytes':body,'hlsRequests':len(net),'hlsWindow':elapsed,'hlsMbpsOverWindow':speed,
              'segments':len(seen),'limitedToMbps':2 if cap else None,'manual':basic['manual'],'retry':basic['retry'],
              'av':basic['av']}
    return measured

def main():
    cli=argparse.ArgumentParser()
    cli.add_argument('repo',type=Path);cli.add_argument('app');cli.add_argument('old',type=Path);cli.add_argument('media',type=Path)
    cli.add_argument('--ios',action='store_true')
    a=cli.parse_args()
    base=a.repo.resolve();media=a.media.resolve();sys.path.insert(0,str(a.old.resolve()))
    import stage89 as stage,score89,loopback89,compare89
    assert __debug__ and compare89.contract()==OLD
    assert stage.call(['git','-C',base,'rev-parse',a.app+'^{tree}']).decode().strip()==TREE
    cue=measure(media)
    files={p:stage.digest(p.read_bytes()) for p in media.rglob('*') if p.is_file()}
    score89.CASES={k:score89.CASES[k] for k in MODES}
    loopback89.events.update(EVENTS)
    with tempfile.TemporaryDirectory(prefix='Cast90-') as tmp, loopback89.serve(media,2.0) as host:
        work=Path(tmp);out=work/'App'
        info=stage.export(base,a.app,out);assert info['tree']==TREE
        info.update(stage.patch(out,host.server_port,media))
        assert info['planSignature']
        instruments(out,stage)
        assert all(v==stage.digest((out/k).read_bytes()) for k,v in info['unchanged'].items())
        n=stage.preflight(out)
        print('Pinned app tree:',TREE,'controller before observer pulses:',info['controllerRecovered'],'parsed:',n,flush=True)
        if not a.ios:
            print('Host staging only, no simulator or physical result.');return 0
        try:stage.ios(out,host,info,work/'Podfile.lock')
        except Exception as e:
            print('Lab failure:',info.get('phase'),type(e).__name__,flush=True);return 2
        assert all(stage.digest(p.read_bytes())==h for p,h in files.items())
        assert info['compiled'] and info['attemptedNative'] and info['phase']=='complete'
        results=[analyze(host,m,info['cases'][m],cue) for m in MODES]
        for row in results:print(json.dumps(row,separators=(',',':')),flush=True)
        ok=all(row['gate'] for row in results) and info['nativeExit']==0
        print(json.dumps({'simulatorOnly':True,'physical':False,'releaseApproval':False,
            'simulator':info['iOS'],'xcode':info['xcode'],'podsDigest':info['pods'],'nativeExit':info['nativeExit'],'allPassed':ok}),flush=True)
        return 0 if ok else 1
if __name__=='__main__':sys.exit(main())
