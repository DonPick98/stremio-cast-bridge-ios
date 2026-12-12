#!/usr/bin/env python3
"""Synthesize local, timecoded fixtures with two track layouts observed in v89.
Nothing downloaded. No identification of content, users, installation or accounts."""
from pathlib import Path
import argparse,hashlib,json,math,shutil,subprocess as sp
T=132
def run(args):
    proc=sp.run(args,stdout=sp.PIPE,stderr=sp.PIPE,timeout=860)
    if proc.returncode:raise RuntimeError('Fixture command '+args[0]+' failed: '+proc.stderr.decode(errors='replace')[-470:])
    return proc.stdout
def ff(*args):return run(['ffmpeg','-hide_banner','-nostdin','-v','error','-y','-filter_threads','1',*map(str,args)])
def stamp(num):
    frac=round(num*1000)
    return '%02d:%02d:%02d,%03d'%(frac//3600000,frac//60000%60,frac//1000%60,frac%1000)
def inspect(path):
    return json.loads(run(['ffprobe','-v','error','-show_entries','stream=index,codec_type,codec_name,channels,avg_frame_rate,width,height:stream_tags=language:format=duration','-print_format','json',str(path)]))
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
def make(folder,full):
    root=Path(folder)
    root.mkdir(exist_ok=True,parents=True)
    records={}
    # Repeatable on-screen moving pattern includes running seconds and fractional digits.
    video='testsrc=size=320x180:rate=24000/1001:decimals=3:duration='+str(T)
    markers=[(.20,1.90),(2.1,4.7),(7.7,10.3),(13,14.4),(36.7,40.5),(48.1,50.9),(59.9,61),(78.6,83.8),(87.2,90.2),(108.7,114.3),(120.5,124.4),(128,131.1)]
    for i,lang in enumerate(['ita','eng','fra','spa','deu','por','jpn','pol']):
        srt=''.join('%d\n%s --> %s\nCBQA %s %02d\n\n'%(n,stamp(a),stamp(b),lang.upper(),n) for n,(a,b) in enumerate(markers,1))
        (root/(lang+'.srt')).write_text(srt)
    for name in ['h264','hevc']:
        hevc=name=='hevc'
        w,h=(3840,2160) if hevc and full else (1280,720)
        audios=['ita','eng'] if hevc else ['ita','eng','fra','spa','deu','por','jpn','pol']
        languages=['eng','fra','ita'] if hevc else ['eng','fra','spa','ita','deu']
        out=root/('qa-'+name+'.mkv')
        inputs=['-f','lavfi','-i',video]
        maps=['-map','0:v:0']
        for j,lang in enumerate(audios,1):
            inputs+=['-f','lavfi','-i','sine=frequency=%s:sample_rate=48000:duration=%s'%(255+47*j,T)]
            maps+=['-map',str(j)+':a:0']
        for j,lang in enumerate(languages,1):
            inputs+=['-i',str(root/(lang+'.srt'))]
            maps+=['-map',str(j+len(audios))+':s:0']
        tags=[]
        for kind,names in [('a',audios),('s',languages)]:
            for index,lang in enumerate(names):
                if kind=='s':tags+=['-metadata:s:s:'+str(index),'NUMBER_OF_FRAMES='+str(len(markers))]
                tags+=['-metadata:s:'+kind+':'+str(index),'language='+lang,'-metadata:s:'+kind+':'+str(index),'title='+lang.upper(),'-disposition:'+kind+':'+str(index),'default' if lang=='ita' else '0']
        videoopts=['-c:v','libx265','-x265-params','pools=2:frame-threads=2:log-level=error:keyint=48:min-keyint=48:scenecut=0:bframes=2:open-gop=0'] if hevc else ['-c:v','libx264','-g','48','-keyint_min','48','-sc_threshold','0','-bf','2']
        ff(*inputs,*maps,'-vf','format=yuv420p,pad=%s:%s:(ow-iw)/2:(oh-ih)/2:color=0x203650'%(w,h),*videoopts,'-threads:v','2','-crf','25','-preset','ultrafast','-c:a','eac3' if hevc else 'ac3','-threads:a','1','-ac','6' if hevc else '2','-b:a','192k' if hevc else '96k','-c:s','srt',*tags,'-cues_to_front','1',out)
        meta=inspect(out);ss=meta['streams']
        assert w==ss[0]['width'] and h==ss[0]['height'] and ss[0]['codec_name']==name and ss[0]['avg_frame_rate']=='24000/1001'
        assert (6 if hevc else 2)==ss[1]['channels'] and ss[1]['codec_name']==('eac3' if hevc else 'ac3')
        assert len(ss)==1+len(audios)+len(languages)
        index=5 if hevc else 12
        assert ss[index]['codec_name']=='subrip' and ss[index]['tags']['language']=='ita'
        assert abs(float(meta['format']['duration'])-T)<.25
        vtt=ff('-i',out,'-map','0:'+str(index),'-c:s','webvtt','-f','webvtt','-').decode()
        assert vtt.count('CBQA ITA')==len(markers)
        assert vtt.count('CBQA ')==len(markers)
        records[name]=dict(width=w,height=h,bytes=out.stat().st_size,sha256=digest(out),streams=len(ss),italianTextStream=index,cues=len(markers),codec=ss[1]['codec_name'],channels=ss[1]['channels'])
    server=root/'video'
    server.mkdir(exist_ok=True)
    for n,language in [(0,'ita'),(1,'eng')]:
        ff('-i',root/'qa-h264.mkv','-map','0:v:0','-map','0:a:'+str(n),'-vf','scale=640:360','-c:v','libx264','-preset','ultrafast','-threads:v','2','-b:v','380k','-maxrate','520k','-bufsize','540k','-g','48','-keyint_min','48','-sc_threshold','0','-c:a','aac','-b:a','96k','-f','hls','-hls_time','2','-hls_playlist_type','vod','-hls_flags','independent_segments','-hls_segment_filename',server/(language+'-%03d.ts'),server/(language+'.m3u8'))
        p=server/(language+'.m3u8')
        assert '#EXT-X-ENDLIST' in p.read_text() and '#EXT-X-INDEPENDENT-SEGMENTS' in p.read_text()
        segments=sorted(server.glob(language+'-*.ts'))
        assert 64<=len(segments)<=67
        # Probe the exact region of the simulated resume, independently of the subtitle file.
        f=ff('-ss','80.981','-i',p,'-t','1','-map','0:v:0','-f','framemd5','-')
        assert len(set(z.split(b',')[-1] for z in f.splitlines() if not z.startswith(b'#')))>=8
        records['server-'+language]=dict(segments=len(segments),bytes=sum(p.stat().st_size for p in segments),digest=hashlib.sha256(''.join(map(digest,segments)).encode()).hexdigest())
    (root/'sources.json').write_text(json.dumps(records,indent=2,sort_keys=True))
    print(json.dumps(records,sort_keys=True))
if __name__=='__main__':
    a=argparse.ArgumentParser();a.add_argument('folder');a.add_argument('--4k',dest='full',action='store_true')
    ns=a.parse_args();make(ns.folder,ns.full)
