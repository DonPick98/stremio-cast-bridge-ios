#!/usr/bin/env python3
"""Stage a pinned copy of Cast Bridge with test-only transport substitutions.
NEVER edits input. Simulator-only; no ad-hoc signing for devices, releases or uploads."""
import os,subprocess as sp,sys,hashlib,shutil,re,platform,tempfile,time,struct,json,plistlib,argparse
from xml.etree import ElementTree as ET
from pathlib import Path
from loopback89 import serve,modes,probe_summary
from range89 import generate_ab
HERE=Path(__file__).resolve().parent
PROJECT='CastRemote.xcodeproj'
MEMBERS=('CastRemote','Sources','Shared','CastLiveActivity','Resources','ThirdParty','ThirdPartyLicenses','ThirdPartyNotices',PROJECT,'Podfile')
APP='E10000000000000000000001'
TARGET='FFFA00000000000000000099'
NAME='CastRemoteQAUITests'
SCRIPT='QACastRuntime'
def compiler_locations(data):
    # Keep only source identifiers and fixed error families, never raw compiler/app output.
    categories=('no such module','cannot find','has no member','cannot convert','not convertible',
                'requires that','is ambiguous','must be unwrapped','must be declared','not marked',
                'is inaccessible','actor-isolated','no exact matches','ambiguous use','expected ',
                'cannot infer','extraneous argument','missing argument','argument labels','requires explicit',
                'failed to build','undefined symbols','linker command','code signing','no profiles',
                'unable to find a destination','failed to install','test runner','failed to launch')
    seen=set()
    for line in data.decode(errors='ignore').splitlines():
        if 'error:' not in line and 'failed:' not in line:continue
        point=re.search(r'([A-Za-z0-9_+-]+\.(?:swift|mm|m|h)):(\d{1,6})(?::(\d{1,5}))?:',line)
        identifier=':'.join((v or '0') for v in point.groups()) if point else 'toolchain'
        family=next((k.strip() for k in categories if k in line.lower()),'other')
        if (identifier,family) not in seen:
            print('QA issue: '+identifier+' ['+family+']',flush=True)
            seen.add((identifier,family))
        if len(seen)>=12:break
def call(args,cwd=None,timeout=60,opaque=False):
    p=sp.run(list(map(str,args)),stdout=sp.PIPE,stderr=sp.STDOUT,timeout=timeout,cwd=cwd)
    if p.returncode:
        # Never publish Xcode/Pods logs. Only synthetic identifiers and counts may leave this run.
        if opaque and str(args[0])=='xcodebuild':compiler_locations(p.stdout)
        if opaque:raise RuntimeError('Tool '+str(args[0])+' failed, exit '+str(p.returncode))
        raise RuntimeError(p.stdout.decode(errors='replace')[-1600:])
    return p.stdout
def digest(src):return hashlib.sha256(src).hexdigest()
def swap(t,old,new):
    if t.count(old)!=1:raise RuntimeError('Unexpected input shape: single match required for '+old[:62])
    return t.replace(old,new,1)
def export(repo,sha,out):
    if not re.fullmatch('[a-f0-9]{40}',sha):raise ValueError('Pin a full 40-character commit')
    tree=call(['git','-C',repo,'rev-parse',sha+'^{tree}']).decode().strip()
    paths=call(['git','-C',repo,'ls-tree','-r','-z',sha,'--',*MEMBERS]).split(b'\0')
    files=[i.split(b'\t',1) for i in paths if i]
    if not files:raise RuntimeError('Empty commit')
    out.mkdir()
    raw=sp.run(['git','-C',str(repo),'cat-file','--batch'],input=b''.join(f[0].split()[2]+b'\n' for f in files),
               stdout=sp.PIPE,stderr=sp.PIPE,check=True).stdout
    cursor=0
    for meta,path in files:
        mode,kind,oid=meta.split()
        assert kind==b'blob' and mode in (b'100644',b'100755')
        rel=Path(path.decode())
        assert not rel.is_absolute() and '..' not in rel.parts and rel.parts[0] in MEMBERS
        dest=out/rel;dest.parent.mkdir(exist_ok=True,parents=True)
        a=raw.index(b'\n',cursor);obj,t,length=raw[cursor:a].split()
        assert t==b'blob' and oid==obj
        cursor=a+1;data=raw[cursor:cursor+int(length)];cursor+=int(length)+1
        assert hashlib.sha1(b'blob '+length+b'\0'+data).hexdigest().encode()==oid
        dest.write_bytes(data)
        if mode==b'100755':dest.chmod(0o700)
    assert cursor==len(raw)
    return dict(sha=sha,tree=tree,exportedFiles=len(files))
