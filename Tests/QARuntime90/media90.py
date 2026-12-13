#!/usr/bin/env python3
"""Make per-run test media. Big Buck Bunny trailer (c) copyright 2008,
Blender Foundation / www.bigbuckbunny.org, CC BY 3.0
https://peach.blender.org/about/  https://creativecommons.org/licenses/by/3.0/
The images are looped and transcoded locally for decoder testing. Replace audio
and subtitles with unambiguous synthetic track markers. No media upload.
"""
import argparse, hashlib, json, re, subprocess as sp
from pathlib import Path
TRAILER="https://download.blender.org/peach/trailer/trailer_720p.mov"
DIGEST="cb7be60feb4fd4ff5b006e35e824201a48361b7ebc2f2bbcaf3351912035561a"
def measure(folder):
    folder=Path(folder)
    p=folder/'video/ita.m3u8'
    slots=p.read_text().splitlines()
    durations=[float(x.split(':')[1].split(',')[0]) for x in slots if x.startswith('#EXTINF:')]
    names=[x for x in slots if x and not x.startswith('#')]
    assert len(durations)==len(names)>60 and all(re.fullmatch(r'ita-\d\d\d\.ts',x) for x in names)
    counts=[(p.parent/x).stat().st_size for x in names]
    assert all(1.0<d<2.1 for d in durations[:-1])
    mean=8*sum(counts)/sum(durations)/1e6
    peak=max(8*n/d/1e6 for n,d in zip(counts,durations) if d>1)
    assert .20<mean<1.3 and peak<1.95 and 131<sum(durations)<133
    info=sp.check_output(['ffprobe','-v','error','-allowed_extensions','ALL','-show_entries','stream=codec_name,profile,level,width,height,channels,avg_frame_rate','-of','json',str(p)])
    v,a=json.loads(info)['streams'][:2]
    assert v['codec_name']=='h264' and v['width']==848 and v['height']==480 and v['level']<=41
    assert a['codec_name']=='aac' and a['channels']==2
    cues=json.loads(sp.check_output(['ffprobe','-v','error','-select_streams','s:2','-show_entries','packet=stream_index,pts_time,duration_time','-print_format','json',str(folder/'qa-hevc.mkv')]))['packets']
    assert len(cues)==12 and cues[7]['stream_index']==5
    start=float(cues[7]['pts_time']);end=start+float(cues[7]['duration_time'])
    assert start<80.981<end
    print(json.dumps({'clip':'Blender Foundation, Big Buck Bunny trailer (CC BY 3.0); looped, reencoded; generated audio/text markers','meanMbps':round(mean,3),'peakSegmentMbps':round(peak,3),'duration':round(sum(durations),3),'cue8Start':round(start,3),'cue8End':round(end,3),'v':v,'a':a},separators=(',',':')),flush=True)
    return start,end
def generate(old,clip,folder):
    assert clip.stat().st_size==17810888 and hashlib.sha256(clip.read_bytes()).hexdigest()==DIGEST
    assert not folder.exists()
    src=(old/'fixtures89.py').read_text()
    for before,after in (
        ("inputs=['-f','lavfi','-i',video]","inputs=['-stream_loop','4','-i',str(clip)]"),
        ("ff(*inputs,*maps,'-vf','format=yuv420p,pad=", "ff(*inputs,*maps,'-t',str(T),'-vf','fps=24000/1001,format=yuv420p,pad="),
        ("(3840,2160) if hevc and full else (1280,720)","(1280,720)"),
        ("'-vf','scale=640:360'","'-vf','scale=848:480,setsar=1,format=yuv420p'"),
        ("'ultrafast','-threads:v','2','-b:v','380k','-maxrate','520k','-bufsize','540k'","'veryfast','-threads:v','2','-profile:v','high','-level:v','3.1','-b:v','710k','-maxrate','950k','-bufsize','800k'"),
    ):
        assert src.count(before)==1
        src=src.replace(before,after)
    # This file is part of the reviewed, pinned comparison suite, never media.
    module={'clip':clip,'__name__':'fixtures90'}
    exec(compile(src,'fixtures90.py','exec'),module)
    module['make'](folder,False)
    measure(folder)
if __name__=='__main__':
    args=argparse.ArgumentParser()
    args.add_argument('old',type=Path);args.add_argument('clip',type=Path);args.add_argument('folder',type=Path)
    opts=args.parse_args()
    generate(opts.old,opts.clip,opts.folder)
