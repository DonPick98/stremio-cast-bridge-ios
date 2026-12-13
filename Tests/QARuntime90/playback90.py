#!/usr/bin/env python3
"""Real iOS sender and AVPlayer. Cast transport, provider and profiles are simulated.
Only numeric evidence leaves the runner; no accounts, media artifacts or screenshots.
The uninstrumented Release build is checked separately.
"""
from pathlib import Path
import argparse,sys,tempfile,hashlib,subprocess as sp,json,time,shutil,os
from media90 import measure
OLD='68569a009db2c80b484c91414d04f2a764f695ee767e85dc1f86845946e2e98b'
BASE='b03a59ae5fc4412bc3cb3318290498ac905aeff8'
TREE='52fb612d7289bcb79cb72fe84e34999d7c853ec3'
PRIMARY=('classic','classicOff')
MODES=PRIMARY
EVENTS=('primer','serverHEVC','serverH264','serverPlan','serverTracks','prePanel','postPanel','choose','indexDone','bound','doc','loadAck','editAck','requestText','eligibleClock','textFailure','engineRender')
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
        case "remote_text_preroll":event("primer")
        case "remote_text_preroll_ack" where fields["result"]=="yes":event("editAck")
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
    # After motion is established, count published Cast control surfaces.
    # This never infers what the physical lock screen actually displays.
    edit(out/'QAReceiver.swift',[
        ('import QuartzCore','import QuartzCore\nimport MediaPlayer\nimport ActivityKit'),
        ('    private var sawProgress=false', '''    private var sawPanel=false
    private var afterReturn=false
    private func panelSample(_ c:CastController,position:Double) {
        guard QALab.mode=="controls",position>=86,(!sawPanel || afterReturn) else {return}
        let after=sawPanel && afterReturn
        sawPanel=true;afterReturn=false
        let now=MPNowPlayingInfoCenter.default().nowPlayingInfo
        let isOurs=(now?[MPMediaItemPropertyTitle] as? String)==c.displayTitle
        let center=MPRemoteCommandCenter.shared()
        let commands = center.playCommand.isEnabled && center.pauseCommand.isEnabled &&
            center.togglePlayPauseCommand.isEnabled && center.changePlaybackPositionCommand.isEnabled &&
            center.skipBackwardCommand.isEnabled && center.skipForwardCommand.isEnabled
        var live=0,matching=0
        if #available(iOS 16.2,*) {
            for panel in Activity<CastActivityAttributes>.activities where panel.activityState == .active || panel.activityState == .stale {
                live+=1
                if (panel.content.state.title ?? panel.attributes.title)==c.displayTitle {matching+=1}
            }
        }
        let coherent = isOurs ? (commands && live==0) : (!commands && matching==1 && live==1 && now==nil)
        let flags=(coherent ? 1:0)+(isOurs ? 2:0)+(commands ? 4:0)
        QALab.event(after ? "postPanel":"prePanel",Double(live),seq,flags)
    }
    private var sawProgress=false'''),
        ('@objc private func foreground(){ QALab.event(', '@objc private func foreground(){ afterReturn=sawPanel; QALab.event('),
        ('QALab.event("senderClock",c.position,seq,flags)','QALab.event("senderClock",c.position,seq,flags)\n            panelSample(c,position:c.position)')
    ])
    # Resolve actual HEVC metadata through Cast Bridge's production
    # media-info / HLS selection policy; only the transport is in memory.
    # A generic Chromecast and an identified 3rd gen are distinct cases.
    edit(out/'QAReceiver.swift',[
        ('let modelName=QALab.legacy ? "Chromecast":"Google TV Streamer"', 'let modelName=QALab.legacy ? "Chromecast (3rd gen)":"Google TV Streamer"')
    ])
    old=env.read_text()
    a=old.index('        if let receiver {')
    b=old.index('        return(url,plan)',a)+len('        return(url,plan)')
    new=old[:a]+'''        let counted=QALab.legacy
        let expected:CastReceiverVideoProfile=counted ? .thirdGeneration:(QALab.legacy ? .classic:.googleTV)
        guard receiver==expected,original.directURL.isFileURL,
              audioKey=="vlc_1",id=="synthetic-"+QALab.mode else {QALab.event("faultError");throw BridgeError.cannotResolve}
        QALab.event("checkedProfile",0,0,counted ? 3:(QALab.legacy ? 1:2))
        let session=QAResolverTransport.local()
        defer {session.invalidateAndCancel()}
        let resolver=RDNativeResolver(apiKey:String(repeating:"0",count:30),session:session)
        let chosen=try await resolver.remoteSelection(id:id,original:original,audioKey:audioKey,cached:cached,preferCompact:preferCompact,receiver:receiver)
        try Task.checkCancellation()
        let quality:RDQuality = .high
        guard chosen.plan.quality==quality,chosen.url.path=="/t/"+id+"/ita1/none/aac/"+quality.rawValue+".m3u8" else{
            QALab.event("faultError");throw BridgeError.cannotResolve
        }
        let url=QALab.root.appendingPathComponent("video").appendingPathComponent(QALab.mode).appendingPathComponent("ita.m3u8")
        QALab.event("manifest",0,0,preferCompact ? 1:0)
        return(url,chosen.plan)'''+old[b:]
    env.write_text(new+r'''
// Test-only, private session. Every provider/CDN request is intercepted.
// There is no provider account, network login, or real cloud-side transcode.
final class QAResolverTransport:URLProtocol {
    static func local()->URLSession {
        let c=URLSessionConfiguration.ephemeral
        c.protocolClasses=[QAResolverTransport.self]
        c.urlCache=nil;c.httpCookieStorage=nil;c.urlCredentialStorage=nil
        return URLSession(configuration:c)
    }
    override class func canInit(with request:URLRequest)->Bool {true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest {request}
    override func stopLoading(){}
    private func refuse(){
        QALab.event("denied")
        client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL))
    }
    override func startLoading(){
        guard let u=request.url,u.scheme=="https",request.httpMethod=="GET" else{return refuse()}
        let id="synthetic-"+QALab.mode
        let header=request.value(forHTTPHeaderField:"Authorization")
        let bytes:Data,type:String
        if u.host=="api.real-debrid.com",header=="Bearer "+String(repeating:"0",count:30) {
            type="application/json"
            let info:[String:Any]
            if u.path=="/rest/1.0/streaming/mediaInfos/"+id {
                QALab.event("serverTracks")
                let pair=["eng1":["lang_iso":"eng","codec":"eac3"],"ita1":["lang_iso":"ita","codec":"eac3"]]
                info=["details":["audio":pair]]
            } else if u.path=="/rest/1.0/streaming/transcode/"+id {
                let origin="https://stream.real-debrid.com/t/"+id+"/eng1/none/aac/"
                QALab.event("serverPlan")
                info=["apple":["medium":origin+"medium.m3u8","high":origin+"high.m3u8"]]
            } else {return refuse()}
            guard let d=try? JSONSerialization.data(withJSONObject:info) else{return refuse()}
            bytes=d
        } else if u.host=="stream.real-debrid.com",header==nil,
                  u.path=="/t/"+id+"/ita1/none/aac/"+u.lastPathComponent,
                  u.lastPathComponent=="medium.m3u8" || u.lastPathComponent=="high.m3u8" {
            let medium=u.lastPathComponent=="medium.m3u8"
            let hevc=medium && QALab.legacy
            let codec=hevc ? "hvc1.1.6.L93.B0":"avc1.64001f"
            QALab.event(hevc ? "serverHEVC":"serverH264",0,0,medium ? 1:0)
            type="application/vnd.apple.mpegurl"
            let h="#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1300000,RESOLUTION=848x480,FRAME-RATE=23.976,CODECS=\"mp4a.40.2,"+codec+"\"\n"
            bytes=Data((h+(hevc ? "never.m3u8\n":"ita.m3u8\n")).utf8)
        } else {return refuse()}
        let headers=["Content-Type":type,"Content-Length":String(bytes.count)]
        guard let r=HTTPURLResponse(url:u,statusCode:200,httpVersion:"HTTP/1.1",headerFields:headers) else{return refuse()}
        client?.urlProtocol(self,didReceive:r,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

''')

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
    marks={k:relative(first(k)) for k in ('choose','serverHEVC','serverH264','primer','manifestRequest','remote_text_start','manifest','remoteLoad','loadAck','remote_text_deferred','indexDone','doc','bound','remote_text_at_load','eligibleClock','edit','editAck','requestText','vtt','frame','senderClock')}
    with host.lock:
        net=sorted(host.network[tag])
        attempts=host.media[tag].copy()
    elapsed=(max(t+n for t,_,_,_,_,n in net)-net[0][0])/1000 if net else 0
    body=sum(r[3] for r in net)
    shaping=host.buckets[tag]
    active_rate=measured_rate(net)
    speed=round(body*8/elapsed/1e6,4) if elapsed else None
    seen={r[1] for r in net if r[1]>=0}
    cap=tag!='controls'
    nominal=55 if tag.startswith('classic') else 2 if tag.startswith('metered') else 0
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
    profile=3 if cap else 1 if tag=="classic" else 2
    test(basic['profiles']==[profile],'receiver_profile')
    test(len(events('serverPlan'))==len(events('serverTracks'))==1,'metadata_count')
    test([v["v"] for v in events("serverH264")]==[int(profile==1)],'playable_rendition')
    test([v["v"] for v in events("serverHEVC")]==([1] if cap else []),'reject_hevc_only')
    if cap and first('serverHEVC') and first('serverH264'):
        test(first('serverHEVC')['at']<first('serverH264')['at'],'codec_order')
    test(first('choose') and abs(first('choose')['p']-80.981)<.02,'cold_resume')
    test(len(events('loadAck'))==1 and not events('engineRender'),'dispatch')
    test(not events('remote_text_cache'),'not_cold')
    test(body>0 and body<=attempts['bytes'] and len(seen)>=4 and any(38<=x<=41 for x in seen),'video_transfer')
    if cap:
        test(speed and 0<speed<=nominal*1.03,'invalid_shaper')
        test(active_rate and (50 if nominal==55 else 1.53)<=active_rate<=nominal*1.05 and shaping.charge>=body,'pipe_inconclusive')
    test(len(frames)>=10 and positions[-1]>=89.0 and positions[-1]-positions[0]>=6.0 and 0<gap<=1.5,'progression')
    test(any(87.21<=p<=90.2 for p in positions),'second_cue_not_reached')
    if off:
        test(not any(events(k) for k in ('indexDone','doc','bound','requestText','vtt','edit')),'unexpected_text_work')
    else:
        test(all(len(events(k))==1 for k in ('indexDone','doc','bound','requestText','vtt')),'index_or_document')
        test(len(events('edit'))==len(events('editAck'))<=1,'edit_ack')
        test(v and v['p']<cue[1] and any(cue[0]<=r['p']<cue[1] and r['at']>=v['at'] for r in frames),'missed_initial_cue')
        test(v and frames and v['at']<=frames[0]['at'],'not_ready_by_first_observed_playing_sample')
    panels=[[r['kind'],r['p'],r['v']] for r in rows if r['kind'] in ('prePanel','postPanel')]
    if tag=='controls':
        test(len(panels)==2 and [p[0] for p in panels]==['prePanel','postPanel'] and all(int(p[2])&1 for p in panels),'panel_publication')
    measured={'profile':profile,'controlSurfaces':panels,'mode':tag,'gate':not issue,'issues':issue,'loads':basic['loads'],'tapSeconds':marks,
              'firstVideo':positions[0] if positions else None,'lastPreCommand':positions[-1] if positions else None,
              'samples':len(frames),'maxPreCommandGap':gap,'framesVsClock':basic['aligned'],
              'activeTextAt':round(v['p'],3) if v else None,'textLead':basic['firstVTTBeforePlayingFrame'],
              'indexBytes':first('indexDone')['v'] if first('indexDone') else 0,
              'indexRanges':first('indexDone')['p'] if first('indexDone') else 0,
              'hlsBytes':body,'hlsRequests':len(net),'hlsWindow':elapsed,'hlsMbpsOverWindow':speed,
              'activeMbps':active_rate,'lagMs':round(1000*shaping.maxLag,2),'quanta':shaping.operations,'charged':shaping.charge,'segments':len(seen),'limitedToMbps':nominal if cap else None,'manual':basic['manual'],'retry':basic['retry'],
              'av':basic['av']}
    return measured

