#!/usr/bin/env python3
"""Diagnostic isolation only: in-simulator sender with a preselected synthetic
handoff. Never treats simulator-only evidence as XCUITest completion, physical
Cast rendering or a release. No external login, account or media service.
"""
import argparse, hashlib, inspect, json, os, plistlib, subprocess as sp, sys, tempfile, time
from pathlib import Path
from split90 import split_lab,profile
import playback90 as q
APP='app.example.castbridge'
DUMMY='stremiocast://open?ticket=cbqa_synthetic_only_2026_test'
WANTED='file:cbqa.720p hevc eac3.mkv'
def instrument(root,stage):
    # No tap event injection: Stremio has already resolved the intended file.
    # Exact BridgeHandoff.matchedSource must succeed or there is no play attempt.
    p=root/'QAEnvironment.swift'
    field='"subtitleLanguage":"it"'
    p.write_text(stage.swap(p.read_text(),field,field+',"selection":"'+WANTED+'"'))
    p=root/'CastRemote/CastController.swift'
    signature='    func refreshConnection(retryImmediately: Bool = false) {'
    p.write_text(stage.swap(p.read_text(),signature,signature+'\n        QALab.event("controllerReady")'))
    assert 'let selected = data.matchedSource(in: found)' in p.read_text()
    assert 'prepareChosenSource(selected)' in p.read_text()
    # Do not change the app entry, view, media pipeline, receiver or assertions.

def check_motion(rows):
    v=[x for x in rows if x['kind']=='frame' and x['load']==1]
    k=[x for x in rows if x['kind']=='senderClock' and x['load']==1]
    return (len(v)>=10 and len(k)>=3 and v[-1]['p']>=89 and
            v[-1]['p']-v[0]['p']>=6 and any(87.21<=x['p']<=90.2 for x in v) and
            any(x['p']>=84.981 for x in k) and k[-1]['p']>=89)
def diagnostic(host,name,raw,cue,stagecode,arrived):
    rows=host.rows(name);events={}
    for x in rows:events.setdefault(x['kind'],x)
    start=events.get('choose',{}).get('at')
    def rel(k):return round(events[k]['at']-start,3) if start is not None and k in events else None
    data=q.analyze(host,name,raw,cue)
    # UI test markers are intentionally absent in this *separate* diagnostic.
    # Retain every original UI failure, and never award a UI pass here.
    assert not events.get('tapped') and not events.get('finished')
    assert not data['gate'] and 'invalid_tapped' in data['issues'] and 'invalid_finished' in data['issues']
    info=dict(mode=name,origin='choose',uiTested=False,uiGate=False,release=False,
        notPhysical=True,originalIssues=data['issues'],motionWindow=check_motion(rows),
        chosenOnce=sum(r['kind']=='choose' for r in rows)==1,
        firstCueInTime=data['textLead']>=0 if data['textLead'] is not None else None,
        firstVideo=data['firstVideo'],lastVideo=data['lastPreCommand'],resumeAtText=data['activeTextAt'],
        maxGap=data['maxPreCommandGap'],clockMatches=data['framesVsClock'],samples=data['samples'],
        phases={k:rel(k) for k in ('handoff','sourceList','source',*data['tapSeconds'].keys())},
        profile=data['profile'],neutral=data['manual']==0,loads=data['loads'],
        index=[data['indexBytes'],data['indexRanges']],retries=data['retry'],transport=profile(host,name),
        hlsBytes=data['hlsBytes'],wireWindowMbps=data['hlsMbpsOverWindow'],
        videoWait=(data['av'] or {}).get('wait',[]),videoErrors=(data['av'] or {}).get('errors',[]),exit=stagecode)
    # No substitution of sent/ACK for cue receipt. The original senderClock
    # rule also requires the UI's finished marker; retain its absence in raw.
    faults=[x for x in data['issues'] if x not in ('invalid_tapped','invalid_finished','no_confirmed_motion')]
    if not arrived or not info['motionWindow']:faults.append('insufficient_motion_in_40_seconds')
    if not info['chosenOnce'] or start is None or rel('remoteLoad') is None or rel('remoteLoad')<0:
        faults.append('preselected_source_not_confirmed')
    if stagecode!='complete':faults.append('infrastructure')
    if not data['av']:faults.append('no_av_observation')
    if info['videoErrors']:faults.append('av_errors')
    if not name.endswith('Off') and info['firstCueInTime'] is not True:
        faults.append('cue_not_confirmed')
    info.update(diagnosticIssues=faults)
    return info
