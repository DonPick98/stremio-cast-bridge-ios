"""Simulator diagnostics only. Single synthetic fMP4, three HTTP contracts.

Call generate_ab(fixture_folder) before starting the loopback server and bundle
the returned path in the simulator for its file: control. At the top of
do_GET/do_HEAD: if serve_ab(self): return. The summary contains no URL, path,
exception text, arbitrary header string, or media. Each route owns its budget.

full: 200, no size, no ranges, one consuming GET (as at the app's warm handoff).
reopen: same 200 response, repeatable; isolates the single-consumer effect.
ranges: known length with repeatable 200 / single-range 206. Same payload.
"""
from pathlib import Path
import copy
import hashlib
import json
import math
import re
import subprocess
import threading
import time

_LOCK = threading.Lock()
_PAYLOAD = None
_SUMMARY = {}
_FIRST = None
_ROUTES = {"/qa-ab/"+k+".mp4":k for k in ("full","reopen","ranges")}
_CORS = (b"Access-Control-Allow-Origin: *\r\n"
         b"Access-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n"
         b"Access-Control-Allow-Headers: Range, Content-Type, Accept, Accept-Encoding\r\n"
         b"Access-Control-Expose-Headers: Content-Length, Content-Range, Accept-Ranges\r\n"
         b"Access-Control-Allow-Private-Network: true\r\n")


def _tool(args):
    p = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, timeout=90)
    if p.returncode:
        raise RuntimeError("Synthetic media probe or remux failed")
    return p.stdout


def _validate(payload):
    if not (1024 < len(payload) <= 64*1024*1024):
        raise ValueError("Unexpected synthetic remux size")
    # Inspect top-level atom sequence. A broken init must not be used as an
    # explanation for a transport issue. Only our own synthetic output enters.
    i,atoms = 0,[]
    while i < len(payload):
        n = int.from_bytes(payload[i:i+4],"big")
        if n<8 or i+n>len(payload):
            raise ValueError("Unexpected synthetic fragment")
        atoms.append(payload[i+4:i+8])
        i += n
    if (atoms[:2] != [b'ftyp',b'moov'] or atoms.count(b'moov') != 1
            or atoms.count(b'moof') < 10 or atoms.count(b'moof') != atoms.count(b'mdat')
            or any(t==b'moof' and atoms[i+1:i+2]!=[b'mdat'] for i,t in enumerate(atoms))):
        raise ValueError("Unexpected synthetic fMP4 framing")
    return atoms.count(b'moof')


def generate_ab(root):
    """Build the same no-encode video seek as a 9.112-second copy restart."""
    global _PAYLOAD,_SUMMARY,_FIRST
    root = Path(root)
    src,meta,target = root/'qa-h264.mkv',root/'sources.json',root/'qa-ab.mp4'
    if any(p.is_symlink() for p in (src,meta,target)) or meta.stat().st_size>65536:
        raise ValueError("Expected fixture files")
    h = json.loads(meta.read_bytes())['h264']
    if (not 0<src.stat().st_size<=64*1024*1024 or h['bytes']!=src.stat().st_size
            or h['codec']!='ac3' or h['italianTextStream']!=12 or h['cues']!=12
            or hashlib.sha256(src.read_bytes()).hexdigest()!=h['sha256']):
        raise ValueError("Mismatch in synthetic H.264 fixture")
    # Same bounded seek query and packet-copy flags as CaptionExtractor,
    # PacketCopyResume and AudioRepairPipe, not a pre-made Apple rendition.
    data = json.loads(_tool(['ffprobe','-v','error','-protocol_whitelist','file,pipe',
         '-probesize','786432','-analyzeduration','800000','-select_streams','v:0',
         '-read_intervals','9.112000%+#1','-show_packets','-show_format','-show_streams',
         '-show_entries','packet=pts_time,flags:format=start_time,format_name:stream=codec_type,has_b_frames',
         '-of','json',str(src)]))
    packet = data['packets'][0]
    stamp = float(packet['pts_time'])
    anchor = stamp - float(data['format']['start_time'])
    if (not packet['flags'].startswith('K') or not math.isfinite(anchor)
            or not 7.90<=anchor<=8.15 or 'matroska' not in data['format']['format_name']):
        raise ValueError("Unexpected synthetic keyframe")
    correction = 0.002 + (0.130434 if int(data['streams'][0]['has_b_frames'])>0 else 0)
    payload = _tool(['ffmpeg','-hide_banner','-nostdin','-v','error',
         '-protocol_whitelist','file,pipe','-seek_timestamp','1','-ss',f'{stamp+correction:.6f}',
         '-noaccurate_seek','-i',str(src),'-map','0:v:0','-map','0:a:0','-sn','-dn',
         '-c:v','copy','-c:a','aac','-b:a','192k','-ac','2','-max_muxing_queue_size','2048',
         '-avoid_negative_ts','make_zero','-f','mp4','-movflags','frag_keyframe+delay_moov+default_base_moof',
         '-frag_duration','1000000','-flush_packets','1','pipe:1'])
    fragments = _validate(payload)
    if target.exists():
        if target.stat().st_size!=len(payload) or target.read_bytes()!=payload:
            raise ValueError("Existing test file differs; use a clean fixture directory")
    else:
        with target.open('xb') as f:
            f.write(payload)
    with _LOCK:
        _PAYLOAD = payload
        _FIRST = None
        _SUMMARY = {mode:dict(count200=0,count206=0,probe01=0,probe0=0,aborted=0,
                              refused=0,head=0,bytes=0,get=0,events=[])
                    for mode in _ROUTES.values()}
        _SUMMARY['source'] = dict(bytes=len(payload),sha256=hashlib.sha256(payload).hexdigest(),
                                   anchorMillis=round(anchor*1000),fragments=fragments)
    return target


