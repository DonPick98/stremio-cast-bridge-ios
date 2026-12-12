"""Loopback-only, strictly allowlisted synthetic media and redacted events.
The shared per-scenario bucket applies to all receiver HLS requests, never to LAN or logs."""
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import contextlib, json, math, re, threading, time
from pathlib import Path
from urllib.parse import urlsplit
from collections import Counter
modes=('classic','classicOff','metered','meteredOff','controls','stalled','stalledOff','exhausted','exhaustedOff')
events=set('full_caption_request caption_index_fallback remote_text_start remote_text_deferred remote_text_wait_user remote_text_at_load remote_text_no_reload remote_text_cache clock_stalled restart copy_seek_anchor attempt route_plan handoff sourceList source manifestRequest manifest denied offline faultError unsupportedDirect receiverError decodeFailure remoteLoad localHLS localCopy frame frozen pause play seek seekError edit stop badText vtt background foreground tapped consent issue wait finished'.split())
routes=modes
errors={'avFoundation','avOSStatus','avCoreMedia','avNetwork','avOther','avLastError'}
events.update(errors)
events.update('offViolation loadChoice checkedProfile itemReady avSeek avSeekOK avPlayIssued pixel clearIssue'.split())
events.update('avWait userCommand proxyPlain proxyProbe proxyOpen proxyOther proxyHead copyAnchor copyTarget engineCopy senderClock remote_return remote_alive exhausted'.split())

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
        self.lock=threading.Lock();self.received={m:[] for m in modes};self.network={m:[] for m in modes}
        self.buckets={m:Bucket(rate if m in ('metered','meteredOff') else 0) for m in routes}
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
        with self.server.lock:
            self.server.media[mode]['requests']+=1
            if not item.name.startswith('ita'):self.server.media[mode]['otherLanguage']+=1
        t0=time.monotonic();sent=0;first=-1
        try:
            with item.open('rb') as f:
                f.seek(start)
                while start<=end:
                    chunk=f.read(min(8192,end-start+1))
                    if not chunk:break
                    self.server.buckets[mode].take(len(chunk));self.wfile.write(chunk);start+=len(chunk)
                    sent+=len(chunk)
                    if first<0:first=round((time.monotonic()-t0)*1000)
                    with self.server.lock:self.server.media[mode]['bytes']+=len(chunk)
        except (ConnectionResetError,BrokenPipeError):pass
        finally:
            # Numeric only: relative host time, playlist (-1) or TS ordinal, HTTP status, transmitted bytes,
            # time to first block and total time. Never log URLs, raw Range or body.
            ordinal=-1 if item.suffix=='.m3u8' else int(item.stem[-3:])
            with self.server.lock:
                target=self.server.network[mode]
                if len(target)<120:target.append([round(t0*1000),ordinal,206 if byteRange else 200,sent,first,round((time.monotonic()-t0)*1000)])
                else:self.server.media[mode]['over']+=1

@contextlib.contextmanager
def serve(folder,rate=2.0):
    host=Host(folder,rate)
    t=threading.Thread(target=host.serve_forever,daemon=True);t.start()
    try:yield host
    finally:host.shutdown();host.server_close();t.join(3)
