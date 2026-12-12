"""Loopback-only, strictly allowlisted synthetic media and redacted events.
The shared per-scenario bucket applies to all receiver HLS requests, never to LAN or logs."""
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import contextlib, json, math, re, threading, time
from pathlib import Path
from urllib.parse import urlsplit
from collections import Counter
from range89 import serve_ab,ab_summary
modes=('classic','metered','controls','stalled','frozen','exhausted')
events=set('full_caption_request caption_index_fallback remote_text_start remote_text_deferred remote_text_wait_user remote_text_at_load remote_text_no_reload remote_text_cache clock_stalled restart copy_seek_anchor attempt route_plan handoff sourceList source manifestRequest manifest denied offline faultError unsupportedDirect receiverError decodeFailure remoteLoad localHLS localCopy frame frozen pause play seek seekError edit stop badText vtt background foreground tapped consent issue wait finished'.split())
probes=('full','reopen','ranges','file','meterAuto','meterQuick')
routes=modes+('probes','meterAuto','meterQuick')
errors={'avFoundation','avOSStatus','avCoreMedia','avNetwork','avOther','avLastError'}
events.update(errors)
events.update('probeBegin probeFrame probeEnd probeComplete avWait userCommand proxyPlain proxyProbe proxyOpen proxyOther proxyHead copyAnchor copyTarget engineCopy senderClock remote_return remote_alive exhausted'.split())

def avtrace(items,seq,when):
    # AV code is 100*itemState + 10*controlState + waitingReason.
    # States: 0 initial/paused, 1 ready/waiting, 2 failed/playing.
    # Reasons: 0 absent, 1 minimise stalls, 2 evaluate rate, 3 no item, 9 other.
    # Retain only transitions and extrema of loaded buffer, nothing from request bodies.
    ss=[r for r in items if r['load']==seq]
    waits=[x for x in ss if x['kind']=='avWait']
    changes=[]
    for x in waits:
        elapsed=round(x['at']-when,3);value=round(x['p'],3)
        if changes and changes[-1][1]==x['v']:
            changes[-1][3]=max(changes[-1][3],value)
            changes[-1][4]=value
        elif len(changes)<16:changes.append([elapsed,x['v'],value,value,value])
    return dict(wait=changes,errors=[[x['kind'],int(x['p']),int(x['v'])] for x in ss if x['kind'] in errors][:9])

def probe_summary(host):
    data=host.rows('probes'); names=Counter(r['kind'] for r in data)
    transport=ab_summary()
    result={};invalid=[]
    if names['probeComplete']!=1 or names['finished']!=1 or names['faultError'] or names['denied']:invalid.append('probe_lifecycle')
    for seq,name in enumerate(probes,1):
        ss=[r for r in data if r['load']==seq]
        begin=[r for r in ss if r['kind']=='probeBegin']
        end=[r for r in ss if r['kind']=='probeEnd']
        frames=[r for r in ss if r['kind']=='probeFrame']
        start=begin[0]['at'] if begin else 0
        if len(begin)!=1 or len(end)!=1 or not start or start>end[0]['at']:
            invalid.append(name+'_not_complete')
        movement=bool(frames and len(frames)>=3 and frames[-1]['p']-frames[0]['p']>=1.5)
        code=end[0]['v'] if end else -1
        if code==1 and not movement:invalid.append(name+'_false_motion')
        if name in ('file','ranges') and (code!=1 or not movement):invalid.append(name+'_positive_control')
        row=avtrace(ss,seq,start)
        row.update(end=code,progress=movement,firstSec=round(frames[0]['at']-start,3) if frames and start else None,
                   position=[round(x['p'],3) for x in ([frames[0],frames[-1]] if frames else [])],
                   elapsed=round(end[0]['at']-start,3) if start and end else None,
                   enabledAudio=any(x['v']==1 for x in frames))
        if name in ('full','reopen','ranges'):
            details=transport[name]
            row.update(details)
            if not details['count200']+details['count206']:invalid.append(name+'_no_request')
        if name in ('meterAuto','meterQuick'):
            with host.lock:traffic=host.media[name].copy()
            row.update(received=traffic['bytes'],requests=traffic['requests'],limit=host.rate)
            if not traffic['bytes']:invalid.append(name+'_no_traffic')
        result[name]=row
    return dict(valid=not invalid,reason=invalid,source=transport['source'],probes=result)

