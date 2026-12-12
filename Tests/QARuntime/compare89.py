#!/usr/bin/env python3
"""Compare both reviewed app trees on exactly one shared synthetic fixture set.
No user accounts, screenshots, device, publication, auto-promotion, raw logs or AVPlayer workarounds.
A completed Linux preflight is NOT an iOS run. See README for the gate and its limits.
"""
import argparse,hashlib,json,os,re,sys,tempfile
from pathlib import Path
import stage89 as stage,score89,loopback89
PIN={'baseline':'5cb0bd566cc9657b3efb2f1e08dfc43f70b7778b','candidate':'52018ea19e3c6ec5d5101537083a38abe8fdbd1b'}
FILES=['QAEnvironment.swift','QAPlayerUITests.swift','QAReceiver.swift','loopback89.py','stage89.py','score89.py','compare89.py','fixtures89.py','verify-index.mjs']
def contract():
    code={n:(stage.HERE/n).read_bytes() for n in FILES}
    methods=re.findall(r'func (test[A-Za-z]+)\(\) async throws \{try await exercise\("([A-Za-z]+)"\)\}',code['QAPlayerUITests.swift'].decode())
    assert len(methods)==len(score89.CASES)==9 and {s:m for m,s in methods}==score89.CASES
    env=code['QAEnvironment.swift'].decode()
    names=json.loads(re.search(r'\["classic".*?\](?=\.contains\(s\))',env).group(0))
    assert set(names)==set(score89.CASES)
    assert 'playImmediately' not in code['QAReceiver.swift'].decode() and 'automaticallyWaitsToMinimizeStalling' not in code['QAReceiver.swift'].decode()
    return stage.digest(b''.join(name.encode()+b'\0'+v for name,v in sorted(code.items())))
def pins(repo,base,trial):
    out={}
    for name,value in [('baseline',base),('candidate',trial)]:
        if not re.fullmatch('[a-f0-9]{40}',value):raise ValueError('Full commit IDs required')
        sha=stage.call(['git','-C',repo,'rev-parse',value+'^{commit}']).decode().strip()
        tree=stage.call(['git','-C',repo,'rev-parse',value+'^{tree}']).decode().strip()
        if sha!=value or tree!=PIN[name]:raise ValueError('Unexpected app tree')
        out[name]=sha
    return out
def one(report,repo,rev,lab,work,media,fixture,native):
    info=report['app'][lab]={'phase':'checking','compiled':False,'attemptedNative':False}
    info['phase']='verify_common_input'
    assert contract()==report['labSHA256'] and fixture==stage.validateFixtures(media)
    info['phase']='stage'
    with tempfile.TemporaryDirectory(prefix=lab+'-',dir=work) as tmp,loopback89.serve(media,2.0) as host:
        out=Path(tmp)/'App'
        info.update(stage.export(repo,rev,out))
        assert info['tree']==PIN[lab]
        info.update(stage.patch(out,host.server_port,media))
        assert info['planSignature']==(lab=='candidate')
        info['podfile']=stage.digest((out/'Podfile').read_bytes())
        info['phase']='parse'
        info['parsedSwiftFiles']=stage.preflight(out)
        info['phase']='preflight'
        print('QA: staged '+lab+' tree '+info['tree']+', Swift files '+str(info['parsedSwiftFiles']),flush=True)
        if native:
            stage.ios(out,host,info,work/'Podfile.lock')
            assert info['compiled'] and info['attemptedNative'] and info['phase']=='complete'
            for mode,row in info['cases'].items():
                print(json.dumps({lab+'_'+mode:row},separators=(',',':')),flush=True)
def evaluate(base,trial):
    assert base['compiled'] and trial['compiled'] and base['attemptedNative'] and trial['attemptedNative']
    assert all(base[k]==trial[k] for k in ('xcode','iOS','deviceType','pods','podfile'))
    value=score89.compare(base['cases'],trial['cases'])
    # Only the candidate API has a receiver parameter. Record wiring separately, not as a change in playback score.
    value['profileWiring']=all(row['profiles']==[1 if mode.startswith(('classic','metered')) else 2]*row['loads'] and row['loads']>=1
                             for mode,row in trial['cases'].items())
    value['candidateGate']=trial['nativeExit']==0 and value['candidatePass'] and value['profileWiring']
    value['verifiedImprovement']=value['candidateGate'] and value['firstStimulusReproduced']
    return value
def main(argv=None):
    cli=argparse.ArgumentParser()
    cli.add_argument('repository',type=Path);cli.add_argument('base');cli.add_argument('trial')
    cli.add_argument('--fixtures',type=Path,required=True);cli.add_argument('--report',type=Path,required=True)
    cli.add_argument('--ios',action='store_true',help='Opt in to two fresh simulator runs on a dedicated authorized macOS host.')
    args=cli.parse_args(argv)
    repo=args.repository.resolve();media=args.fixtures.resolve();file=args.report.resolve()
    if not __debug__ or file.exists() or not file.parent.is_dir() or repo in file.parents or media in file.parents:
        cli.error('Choose a new report path outside fixtures and checkout; assertions must be active')
    rec={'phase':'verify','app':{},'physical':False,'streamingProfile':False,'releaseApproval':False,
        'network':'2 Mbps loopback receiver HLS only on metered modes','requestedNative':args.ios,'nativeCompared':False}
    try:
        rev=pins(repo,args.base,args.trial)
        rec['labSHA256']=contract()
        fixture=stage.validateFixtures(media);rec['fixture']=fixture
        with tempfile.TemporaryDirectory(prefix='Cast-Paired-') as tmp:
            for tag,sha in rev.items():
                rec['phase']=tag
                one(rec,repo,sha,tag,Path(tmp),media,fixture,args.ios)
        rec['phase']='comparability'
        assert rec['labSHA256']==contract() and fixture==stage.validateFixtures(media)
        a,b=rec['app'].values()
        assert a['unchanged']['CastRemote/CastRemoteApp.swift']==b['unchanged']['CastRemote/CastRemoteApp.swift']
        assert a['podfile']==b['podfile']
        if args.ios:
            rec['evidence']=evaluate(a,b);rec['nativeCompared']=True
            print(json.dumps({'comparison':rec['evidence']},separators=(',',':')),flush=True)
        rec['phase']='complete'
    except Exception as e:
        rec['failure']=type(e).__name__
        print('QA: blocked in '+rec['phase']+' / '+str(list(rec['app'].values())[-1].get('phase') if rec['app'] else 'initial')+'; '+rec['failure'],flush=True)
    with file.open('x') as out:json.dump(rec,out,indent=2,sort_keys=True)
    if 'failure' in rec:return 2
    if not args.ios:
        print('QA: host staging only. No native approval.');return 0
    if not rec['evidence']['verifiedImprovement']:
        print('QA: comparison inconclusive or gate failed. No promotion.');return 1
    print('QA: paired simulator gate only. No physical Cast or account approval.');return 0
if __name__=='__main__':sys.exit(main())
