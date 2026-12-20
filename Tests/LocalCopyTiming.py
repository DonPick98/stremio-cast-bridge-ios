"""Local decoder timing only. Run from repository root with FFmpeg and ffprobe."""
import time,subprocess as sp,statistics,json,tempfile
from pathlib import Path
tmp=tempfile.TemporaryDirectory()
src=tmp.name+'/sample.mkv'
sp.run(['ffmpeg','-loglevel','error','-y','-stream_loop','59','-i','Resources/CastBridgeOfflineLab.mp4','-map','0:v:0','-map','0:a:1','-c:v','copy','-c:a','ac3','-ac','6',src],check=True)
def trial(pos):
    t=time.perf_counter()
    if pos:
        meta=json.loads(sp.check_output(['ffprobe','-v','error','-probesize','786432','-analyzeduration','800000','-read_intervals',str(pos)+'%+#48','-show_packets','-show_format','-show_streams','-show_entries','packet=stream_index,pts_time,flags:format=start_time,format_name:stream=index,codec_type,has_b_frames:stream_tags=:format_tags=:stream_disposition=','-of','json',src]))
        packet=next(x for x in meta['packets'] if x['stream_index']==0)
        assert 'K' in packet['flags']
        pos=float(packet['pts_time'])+0.002+(0.130434 if meta['streams'][0]['has_b_frames'] else 0)
    a=sp.Popen(['ffmpeg','-loglevel','error','-seek_timestamp','1','-ss',str(pos),'-i',src,'-map','0:v','-map','0:a','-c:v','copy','-tag:v','hvc1','-c:a','aac','-ac','2','-b:a','192k','-f','mp4','-movflags','frag_keyframe+delay_moov+default_base_moof','-frag_duration','1000000','-flush_packets','1','pipe:1'],stdout=sp.PIPE,stderr=sp.DEVNULL)
    b=sp.Popen(['ffmpeg','-loglevel','error','-probesize','32768','-analyzeduration','0','-i','pipe:0','-map','0:v','-frames:v','1','-f','rawvideo','-pix_fmt','gray','pipe:1'],stdin=a.stdout,stdout=sp.PIPE,stderr=sp.DEVNULL)
    a.stdout.close()
    try:
        assert len(b.stdout.read(1920*1080))==1920*1080
        return round((time.perf_counter()-t)*1000)
    finally:
        for p in (a,b):
            p.kill()
            p.wait()
        b.stdout.close()

for kind,pos in [('avvio',0),('+30',30),('barra',91.3),('indietro',11.7)]:
    times=[trial(pos) for i in range(5)]
    print(kind,times,statistics.median(times),flush=True)