def paced_lab(lab,source):
    """Use one aggregate monotonic byte budget per profile.
    A delayed scheduler wake cannot make every subsequent read late. Carry at
    most 250 ms of credit; never grant initial credit or an unlimited burst.
    """
    import threading,types
    class Budget:
        def __init__(self,mbps):
            self.rate=mbps*1_000_000/8
            self.lock=threading.Lock();self.deadline=None;self.opened=0
            self.maxLag=0;self.operations=0;self.charge=0
        def begin(self):
            if not self.rate:return
            with self.lock:
                if not self.opened:self.deadline=time.monotonic()
                self.opened+=1
        def end(self):
            if not self.rate:return
            with self.lock:
                self.opened-=1
                assert self.opened>=0
        def take(self,n):
            if not self.rate:return
            with self.lock:
                now=time.monotonic()
                self.deadline=(now if self.deadline is None else max(self.deadline,now-.250))+n/self.rate
                due=self.deadline
                self.operations+=1;self.charge+=n
            while True:
                left=due-time.monotonic()
                if left<=0:break
                time.sleep(left)
            with self.lock:self.maxLag=max(self.maxLag,time.monotonic()-due)
    src=source.read_text()
    old='chunk=f.read(min(8192,end-start+1))'
    assert src.count(old)==1
    # Less sensitivity to coarse timer scheduling under simulator load.
    src=src.replace(old,'chunk=f.read(min(131072 if mode.startswith("classic") else 32768,end-start+1))')
    offset='t0=time.monotonic();sent=0;first=-1'
    finish='ordinal=-1 if item.suffix'
    assert src.count(offset)==src.count(finish)==1
    src=src.replace(offset,offset+';self.server.buckets[mode].begin()')
    src=src.replace(finish,'self.server.buckets[mode].end()\n            '+finish)
    copy=types.ModuleType('paced_loopback')
    exec(compile(src,'paced_loopback.py','exec'),copy.__dict__)
    copy.Bucket=Budget
    return copy

