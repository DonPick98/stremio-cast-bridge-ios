"""Loopback-only, strictly allowlisted synthetic media and redacted events.
The shared per-scenario bucket applies to all receiver HLS requests, never to LAN or logs."""
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import contextlib, json, math, re, threading, time
from pathlib import Path
from urllib.parse import urlsplit
from collections import Counter
modes=('classic','metered','controls','stalled','frozen','exhausted')
events=set('full_caption_request caption_index_fallback remote_text_start remote_text_deferred remote_text_wait_user remote_text_at_load remote_text_no_reload remote_text_cache clock_stalled restart copy_seek_anchor attempt route_plan handoff sourceList source manifestRequest manifest denied offline faultError unsupportedDirect receiverError decodeFailure remoteLoad localHLS localCopy frame frozen pause play seek seekError edit stop badText vtt background foreground tapped consent issue wait finished'.split())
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
        self.lock=threading.Lock();self.received={m:[] for m in modes}
        self.buckets={m:Bucket(rate if m=='metered' else 0) for m in modes}
        self.media={m:Counter() for m in modes}
        self.rate=rate
    def accept_event(self,mode,row):
        if mode not in modes or not isinstance(row,dict) or set(row)!={'kind','at','p','load','v'}:return False
        if not isinstance(row['kind'],str) or row['kind'] not in events:return False
        for key in ('at','p','load','v'):
            val=row[key]
            if type(val) not in (int,float) or not math.isfinite(val) or not -1<=val<=1e10:return False
        if not (0<=row['load']<=50 and -1<=row['p']<=1000):return False
        with self.lock:
            if len(self.received[mode])>=2000:return False
            self.received[mode].append(row)
        return True
    def rows(self,m):
        with self.lock:return sorted(self.received[m],key=lambda r:r['at'])
    def collect(self):
        result={}
        for m in modes:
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
                if len(frames)>=2 and not any(x['p']>=1.2 for x in frames):issues.append('no_progress_after_gop')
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
            delta=lambda key:next((x['at'] for x in rows if x['kind']==key),None)
            result[m]=dict(passGate=not issues,reason=issues,events=dict(names),loaded=[dict(kind=x['kind'],offset=round(x['p'],3)) for x in loads],
                       receiverVideoBytes=meter['bytes'],receiverHTTPRequests=meter['requests'],bitrateLimitMbps=self.rate if m=='metered' else None,
                       secondsToFirstFrame=round(delta('frame')-delta('tapped'),3) if names['frame'] and names['tapped'] else None,
                       decodedFramesSampled=len(frames))
        return result
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*a):pass
    def fail(self,n):
        self.send_response(n);self.send_header('Content-Length','0');self.end_headers()
    def do_POST(self):
        parts=self.path.strip('/').split('/')
        if len(parts)!=2 or parts[0]!='event' or parts[1] not in modes:return self.fail(404)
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
        if len(path)==2 and path[0]=='events' and path[1] in modes:
            body=json.dumps(self.server.rows(path[1]),separators=(',',':')).encode('ascii')
            self.send_response(200);self.send_header('Content-Type','application/json')
            self.send_header('Cache-Control','no-store');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
            return
        self.video(False)
    def video(self,head):
        path=urlsplit(self.path).path.strip('/').split('/')
        if len(path)!=3 or path[0]!='video' or path[1] not in modes or path[2] not in self.server.files:return self.fail(404)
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
