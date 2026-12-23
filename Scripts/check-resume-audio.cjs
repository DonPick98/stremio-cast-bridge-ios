const {execFileSync:run}=require('child_process');
const f=process.env.FFMPEG || 'ffmpeg', p=process.env.FFPROBE || 'ffprobe';
const fs=require('node:fs'), path=require('node:path');
const tmp=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'castbridge-tones-'));
process.chdir(tmp);
console.log('Synthetic files:',tmp);
run(f,['-v','error','-f','lavfi','-i','testsrc2=size=64x48:rate=24','-f','lavfi','-i',
  String.raw`aevalsrc=0.25*sin(2*PI*if(lt(t\,2220)\,220\,880)*t):s=48000`,
  '-t','2226','-c:v','libx264','-preset','veryfast','-g','240','-sc_threshold','0','-c:a','aac','-ac','2','-threads','3','sample.mkv']);
const ff=(args)=>run(f,['-v','error',...args.split(' ')]);
const probe=(args)=>run(p,['-v','error',...args.split(' ')]).toString().trim();
const key=Number(probe('-select_streams v:0 -read_intervals 2225.574%+#1 -show_entries packet=pts_time -of csv=p=0 sample.mkv'));
// Some muxers shift both tracks to eliminate the AAC encoder's negative PTS.
// Measure the video origin and keep the same 10 ms relative tolerance.
const first=Number(probe('-select_streams v:0 -read_intervals 0%+#1 -show_entries packet=pts_time -of csv=p=0 sample.mkv'));
if(!Number.isFinite(first)||!Number.isFinite(key)||Math.abs(key-first-2220)>.01)throw Error(key);
for(const v of ["relative","absolute-experiment"]){
const out=v+'.mp4';
ff((v==="absolute-experiment"?'-copyts ':'')+'-seek_timestamp 1 -ss '+(key+.132434)+' -noaccurate_seek -i sample.mkv -map 0:v:0 -map 0:a:0 -sn -dn -c:v copy -af atrim=start='+(v==="relative"?'-0.132434':key)+' -c:a aac -b:a 192k -ac 2 '+(v==="absolute-experiment"?'-output_ts_offset -'+key+' ':'')+'-max_muxing_queue_size 2048 -avoid_negative_ts make_zero -f mp4 -movflags frag_keyframe+delay_moov+default_base_moof -frag_duration 1000000 -flush_packets 1 -y '+out);
const data=ff('-i '+out+' -ss 1 -t 1 -ac 1 -ar 48000 -f s16le pipe:1');
let count=0;for(let i=2;i<data.length;i+=2)if(data.readInt16LE(i-2)<0&&data.readInt16LE(i)>=0)count++;
if(Math.abs(count-880)>5)throw Error(v+" tone "+count);
console.log(v,count+' Hz',probe('-show_entries stream=codec_name,start_time,duration -of csv '+out));
}