def simctl(op,device,*args,limit=75,env=None):
    if op not in ('install','launch','terminate','openurl'):raise ValueError('unsupported simulator operation')
    child=os.environ.copy()
    if env:
        assert op=='launch' and set(env)=={'SIMCTL_CHILD_CAST_QA_CASE'} and env['SIMCTL_CHILD_CAST_QA_CASE'] in q.PRIMARY
        child.update(env)
    result=sp.run(['xcrun','simctl',op,device,*map(str,args)],env=child,
        stdout=sp.DEVNULL,stderr=sp.DEVNULL,timeout=limit)
    if result.returncode:raise RuntimeError('simctl '+op)
def wait_for(host,name,predicate,deadline):
    while time.monotonic()<deadline:
        if predicate(host.rows(name)):return True
        time.sleep(.15)
    return False
def measure_case(device,mode,host,report):
    assert mode in q.PRIMARY
    assert not host.rows(mode)
    phase='launch';started=time.monotonic()
    tready=openT=motionT=None;arrived=False;launched=False
    try:
        # Keep startup, dispatch, *40 s unchanged media window* and process
        # termination separate. No state rescue or second command.
        simctl('launch',device,APP,'-AppleLanguages','(it)','-AppleLocale','it_IT',
           '-cast.updates.automatic','NO','-cast.stremio.enabled','NO','-cast.stremio.resume','NO',
           env={'SIMCTL_CHILD_CAST_QA_CASE':mode})
        launched=True
        phase='ready'
        if not wait_for(host,mode,lambda seq:any(r['kind']=='controllerReady' for r in seq),started+120):
            raise TimeoutError(phase)
        tready=time.monotonic()
        if any(x['kind'] in ('choose','remoteLoad','handoff') for x in host.rows(mode)):
            raise RuntimeError('unexpected cold boot content')
        phase='dispatch'
        openT=time.monotonic()
        simctl('openurl',device,DUMMY,limit=35)
        phase='observation'
        arrived=wait_for(host,mode,check_motion,openT+40)
        if arrived:
            motionT=time.monotonic()
            time.sleep(.7)
        phase='complete' if arrived else 'media_window_elapsed'
    except (TimeoutError,sp.TimeoutExpired,RuntimeError) as e:
        phase=phase+'_'+type(e).__name__
    finally:
        if launched:
            try:simctl('terminate',device,APP,limit=65)
            except (TimeoutError,sp.TimeoutExpired,RuntimeError):phase+='_terminate_error'
    time.sleep(.6)
    result=diagnostic(host,mode,report['score'](host)[mode],report['cue'],phase,arrived)
    result.update(arm=report['arm'],launchReady=round(tready-started,3) if tready else None,
        motionSeconds=round(motionT-openT,3) if motionT is not None else None)
    print(json.dumps(result,separators=(',',':')),flush=True)
    report['rows'].append(result)
    if 'terminate_error' in phase:raise RuntimeError('did not close dedicated app')
def direct(stage,score89):
    # Use the same reviewed build, simulator, sender and quality gate.
    q.group_tests(stage,score89)
    source=inspect.getsource(stage.ios)
    boot="        xcrun('boot',udid)\n        xcrun('bootstatus',udid,'-b')"
    assert source.count(boot)==1;source=source.replace(boot,"        print('QA: created a new isolated simulator',flush=True)")
    a=source.index("        print('QA: nine")
    b=source.index("        report['phase']='complete'",a)
    source=source[:a]+"""
        report['phase']='dedicated-simulator-boot'
        call(['xcrun','simctl','bootstatus',udid,'-b'],timeout=420,opaque=True)
        report['phase']='install'
        app=root.parent/'Derived/Build/Products/Debug-iphonesimulator/CastRemote.app'
        info=plistlib.loads((app/'Info.plist').read_bytes())
        assert info.get('CFBundleIdentifier')==APP and 'iPhoneSimulator' in info.get('CFBundleSupportedPlatforms',[])
        simctl('install',udid,app,limit=120)
        report['rows']=[];report['score']=score89.score
        report['phase']='calibration-while-simulator-idle'
        print('QA: idle simulator calibration',flush=True)
        check(pipe,media)
        report['phase']='sender-isolation'
        for mode in paired:measure_case(udid,mode,host,report)
"""+source[b:]
    scope=dict(vars(stage),paired=q.PRIMARY,check=q.check_pipe,APP=APP,measure_case=measure_case,simctl=simctl)
    exec(compile(source,'private_direct.py','exec'),scope)
    return scope['ios']