def patch(out,port,media):
    unmodified=['CastRemote/CastRemoteApp.swift','CastRemote/ContentView.swift','Sources/EmbeddedMediaEngine.swift','Sources/CaptionFFmpeg.swift','Sources/PlaybackState.swift','Sources/PlaybackPreferences.swift','Sources/IndexedCaptionExtraction.swift']
    snap={s:digest((out/s).read_bytes()) for s in unmodified}
    f=out/'CastRemote/CastController.swift';s=f.read_text();original=s
    # Compile-time aliases are mechanically reversible. Do not remove any controller functions or branches.
    keys=['Request','RequestDelegate','SessionManagerListener','RemoteMediaClientListener','MediaStatus','CastContext','SessionManager','Session','CastSession','Device','RemoteMediaClient']
    replace={'GCK'+k:'QA'+k for k in keys}
    replace.update({'RDNativeResolver':'QARDNativeResolver','CastDirectControl':'QACastDirectControl'})
    hits={}
    for k,v in replace.items():
        assert not re.search(r'\b'+v+r'\b',s)
        s,count=re.subn(r'\b'+k+r'\b',v,s)
        assert count>0,k
        hits[k]=count
    key='AddonConfigStore.load(provider:'
    s=swap(s,key,'QALabConfig.load(provider:')
    audit=s.replace('QALabConfig.load(provider:',key)
    for k,v in replace.items():audit=re.sub(r'\b'+v+r'\b',k,audit)
    assert audit==original, 'Controller altered outside test transport'
    f.write_text(s)
    f=out/'Sources/IndependentCaptions.swift'
    s,n=re.subn(r'\bGCKCastSession\b','QACastSession',f.read_text());assert n==2
    f.write_text(s)
    f=out/'CastRemote/BridgeClient.swift'
    f.write_text(swap(f.read_text(),'static let shared = BridgeClient()','static let shared = BridgeClient(session: QABridgeProtocol.makeSession())'))
    f=out/'Sources/CastWire.swift'
    marker='static func localIPv4(_ host: String) -> Bool {'
    f.write_text(swap(f.read_text(),marker,marker+'\n#if targetEnvironment(simulator) && CAST_RUNTIME_TESTING\n        if host=="127.0.0.1" {return true}\n#endif\n'))
    # Observe the request class only; do not change Range support or the producer.
    f=out/'Sources/LocalStreamProxy.swift'
    original=f.read_text()
    point='} else { self.connectProducer(id,method:method) }'
    probe='QALab.observeProxy(received,method:method,warm:self.warm?.ready == true); '
    patched=swap(original,point,point.replace('self.connectProducer',probe+'self.connectProducer'))
    assert patched.replace(probe,'')==original
    f.write_text(patched)
    f=out/'Sources/PlaybackDiagnostics.swift'
    marker='static func record(_ event:DiagnosticRecorder.Event,_ fields:[String:String] = [:]) { shared.record(event,fields) }'
    f.write_text(swap(f.read_text(),marker,marker.replace('shared.record(event,fields)','shared.record(event,fields); QALab.observe(fields)')))
    for name in ['QAEnvironment.swift','QAReceiver.swift','QAPlayerUITests.swift']:
        s=(HERE/name).read_text().replace('__QA_PORT__',str(port));assert '__QA_' not in s
        (out/name).write_text(s)
    for name in ('qa-h264.mkv','qa-hevc.mkv','qa-ab.mp4'):
        source=media/name
        if not source.is_file() or source.is_symlink():raise RuntimeError('Generate real synthetic fixtures first.')
        shutil.copyfile(source,out/name)
    add_project(out)
    assert all(v==digest((out/k).read_bytes()) for k,v in snap.items())
    return dict(unchanged=snap,controllerRecovered=digest(audit.encode()),aliases=hits)