def measured_rate(net):
    # Active intervals (union) quantify pipe throughput separately from
    # periods when the AVPlayer client asked for no data.
    total,previous=0,-1
    for start,_,_,_,_,duration in sorted(net):
        end=start+duration
        total+=max(0,end-max(previous,start))
        previous=max(previous,end)
    if not total:return None
    return round(sum(r[3] for r in net)*8/total/1000,4)

def one_case(common,root,host,report,mode,limit=320):
    """Observe one XCTest without changing the app or the 40 s media deadline.
    Keep redacted evidence on timeout. A test/tool timeout is NOT success."""
    import threading
    worker=report['arm']
    fn=report['selectors'][mode]
    args=common+['-only-testing:'+fn,'-resultBundlePath',str(root.parent/(mode+'.xcresult')),'test-without-building']
    began=time.monotonic()
    report['phase']='test-without-building'
    report['attemptedNative']=True
    keys=('handoff','sourceList','source','tapped','choose','serverPlan','serverTracks','manifest',
          'remoteLoad','loadAck','doc','bound','edit','vtt','frame','senderClock','issue','consent','finished')
    done=threading.Event()
    def pulse():
        while not done.wait(40):
            rows=host.rows(mode)
            stats={k:sum(r['kind']==k for r in rows) for k in keys}
            print(json.dumps({'pulse':mode,'group':worker,'seconds':round(time.monotonic()-began),'counts':stats},separators=(',',':')),flush=True)
    thread=threading.Thread(target=pulse,daemon=True);thread.start()
    print('QA: isolated '+worker+' '+mode,flush=True)
    try:
        try:
            p=sp.run(args,cwd=root,stdout=sp.PIPE,stderr=sp.STDOUT,timeout=limit)
            code=p.returncode
            raw=p.stdout or b''
        except sp.TimeoutExpired as e:
            code=124
            raw=e.stdout or b''
    finally:
        done.set();thread.join(timeout=3)
    if code:report['locations'](raw)
    # Whitelist only progress and numeric transitions, never raw Xcode text.
    hints={k:int(pattern in raw) for k,pattern in (
        ('started',b'Test Case'),('bootWait',b'Waiting for'),
        ('unresponsive',b'not responsive'),('terminate',b'Terminate'),('timedOut',b'timed out'))}
    time.sleep(.8)
    basic=report['score'](host)[mode]
    row=dict(arm=worker,**analyze(host,mode,basic,report['cue']))
    row.update(testExit=code,testSeconds=round(time.monotonic()-began,2),infra=hints)
    if code:
        row['issues'].append('harness_timeout' if code==124 else 'xctest_failed')
        row['gate']=False
    report['rows'].append(row)
    print(json.dumps(row,separators=(',',':')),flush=True)
    return code