def main():
    cli=argparse.ArgumentParser()
    cli.add_argument('repo',type=Path);cli.add_argument('app');cli.add_argument('old',type=Path);cli.add_argument('media',type=Path)
    cli.add_argument('--control',required=True);cli.add_argument('--ios',action='store_true')
    a=cli.parse_args();base=a.repo.resolve();media=a.media.resolve();sys.path.insert(0,str(a.old.resolve()))
    import stage89 as stage,score89,loopback89,compare89
    assert __debug__ and compare89.contract()==q.OLD
    for sha,tree in ((a.app,q.TREE),(a.control,q.BASE)):
        assert stage.call(['git','-C',base,'rev-parse',sha+'^{tree}']).decode().strip()==tree
    assert stage.call(['git','-C',base,'diff','--name-status',a.control,a.app]).decode().splitlines()==["M\tCastRemote/CastController.swift"]
    cue=q.measure(media)
    files={p:stage.digest(p.read_bytes()) for p in media.rglob('*') if p.is_file()}
    shared='\n'.join(str(p.relative_to(media))+':'+files[p] for p in sorted(files))
    print(json.dumps({'fixtureFiles':len(files),'fixtureDigest':hashlib.sha256(shared.encode()).hexdigest()}),flush=True)
    pipe=split_lab(loopback89,a.old/'loopback89.py')
    pipe.events.update(q.EVENTS+('controllerReady',))
    score89.CASES={k:score89.CASES[k] for k in q.PRIMARY}
    run=direct(stage,score89)
    run.__globals__.update(pipe=pipe,media=media)
    q.check_pipe(pipe,media)
    results={}
    with tempfile.TemporaryDirectory(prefix='Cast90-') as tmp:
        lock=Path(tmp)/'Podfile.lock'
        for name,sha,tree in (('candidate',a.app,q.TREE),('control',a.control,q.BASE)):
            with pipe.serve(media,2.0) as host:
                for mode in q.PRIMARY:host.buckets[mode]=pipe.Bucket(55)
                work=Path(tmp)/name;work.mkdir();out=work/'App'
                info=stage.export(base,sha,out);assert info['tree']==tree
                info.update(stage.patch(out,host.server_port,media))
                assert info['planSignature']
                q.instruments(out,stage)
                instrument(out,stage)
                assert all(v==stage.digest((out/k).read_bytes()) for k,v in info['unchanged'].items())
                n=stage.preflight(out)
                print('Pinned app tree:',tree,'controller before observer pulses:',info['controllerRecovered'],'parsed:',n,flush=True)
                if not a.ios:continue
                info.update(arm=name,cue=cue)
                try:run(out,host,info,lock)
                except Exception as e:
                    print('Lab failure:',name,info.get('phase'),type(e).__name__,flush=True);return 2
                assert all(stage.digest(p.read_bytes())==h for p,h in files.items())
                assert info['compiled'] and info['phase']=='complete'
                assert tuple(r['mode'] for r in info['rows'])==q.PRIMARY
                print(json.dumps({'assembled':name,'os':info['iOS'],'xcode':info['xcode'],'podsDigest':info['pods'],
                                  'controllerDigest':info['controllerRecovered'],'senderOnly':True}),flush=True)
                results[name]=info
        if not a.ios:
            print('Host staging only, no simulator or physical result.');return 0
    base=results['control'];test=results['candidate']
    same=all(base[k]==test[k] for k in ('xcode','iOS','pods'))
    known={'not_ready_by_first_observed_playing_sample','missed_initial_cue','cue_not_confirmed'}
    for old,new in zip(base['rows'],test['rows']):
        same=bool(same and not set(old['diagnosticIssues']).difference(known) and not new['diagnosticIssues']
            and old['index']==new['index'] and old['profile']==new['profile']==3)
    print(json.dumps({'diagnosticComparable':same,'uiTested':False,'uiGate':False,'release':False,'physical':False}))
    return 0 if same else 1
if __name__=='__main__':sys.exit(main())