def add_project(root):
    p=root/PROJECT/'project.pbxproj';s=p.read_text()
    assert TARGET not in s and NAME not in s
    def key(i):return 'FFFA'+('%020X'%i)
    body=[]
    def record(i,data):
        body.append('  '+key(i)+' = { '+data+' };')
    def item(name,i,filetype):
        record(i,'isa = PBXFileReference; lastKnownFileType = '+filetype+'; path = "'+name+'"; sourceTree = "<group>";')
        record(i+10,'isa = PBXBuildFile; fileRef = '+key(i)+';')
    for i,name in enumerate(['QAEnvironment.swift','QAReceiver.swift','QAPlayerUITests.swift','qa-h264.mkv','qa-hevc.mkv','qa-ab.mp4'],1):
        item(name,i,'sourcecode.swift' if i<=3 else 'file')
    def prepend(id,attr,items):
        nonlocal s
        line=next(l for l in s.splitlines() if l.lstrip().startswith(id+' = {'))
        assert attr+' = (' in line
        s=swap(s,line,line.replace(attr+' = (',attr+' = ('+','.join(items)+',',1))
    prepend('C10000000000000000000001','children',[key(i) for i in range(1,7)])
    prepend('C10000000000000000000004','children',[key(21)])
    prepend('D10000000000000000000001','files',[key(11),key(12)])
    prepend('D10000000000000000000003','files',[key(14),key(15),key(16)])
    record(21,'isa = PBXFileReference; explicitFileType = "wrapper.cfbundle"; includeInIndex = 0; path = "'+NAME+'.xctest"; sourceTree = BUILT_PRODUCTS_DIR;')
    for n,phase in enumerate(['Sources','Resources','Frameworks'],22):
        record(n,'isa = PBX'+phase+'BuildPhase; buildActionMask = 2147483647; files = ('+(key(13)+',' if n==22 else '')+'); runOnlyForDeploymentPostprocessing = 0;')
    record(25,'isa = PBXContainerItemProxy; containerPortal = E10000000000000000000002; proxyType = 1; remoteGlobalIDString = '+APP+'; remoteInfo = CastRemote;')
    record(26,'isa = PBXTargetDependency; target = '+APP+'; targetProxy = '+key(25)+';')
    for i,config in [(27,'Debug'),(28,'Release')]:
        record(i,'isa = XCBuildConfiguration; name = '+config+'; buildSettings = { SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "1,2"; IPHONEOS_DEPLOYMENT_TARGET = 16.4; PRODUCT_NAME = "$(TARGET_NAME)"; TEST_TARGET_NAME = CastRemote; PRODUCT_BUNDLE_IDENTIFIER = app.example.castbridge.qaui; SUPPORTED_PLATFORMS = iphonesimulator; GENERATE_INFOPLIST_FILE = YES; SKIP_INSTALL = YES; };')
    record(29,'isa = XCConfigurationList; buildConfigurations = ('+key(27)+','+key(28)+',); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;')
    assert key(153)==TARGET
    record(153,'isa = PBXNativeTarget; buildConfigurationList = '+key(29)+'; buildPhases = ('+key(22)+','+key(24)+','+key(23)+',); buildRules = (); dependencies = ('+key(26)+',); name = '+NAME+'; productName = '+NAME+'; productReference = '+key(21)+'; productType = "com.apple.product-type.bundle.ui-testing";')
    prepend('E10000000000000000000002','targets',[TARGET])
    s=swap(s,'TargetAttributes = {','TargetAttributes = {'+TARGET+' = {CreatedOnToolsVersion = 16.3; TestTargetID = '+APP+'; }; ')
    s=swap(s,' objects = {',' objects = {\n'+'\n'.join(body))
    p.write_text(s)
    # A test-only scheme. No archive/profile target or user data.
    scheme=ET.Element('Scheme',LastUpgradeVersion='1630',version='1.7')
    def ref(node,isUI):
        ET.SubElement(node,'BuildableReference',BuildableIdentifier='primary',BlueprintIdentifier=TARGET if isUI else APP,BuildableName=NAME+'.xctest' if isUI else 'CastRemote.app',BlueprintName=NAME if isUI else 'CastRemote',ReferencedContainer='container:'+PROJECT)
    entries=ET.SubElement(ET.SubElement(scheme,'BuildAction',parallelizeBuildables='NO',buildImplicitDependencies='YES'),'BuildActionEntries')
    for ui in (False,True):
        ref(ET.SubElement(entries,'BuildActionEntry',buildForTesting='YES',buildForRunning='NO',buildForProfiling='NO',buildForArchiving='NO',buildForAnalyzing='NO'),ui)
    action=ET.SubElement(scheme,'TestAction',buildConfiguration='Debug',selectedDebuggerIdentifier='Xcode.DebuggerFoundation.Debugger.LLDB',selectedLauncherIdentifier='Xcode.DebuggerFoundation.Launcher.LLDB',shouldUseLaunchSchemeArgsEnv='NO')
    ref(ET.SubElement(ET.SubElement(action,'Testables'),'TestableReference',skipped='NO',parallelizable='NO'),True)
    ref(ET.SubElement(action,'MacroExpansion'),False)
    package=root/PROJECT/'xcshareddata/xcschemes';package.mkdir(parents=True,exist_ok=True)
    file=package/(SCRIPT+'.xcscheme')
    ET.ElementTree(scheme).write(file,encoding='UTF-8',xml_declaration=True)
    assert ET.parse(file).find('.//TestableReference/BuildableReference').attrib['BlueprintIdentifier']==TARGET