def _span(value,size):
    if not value:
        return -1,-1,0,size-1
    m = re.fullmatch(r'bytes=(\d{0,14})-(\d{0,14})',value.strip(),re.ASCII|re.IGNORECASE)
    if not m or not m[1]+m[2]:
        return -2,-2,-1,-1
    lower,upper = int(m[1] or '-1'),int(m[2] or '-1')
    start = lower if lower>=0 else max(0,size-upper)
    end = min(size-1,upper) if lower>=0 and upper>=0 else size-1
    if start>end:
        return lower,upper,-1,-1
    return lower,upper,start,end


def serve_ab(handler):
    """Only serve three exact names on IPv4 loopback; never forward a URL."""
    global _FIRST
    mode = _ROUTES.get(handler.path)
    if not mode:
        return False
    if (handler.command not in ('HEAD','GET') or handler.client_address[0]!='127.0.0.1'
            or handler.server.server_address[0]!='127.0.0.1' or _PAYLOAD is None):
        handler.close_connection = True
        return True
    payload,head = _PAYLOAD,handler.command=='HEAD'
    size = len(payload)
    lower,upper,start,end = _span(handler.headers.get('Range',''),size)
    with _LOCK:
        now = time.monotonic()
        if _FIRST is None:
            _FIRST = now
        stats = _SUMMARY[mode]
        refused = not head and mode=='full' and stats['get']>0
        stats['head' if head else 'get'] += 1
        stats['probe01'] += int(not head and (lower,upper)==(0,1))
        stats['probe0'] += int(not head and (lower,upper)==(0,-1))
        code = 200
        if refused:
            code = 0
            stats['refused'] += 1
        elif mode=='ranges' and not head:
            if start<0:
                code = 416
            elif (lower,upper)!=(-1,-1):
                code = 206
        if not head and code in (200,206):
            stats['count'+str(code)] += 1
        # Times relative to first A/B request. method: 1 GET, 2 HEAD;
        # -1 unspecified boundary, -2 malformed; status 0 means no response.
        event = dict(tMs=round((now-_FIRST)*1000),method=2 if head else 1,
                     status=code,sent=0,outcome=0,to=upper)
        event['from'] = lower
        if len(stats['events'])<64:
            stats['events'].append(event)
    handler.close_connection = True
    if refused:
        return True
    if code==416:
        header = (f'HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{size}\r\n'
                  'Content-Length: 0\r\nConnection: close\r\n\r\n').encode('ascii')
    else:
        if code==200:
            start,end = 0,size-1
        extra = b''
        if mode=='ranges':
            extra = (f'Content-Length: {end-start+1}\r\n').encode('ascii')
            if code==206:
                extra += (f'Content-Range: bytes {start}-{end}/{size}\r\n').encode('ascii')
        prefix = b'HTTP/1.1 206 Partial Content\r\n' if code==206 else b'HTTP/1.1 200 OK\r\n'
        header = (prefix+_CORS+b'Content-Type: video/mp4\r\n'+extra+
                  b'Cache-Control: no-store\r\nAccept-Ranges: '+
                  (b'bytes' if mode=='ranges' else b'none')+b'\r\nConnection: close\r\n\r\n')
    sent,aborted = 0,False
    try:
        handler.connection.settimeout(8)
        handler.wfile.write(header)
        if not head and code!=416:
            block = memoryview(payload)
            for i in range(start,end+1,16384):
                part = block[i:min(i+16384,end+1)]
                handler.wfile.write(part)
                sent += len(part)
    except OSError:
        aborted=True
    with _LOCK:
        stats['bytes'] += sent
        stats['aborted'] += int(aborted)
        # 0 refused/in-flight, 1 sent to socket, 2 interrupted. The byte count
        # is NOT evidence the receiver consumed all data.
        event.update(sent=sent,outcome=2 if aborted else 1,
                     elapsedMs=round((time.monotonic()-now)*1000))
    return True


def ab_summary():
    with _LOCK:
        return copy.deepcopy(_SUMMARY)