class Bucket:
    def __init__(self,mbps):
        self.rate=mbps*1_000_000/8
        self.lock=threading.Lock(); self.at=0
    def take(self,n):
        if not self.rate:return
        with self.lock:
            self.at=max(self.at,time.monotonic())+n/self.rate
            delay=self.at-time.monotonic()
        if delay>0:time.sleep(delay)
class Host(ThreadingHTTPServer):
    daemon_threads=True
    allow_reuse_address=False
    def __init__(self,folder,rate):
        assert math.isfinite(rate) and 0.1<=rate<=100
        super().__init__(('127.0.0.1',0),Handler)
        self.files={p.name:p for p in (Path(folder)/'video').iterdir() if p.is_file() and not p.is_symlink() and re.fullmatch(r'(?:ita|eng)(?:\.m3u8|-[0-9]{3}\.ts)',p.name)}
        assert 'ita.m3u8' in self.files and 'eng.m3u8' in self.files
        self.lock=threading.Lock();self.received={m:[] for m in modes+('probes',)}
        self.buckets={m:Bucket(rate if m in ('metered','meterAuto','meterQuick') else 0) for m in routes}
        self.media={m:Counter() for m in routes}
        self.rate=rate
    def accept_event(self,mode,row):
        if mode not in self.received or not isinstance(row,dict) or set(row)!={'kind','at','p','load','v'}:return False
        if not isinstance(row['kind'],str) or row['kind'] not in events:return False
        for key in ('at','p','load','v'):
            val=row[key]
            if type(val) not in (int,float) or not -2147483648<=val<=1e10 or not math.isfinite(val):return False
            if key=='v' and row['kind'] in errors:
                if type(val)!=int or val>=2147483648:return False
            elif val < -1:return False
        if not (0<=row['load']<=50 and -1<=row['p']<=1000):return False
        with self.lock:
            if len(self.received[mode])>=2000:return False
            self.received[mode].append(row)
        return True
    def rows(self,m):
        with self.lock:return sorted(self.received[m],key=lambda r:r['at'])
    def collect(self,selection=modes):
        result={}
        for m in selection:
            assert m in modes
            rows=self.rows(m); names=Counter(t['kind'] for t in rows)
            loads=[x for x in rows if x['kind'] in {'remoteLoad','localHLS','localCopy'}]
            required=2 if m in ('frozen','stalled','exhausted') else 1
            issues=[]
            if not rows:issues.append('not_run')
            if names['source']!=1 or names['tapped']!=1:issues.append('source_tap')
            if len(loads)!=required:issues.append('video_load_count')
            for n in ('denied','faultError','decodeFailure','badText','seekError','unsupportedDirect','consent'):
                if names[n]:issues.append(n)
            frames=[x for x in rows if x['kind']=='frame' and x['load']==required]
            if m!='exhausted':
                if not frames or len(frames)<3 or max(r['p'] for r in frames)-frames[0]['p']<0.7:issues.append('no_decoded_progress')
                if names['issue']:issues.append('blocking_issue')
            elif not names['issue']:issues.append('silent_failure')
            if m=='frozen':
                if names['clock_stalled']<1:issues.append('no_confirmed_stall')
                if names['frozen']!=1 or not loads or loads[0]['kind']!='localHLS':issues.append('hls_not_reproduced')
                if len(loads)>=2 and loads[1]['kind']!='localCopy':issues.append('hls_no_recovery')
                if names['userCommand']:issues.append('manual_rescue')
                if not any(r['kind']=='clock_stalled' and abs(r['p']-9.112)<=0.70 for r in rows):issues.append('wrong_stall_point')
                if not any(r['kind']=='copyTarget' and abs(r['p']-9.112)<=0.70 for r in rows):issues.append('wrong_resume_target')
                anchor=next((x['p'] for x in rows if x['kind']=='copyAnchor'),None)
                if anchor is None or not 6.612<=anchor<=9.112:issues.append('lost_keyframe')
                if not any(x['kind']=='vtt' and x['load']==2 for x in rows):issues.append('missing_rebased_text')
                clocks=[x for x in rows if x['kind']=='senderClock' and x['load']==2]
                if not clocks or clocks[0]['p']<6.612 or clocks[0]['p']>12.112:issues.append('lost_original_clock')
                if not any(x['p']>=16.351 and x['v']&3==3 for x in clocks):issues.append('no_autonomous_continuation')
                if not any(x['v']&4 for x in clocks):issues.append('audio_unverified')
                aligned=0
                for c in clocks:
                    near=[f for f in frames if 0<=c['at']-f['at']<0.20]
                    if near and anchor is not None and abs(near[-1]['p']+anchor-c['p'])<=0.75:aligned+=1
                if aligned<3:issues.append('timeline_mismatch')
            if m in ('stalled','exhausted'):
                if names['full_caption_request']:issues.append('linear_caption_scan')
                if not any(r['kind']=='remote_text_start' and r['v']==5 for r in rows):issues.append('unverified_text_choice')
                if not names['remote_text_wait_user'] or names['remote_text_at_load'] or names['vtt']:issues.append('pending_text_not_reproduced')
                if names['offline']!=1 or names['remoteLoad']!=2:issues.append('rd_not_recovered')
                if len(loads)>=2 and abs(loads[1]['p']-80.981)>0.1:issues.append('lost_resume')
                if len(loads)>=2:
                    manifests=[x['at'] for x in rows if x['kind']=='manifest' and x['at']<=loads[1]['at']]
                    if not manifests or loads[1]['at']-manifests[-1]>1.5:issues.append('text_delayed_reload')
            if m in ('controls','classic','metered'):
                if names['vtt']<1 or names['remoteLoad']!=1:issues.append('missing_italian_resume_vtt')
                if frames and abs(frames[0]['p']-80.981)>1.5:issues.append('wrong_first_frame')
                if not any(r['kind']=='manifest' and r['v']==int(m!='controls') for r in rows):issues.append('receiver_routing')
            if m=='controls':
                if names['userCommand']!=3:issues.append('wrong_control_count')
                for action in ('pause','play','seek','background','foreground'):
                    if names[action]==0:issues.append('missing_'+action)
                for name in ('pause','play','seek','background'):
                    if name=='pause' or not names[name]:continue
                    a=[x for x in rows if x['kind']==name][-1]
                    if not any(x['at']>a['at'] and (name!='seek' or abs(x['p']-a['p'])<3) for x in frames):
                        issues.append('no_frame_after_'+name)
                if names['background'] and not any(x['kind']=='foreground' and x['at']>max(y['at'] for y in rows if y['kind']=='background') for x in rows):issues.append('no_return')
            if names['finished']!=1:issues.append('ui_not_finished')
            with self.lock:meter=self.media[m].copy()
            if m=='metered' and not meter:issues.append('meter_not_used')
            clocks=[r for r in rows if r['kind']=='senderClock' and r['load']==required]
            if m in ('metered','classic','controls') and (not clocks or max(c['p'] for c in clocks)<81.681):issues.append('sender_not_moving')
            start=next((r['at'] for r in rows if r['kind']=='tapped'),0)
            marks={'proxyPlain','proxyProbe','proxyOpen','proxyOther','proxyHead','copyAnchor','copyTarget','engineCopy','clock_stalled','restart','receiverError','decodeFailure','consent','issue'}
            timed=[[x['kind'],round(x['at']-start,3),round(x['p'],3),x['v']] for x in rows if x['kind'] in marks][:24]
            telemetry=[avtrace(rows,r['load'],r['at']) for r in loads[:4]]
            delta=lambda key:next((x['at'] for x in rows if x['kind']==key),None)
            result[m]=dict(passGate=not issues,reason=issues,events=dict(names),loaded=[dict(kind=x['kind'],offset=round(x['p'],3)) for x in loads],
                       receiverVideoBytes=meter['bytes'],receiverHTTPRequests=meter['requests'],bitrateLimitMbps=self.rate if m=='metered' else None,
                       secondsToFirstFrame=round(delta('frame')-delta('tapped'),3) if names['frame'] and names['tapped'] else None,
                       decodedFramesSampled=len(frames),timed=timed,telemetry=telemetry,
                       originalClock=[[round(x['p'],3),x['v']] for x in ([clocks[0],clocks[-1]] if clocks else [])])
        return result
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*a):pass
    def fail(self,n):
        self.send_response(n);self.send_header('Content-Length','0');self.end_headers()
    def do_POST(self):
        parts=self.path.strip('/').split('/')
        if len(parts)!=2 or parts[0]!='event' or parts[1] not in self.server.received:return self.fail(404)
        try:
            n=int(self.headers.get('Content-Length','0'))
            if not 0<n<=360:return self.fail(413)
            d=json.loads(self.rfile.read(n))
            if not self.server.accept_event(parts[1],d):return self.fail(422)
        except (ValueError,TypeError,OverflowError,UnicodeDecodeError):return self.fail(400)
        self.fail(204)
    def do_HEAD(self):self.video(True)
    def do_GET(self):
        path=urlsplit(self.path).path.strip('/').split('/')
        if len(path)==2 and path[0]=='events' and path[1] in self.server.received:
            body=json.dumps(self.server.rows(path[1]),separators=(',',':')).encode('ascii')
            self.send_response(200);self.send_header('Content-Type','application/json')
            self.send_header('Cache-Control','no-store');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
            return
        self.video(False)
    def video(self,head):
        path=urlsplit(self.path).path.strip('/').split('/')
        if serve_ab(self):return
        if len(path)!=3 or path[0]!='video' or path[1] not in routes or path[2] not in self.server.files:return self.fail(404)
        mode=path[1];item=self.server.files[path[2]]
        size=item.stat().st_size;start=0;end=size-1
        byteRange=self.headers.get('Range','')
        if byteRange:
            m=re.fullmatch(r'bytes=(\d*)-(\d*)',byteRange)
            if not m or not m[1]+m[2]:return self.fail(416)
            if m[1]:start=int(m[1]);end=min(int(m[2]),end) if m[2] else end
            else:start=max(0,size-int(m[2]))
            if start>end:return self.fail(416)
        self.send_response(206 if byteRange else 200)
        if byteRange:self.send_header('Content-Range','bytes %d-%d/%d'%(start,end,size))
        self.send_header('Accept-Ranges','bytes');self.send_header('Content-Length',str(end-start+1))
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Type','application/vnd.apple.mpegurl' if item.suffix=='.m3u8' else 'video/mp2t')
        self.end_headers()
        if head:return
        with self.server.lock:self.server.media[mode]['requests']+=1
        try:
            with item.open('rb') as f:
                f.seek(start)
                while start<=end:
                    chunk=f.read(min(8192,end-start+1))
                    if not chunk:break
                    self.server.buckets[mode].take(len(chunk));self.wfile.write(chunk);start+=len(chunk)
                    with self.server.lock:self.server.media[mode]['bytes']+=len(chunk)
        except (ConnectionResetError,BrokenPipeError):pass

@contextlib.contextmanager
def serve(folder,rate=2.0):
    host=Host(folder,rate)
    t=threading.Thread(target=host.serve_forever,daemon=True);t.start()
    try:yield host
    finally:host.shutdown();host.server_close();t.join(3)