def preflight(root):
    path=os.environ.get('SWIFTC') or shutil.which('swiftc')
    if not path:raise RuntimeError('swiftc not on PATH')
    util=shutil.which('plutil') or str(Path(path).with_name('plutil'))
    call([util,'-lint','--',root/PROJECT/'project.pbxproj',root/'CastRemote/Info.plist'])
    info=plistlib.loads((root/'CastRemote/Info.plist').read_bytes())
    assert any('stremiocast' in s['CFBundleURLSchemes'] for s in info['CFBundleURLTypes'])
    project=(root/PROJECT/'project.pbxproj').read_text()
    ids=re.findall('^  ([A-F0-9]{24}) .*?= \\{',project,re.M)
    assert len(set(ids))==len(ids)
    assert set(re.findall(r'\b(?:FFFA)[A-F0-9]{20}\b',project))<=set(ids)
    files=[*root.glob('CastRemote/*.swift'),*root.glob('Sources/*.swift'),*root.glob('Shared/*.swift'),*root.glob('QA*.swift')]
    call([path,'-frontend','-parse','-swift-version','5','-target','arm64-apple-ios17.0-simulator','-DCAST_RUNTIME_TESTING',*files],timeout=80)
    return len(files)

def validateFixtures(folder):
    expected=json.loads((folder/'sources.json').read_text())
    for name in ('h264','hevc'):
        source=folder/('qa-'+name+'.mkv')
        assert source.is_file() and not source.is_symlink() and digest(source.read_bytes())==expected[name]['sha256']
        assert expected[name]['italianTextStream']==(5 if name=='hevc' else 12)
        assert expected[name]['height']==(2160 if name=='hevc' else 720)
    for lang in ('ita','eng'):
        segments=sorted((folder/'video').glob(lang+'-*.ts'))
        assert all(not x.is_symlink() and x.is_file() for x in segments)
        value=digest(''.join(digest(x.read_bytes()) for x in segments).encode())
        assert value==expected['server-'+lang]['digest']
        source=folder/'video'/(lang+'.m3u8')
        assert source.is_file() and not source.is_symlink()
        lines=source.read_text().splitlines()
        assert [x for x in lines if x and not x.startswith('#')]==[x.name for x in segments]
        assert all('URI=' not in x and '/' not in x for x in lines)
    return expected