def group_tests(stage,score89):
    """Only matched 55 Mbps Gen 3 ON and OFF. No implicit stress result."""
    import inspect
    source=inspect.getsource(stage.ios)
    # A cold iOS runtime can exceed the old general 140 s simctl timeout.
    # Compile first, then boot exactly the new device with one bootstatus -b.
    # Do not change any XCTest, media or timing acceptance budget.
    old_boot="        xcrun('boot',udid)\n        xcrun('bootstatus',udid,'-b')"
    assert source.count(old_boot)==1
    source=source.replace(old_boot,"        print('QA: isolated device created; compile before boot',flush=True)")
    a=source.index("        print('QA: nine")
    b=source.index("        report['phase']='complete'",a)
    source=source[:a]+"""
        def boot_private_device():
            report['phase']='dedicated-simulator-boot'
            before=time.monotonic()
            print('QA: cold isolated boot starting',flush=True)
            try:
                call(['xcrun','simctl','bootstatus',udid,'-b'],timeout=420,opaque=True)
            finally:
                print('QA: cold boot phase seconds',round(time.monotonic()-before,2),flush=True)
            print('QA: isolated boot complete',flush=True)
        boot_private_device()
        report['selectors']={m:NAME+'/QAPlayerUITests/'+score89.CASES[m] for m in PRIMARY}
        report['locations']=compiler_locations
        report['score']=score89.score
        report['rows']=[]
        report['nativeExit']=0
        for index,mode in enumerate(PRIMARY):
            code=one_case(common,root,host,report,mode)
            if code:report['nativeExit']=code
            if code==124 and index+1<len(PRIMARY):
                # Never reuse an abandoned runner or its app lifecycle.
                xcrun('shutdown',udid)
                boot_private_device()
"""+source[b:]
    scope=dict(vars(stage),PRIMARY=PRIMARY,one_case=one_case)
    exec(compile(source,'paired_ios.py','exec'),scope)
    # Retain every original gate, substituting only the expected pipe rate.
    expected="(host.buckets[mode].rate>0)==(family=='metered')"
    target="host.buckets[mode].rate=={'classic':55,'metered':2,'controls':0}[family]*125000"
    metrics=inspect.getsource(score89.score)
    assert metrics.count(expected)==1
    exec(compile(metrics.replace(expected,target),'paired_score.py','exec'),vars(score89))
    return scope['ios']