def xcrun(*args):
    return call(['xcrun','simctl',*args],timeout=140,opaque=True).decode().strip()
def ios(root,host,report,diagnose):
    if platform.system()!="Darwin":
        report["phase"]="host_requires_macos"
        raise RuntimeError('No iOS runtime on this host')
    for exe in ('pod','xcrun','xcodebuild','swiftc','plutil'):
        if not shutil.which(exe):raise RuntimeError('Missing Mac prerequisite: '+exe)
    version=call(['xcodebuild','-version']).decode().splitlines()[0]
    parsed=re.search(r'(\d+)\.(\d+)',version)
    if not parsed or tuple(map(int,parsed.groups()))<(16,3):raise RuntimeError('Requires Xcode >=16.3')
    # Only use a fresh simulator from a locally installed runtime. Never select an existing device or sign in.
    inv=json.loads(xcrun('list','-j'))
    available=[r for r in inv['runtimes'] if r.get('isAvailable') and r.get('identifier','').startswith('com.apple.CoreSimulator.SimRuntime.iOS-') and int(r['version'].split('.')[0])>=17]
    if not available:raise RuntimeError('No installed iOS >=17 simulator')
    runtime=max(available,key=lambda r:tuple(map(int,r['version'].split('.'))))
    models=runtime.get('supportedDeviceTypes') or inv['devicetypes']
    phone=next((x for x in models if re.fullmatch(r'iPhone (?:14|15|16|17)(?: Pro)?',x.get('name',''))),None)
    if phone is None:raise RuntimeError('No supported iPhone simulator device type')
    # Standard build-time dependencies only; isolated job, no personal accounts or secrets supplied.
    report['phase']='dependencies'
    call(['pod','install','--repo-update'],root,timeout=780,opaque=True)
    udid=xcrun('create','Cast Bridge synthetic QA',phone['identifier'],runtime['identifier'])
    if not re.fullmatch('[0-9A-Fa-f-]{36}',udid):raise RuntimeError('Did not create dedicated simulator')
    try:
        report.update(phase='simulator',xcode=version,iOS=runtime['version'],deviceType=phone['name'])
        xcrun('boot',udid)
        xcrun('bootstatus',udid,'-b')
        target='platform=iOS Simulator,id='+udid
        common=['xcodebuild','-workspace','CastRemote.xcworkspace','-scheme',SCRIPT,'-configuration','Debug',
             '-derivedDataPath',str(root.parent/'Derived'),'-destination',target,'-sdk','iphonesimulator',
             '-parallel-testing-enabled','NO','-maximum-concurrent-test-simulator-destinations','1',
             '-jobs','2','ONLY_ACTIVE_ARCH=YES','SWIFT_ENABLE_EXPLICIT_MODULES=NO','CAST_ENGINE_VALIDATION=CAST_RUNTIME_TESTING',
             'CODE_SIGN_IDENTITY=-','DEVELOPMENT_TEAM=','COMPILER_INDEX_STORE_ENABLE=NO']
        print('QA: building for isolated iPhone simulator',flush=True)
        report['phase']='build-for-testing'
        call(common+['build-for-testing'],root,timeout=1100,opaque=True)
        report['compiled']=True
        only=[]
        selection=modes
        print('QA: simulator iOS '+runtime['version']+'; original app target linked',flush=True)
        if diagnose:
            print('QA: receiver probes and two targeted app scenarios only; NOT a release gate',flush=True)
            selection=('metered','frozen')
            only=['-only-testing:'+NAME+'/QAPlayerUITests/'+fn for fn in ('testReceiverTransport','testMetered','testHLSFreeze')]
        else:
            print('QA: receiver probes and six app scenarios',flush=True)
        report['phase']='test-without-building'
        report['attemptedNative']=True
        result=sp.run(common+only+['-resultBundlePath',str(root.parent/'Session.xcresult'),'test-without-building'],cwd=root,
                      stdout=sp.PIPE,stderr=sp.STDOUT,timeout=800)
        if result.returncode:compiler_locations(result.stdout)
        time.sleep(0.7)
        report['nativeExit']=result.returncode
        report['cases']=host.collect(selection)
        report['transport']=probe_summary(host)
        report['targetedPass']=result.returncode==0 and report['transport']['valid'] and all(d['passGate'] for d in report['cases'].values())
        report['passSimulator']=not diagnose and report['targetedPass']
        report['phase']='complete'
    finally:
        try:xcrun('shutdown',udid)
        except Exception:pass
        xcrun('delete',udid)
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('repository',type=Path)
    parser.add_argument('sha')
    parser.add_argument('--fixtures',type=Path,default=HERE/'indexed')
    parser.add_argument('--report',type=Path,required=True)
    parser.add_argument('--meter-mbps',type=float,default=2.0)
    parser.add_argument('--diagnose',action='store_true',help='Only run receiver controls, metered and frozen; never approve the whole app.')
    parser.add_argument('--ios',action='store_true',help='Opt in to pod install, compilation and execution on a dedicated, disposable macOS host.')
    args=parser.parse_args()
    if args.report.exists():parser.error('Use a new report path')
    if not __debug__:parser.error('Assertions must not be disabled')
    media=args.fixtures.absolute();repo=args.repository.resolve()
    if not args.report.parent.is_dir() or repo in args.report.resolve().parents:parser.error('Reports belong outside the checkout')
    if not re.fullmatch('[a-f0-9]{40}',args.sha):parser.error('Pin a full 40-character commit')
    if call(['git','-C',repo,'rev-parse',args.sha+'^{tree}']).decode().strip()!='5cb0bd566cc9657b3efb2f1e08dfc43f70b7778b':
        parser.error('This lab only accepts the reviewed application tree')
    record=dict(phase='checking',diagnosticOnly=args.diagnose,attemptedNative=False,compiled=False,passSimulator=False,physical=False,stremioProfile=False,hardwareCast=False)
    try:
        record['fixture']=validateFixtures(media)
        record['phase']='control-remux'
        generate_ab(media)
        record['phase']='patch'
        with tempfile.TemporaryDirectory(prefix='Cast-Simulator-Lab-') as tmp,serve(media,args.meter_mbps) as server:
            out=Path(tmp)/'App'
            record.update(export(repo,args.sha,out))
            record.update(patch(out,server.server_port,media))
            record['parsedSwiftFiles']=preflight(out)
            record['phase']='preflight'
            if args.ios:ios(out,server,record,args.diagnose)
    except Exception as exc:
        record.update(result='blocked',failure=type(exc).__name__)
        # Deliberately omit the raw exception text from public CI.
    finally:
        with args.report.open('x') as out:json.dump(record,out,sort_keys=True,indent=2)
    for name,row in record.get('cases',{}).items():
        print(json.dumps({name:row},separators=(',',':')),flush=True)
    if 'transport' in record:
        ab=record['transport']
        print(json.dumps({'probeSummary':dict(valid=ab['valid'],reason=ab['reason'],source=ab['source'])},separators=(',',':')),flush=True)
        for k,r in ab['probes'].items():
            if 'events' in r:
                r['events']=[[e.get(x,0) for x in ('tMs','method','from','to','status','sent','outcome')] for e in r['events'][:8]]
            print(json.dumps({'probe_'+k:r},separators=(',',':')),flush=True)
    if record.get('result')=='blocked':
        print('Blocked in '+record['phase']+'; no simulator approval.');return 2
    if not args.ios:
        print('Offline staging parsed; no native execution.');return 0
    if args.diagnose:
        print('Targeted native diagnostics only; no release or hardware approval.')
        return 0 if record['targetedPass'] else 1
    print('Simulator checks passed; hardware and account not verified.' if record['passSimulator'] else 'Simulator gate failed; do not promote.')
    return 0 if record['passSimulator'] else 1
if __name__=='__main__':sys.exit(main())