def check_pipe(lab,media):
    import concurrent.futures,urllib.request
    with lab.serve(media,2.0) as host:
        host.buckets['classic']=lab.Bucket(55)
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
        for mode,nominal in [('classic',55)]:
            def download(part):
                url='http://127.0.0.1:%s/video/%s/ita-%03d.ts'%(host.server_port,mode,part)
                with opener.open(url,timeout=10) as r:return len(r.read())
            parts=list(range(35,58)) if nominal==55 else list(range(40,47))
            with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
                served=sum(pool.map(download,parts))
            for _ in range(25):
                with host.lock:
                    if len(host.network[mode])==len(parts):break
                time.sleep(.02)
            with host.lock:
                net=sorted(host.network[mode]);q=host.buckets[mode]
            assert len(net)==len(parts) and q.charge==served and q.opened==0
            active=measured_rate(net)
            print(json.dumps({'calibrationOnly':True,'nominalMbps':nominal,'bytes':served,'activeMbps':active,
                         'maxOversleepMs':round(1000*q.maxLag,2)},separators=(',',':')),flush=True)
            assert active and 0<active<=nominal*1.05

def main():
    cli=argparse.ArgumentParser()
    cli.add_argument('repo',type=Path);cli.add_argument('app');cli.add_argument('old',type=Path);cli.add_argument('media',type=Path)
    cli.add_argument('--control',required=True)
    cli.add_argument('--ios',action='store_true')
    a=cli.parse_args()
    base=a.repo.resolve();media=a.media.resolve();sys.path.insert(0,str(a.old.resolve()))
    import stage89 as stage,score89,loopback89,compare89
    assert __debug__ and compare89.contract()==OLD
    loopback89=paced_lab(loopback89,a.old/"loopback89.py")
    assert stage.call(['git','-C',base,'rev-parse',a.app+'^{tree}']).decode().strip()==TREE
    assert stage.call(['git','-C',base,'rev-parse',a.control+'^{tree}']).decode().strip()==BASE
    assert stage.call(['git','-C',base,'diff','--name-status',a.control,a.app]).decode().splitlines()==["M\tCastRemote/CastController.swift"]
    cue=measure(media)
    files={p:stage.digest(p.read_bytes()) for p in media.rglob('*') if p.is_file()}
    score89.CASES={k:score89.CASES[k] for k in MODES}
    loopback89.events.update(EVENTS)
    paired_ios=group_tests(stage,score89)
    check_pipe(loopback89,media)
    groups={}
    with tempfile.TemporaryDirectory(prefix='Cast90-') as tmp:
        lock=Path(tmp)/'Podfile.lock'
        for name,sha,tree in (('candidate',a.app,TREE),('control',a.control,BASE)):
            with loopback89.serve(media,2.0) as host:
                for tag in ('classic','classicOff'):host.buckets[tag]=loopback89.Bucket(55)
                work=Path(tmp)/name;work.mkdir();out=work/'App'
                info=stage.export(base,sha,out);assert info['tree']==tree
                info.update(stage.patch(out,host.server_port,media))
                assert info['planSignature']
                instruments(out,stage)
                assert all(v==stage.digest((out/k).read_bytes()) for k,v in info['unchanged'].items())
                n=stage.preflight(out)
                print('Pinned app tree:',tree,'controller before observer pulses:',info['controllerRecovered'],'parsed:',n,flush=True)
                if not a.ios:continue
                info.update(arm=name,cue=cue)
                try:paired_ios(out,host,info,lock)
                except Exception as e:
                    print('Lab failure:',name,info.get('phase'),type(e).__name__,flush=True);return 2
                assert all(stage.digest(p.read_bytes())==h for p,h in files.items())
                assert info['compiled'] and info['attemptedNative'] and info['phase']=='complete'
                results=info['rows']
                assert tuple(row['mode'] for row in results)==MODES
                ok=all(row['gate'] for row in results if row['mode'] in PRIMARY) and info['nativeExit']==0
                print(json.dumps({'arm':name,'simulatorOnly':True,'physical':False,'releaseApproval':False,
                    'simulator':info['iOS'],'xcode':info['xcode'],'podsDigest':info['pods'],'nativeExit':info['nativeExit'],'primaryPassed':ok,'stressPassed':None,'controlsTested':False}),flush=True)
                groups[name]=dict(rows=results,success=ok,xcode=info['xcode'],sdk=info['iOS'],pods=info['pods'],status=info['nativeExit'])
        if not a.ios:
            print('Host staging only, no simulator or physical result.');return 0
    base=groups['control'];test=groups['candidate']
    comparable=base['status']==0 and all(base[k]==test[k] for k in ('xcode','sdk','pods'))
    def gap(x,y):return round(y-x,3) if x is not None and y is not None else None
    def load_to_frame(row):return gap(row['tapSeconds']['remoteLoad'],row['tapSeconds']['frame'])
    for a,b in zip(base['rows'],test['rows']):
        assert a['mode']==b['mode']
        known={'not_ready_by_first_observed_playing_sample','missed_initial_cue'}
        valid=not set(a['issues']).difference(known) and b['gate'] and a['indexBytes']==b['indexBytes'] and a['indexRanges']==b['indexRanges']
        if a['mode'] in PRIMARY:comparable=comparable and valid
        print(json.dumps({'pair':a['mode'],'comparable':valid,'tapToFrameDelta':gap(a['tapSeconds']['frame'],b['tapSeconds']['frame']),
            'loadToFrameDelta':gap(load_to_frame(a),load_to_frame(b)),'vttLeadDelta':gap(a['textLead'],b['textLead']),
            'activeReadMbps':[a['activeMbps'],b['activeMbps']]},separators=(',',':')),flush=True)
    print(json.dumps({'eligiblePair':comparable,'primaryCandidatePassed':test['success'],'physical':False,'releaseApproval':False}),flush=True)
    return 0 if comparable and test['success'] else 1
if __name__=='__main__':sys.exit(main())
