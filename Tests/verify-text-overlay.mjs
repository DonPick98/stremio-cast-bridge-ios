import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {checkOverlaySeek} from './verify-overlay-seek.mjs';
const root=process.argv[2],report=JSON.parse(fs.readFileSync(path.join(root,'engine-validation.json'),'utf8'));
function check(key,suffix){
const file=path.join(root,'text-overlay-delay.'+suffix),state=report[key];
const timeline=checkOverlaySeek(file,process.argv[3],3.25);
const pictures=[1,3.5,6.6].map(time=>{
 const r=spawnSync('ffmpeg',['-v','error','-ss',String(time),'-i',file,'-frames:v','1','-vf','crop=iw:ih/2:0:ih/2,format=gray','-f','rawvideo','pipe:1'],{maxBuffer:4*1024*1024});
 const bright=r.stdout?.reduce((n,v)=>n+(v>160?1:0),0)??0;
 return {time,bright,passed:r.status===0&&r.stdout.length>10000&&(time===3.5?bright>60:bright<10)};
});
const sound=spawnSync('ffmpeg',['-v','error','-i',file,'-map','0:a:0','-ac','1','-ar','8000','-f','s16le','pipe:1'],{maxBuffer:2*1024*1024});
let crossings=0,energy=0,last=0,n=0;
for(let i=0;i+1<(sound.stdout?.length??0);i+=2){const v=sound.stdout.readInt16LE(i);if(n&&((v>=0)!==(last>=0)))crossings++;energy+=v*v;last=v;n++;}
const audio={frequency:crossings*8000/(2*n),rms:Math.sqrt(energy/n)/32768};
const passed=state?.passed===true&&state.cleanup===true&&timeline.passed&&pictures.every(p=>p.passed)&&sound.status===0&&n>68000&&Math.abs(audio.frequency-440)<20&&audio.rms>0.01;
const result={passed,timeline,pictures,audio,cleanup:state?.cleanup};
return {...result,kind:key,audioEncoder:state?.audioEncoder};
}
const rows=[check('textOverlay','mp4'),check('textOverlayVP8','webm')];
const cases=[['srt',false,'yellow',0],['srt',true,'yellow',0],['srt',true,'cyan',0],['ass',true,'yellow',0],['ass',true,'cyan',0],['srt',true,'yellow',1.5],['hevc',true,'yellow',0],['mov-text',true,'yellow',0]];
const streaming=cases.map(([codec,normalized,color,delay])=>{
 const name=`${codec}-${normalized?'normalized':'original'}-${color}${delay?'-delayed':''}`;
 const file=path.join(root,`text-overlay-streaming-${name}.mp4`);
 const state=report.independentCaptions?.streamingTextOverlay?.find(row=>row.codec===codec&&row.normalized===normalized&&row.color===color&&row.delay===delay);
 const expectedStart=6-(state?.offset??0)+delay;
 const times=[Math.max(0.1,expectedStart-0.60),expectedStart+1.35,expectedStart+3.45];
 const pictures=times.map((time,index)=>{
  const width=1920,height=540;
  const r=spawnSync('ffmpeg',['-v','error','-ss',String(time),'-i',file,'-frames:v','1','-vf','crop=iw:ih/2:0:ih/2,format=rgb24','-f','rawvideo','pipe:1'],{maxBuffer:4*1024*1024});
  let firstRow=height,lastRow=-1,colored=0,bright=0,dark=0;
  for(let i=0;i+2<(r.stdout?.length??0);i+=3){
   const [red,green,blue]=[r.stdout[i],r.stdout[i+1],r.stdout[i+2]];
   if(Math.max(red,green,blue)<35)dark++;
   if(Math.max(red,green,blue)>150)bright++;
   if(green<145 || (color==='yellow' ? red<145||blue>105 : blue<145||red>105))continue;
   const row=Math.floor(i/(3*width));
   firstRow=Math.min(firstRow,row);
   lastRow=Math.max(lastRow,row);
   colored++;
  }
  const glyphHeight=colored ? lastRow-firstRow+1 : 0;
  const visible=index===1 ? colored>60&&colored>bright*0.5&&(color==='cyan'?dark>1000:dark<50) : bright<10&&dark<50;
  return {time,colored,bright,dark,glyphHeight,passed:r.status===0&&r.stdout?.length===width*height*3&&visible};
 });
 return {codec,normalized,color,delay,pictures,passed:state?.passed===true&&pictures.every(picture=>picture.passed)};
});
const sizeChecks=['srt','ass'].map(codec=>{
 const size=color=>streaming.find(row=>row.codec===codec&&row.normalized&&row.color===color&&row.delay===0).pictures[1].glyphHeight;
 const small=size('yellow'),large=size('cyan');
 return {codec,small,large,passed:small>0&&large>small*1.6};
});
function hevcSync() {
 const width=480,height=270,frameSize=width*height*3,fps=24000/1001;
 const file=path.join(root,'text-overlay-streaming-hevc-normalized-yellow.mp4');
 const expected=6-(report.independentCaptions?.streamingTextOverlay?.find(row=>row.codec==='hevc')?.offset??0);
 const args=['-v','error','-i',file,'-t','2'];
 const video=spawnSync('ffmpeg',[...args,'-an','-vf',`scale=${width}:${height},format=rgb24`,'-fps_mode','passthrough','-f','rawvideo','pipe:1'],{maxBuffer:24*1024*1024});
 const audio=spawnSync('ffmpeg',[...args,'-vn','-ac','1','-ar','8000','-f','s16le','pipe:1'],{maxBuffer:65536});
 if(video.status!==0||audio.status!==0)return {passed:false};
 let picture,caption,sound;
 for(let i=0;i+1<audio.stdout.length;i+=2){
  if(Math.abs(audio.stdout.readInt16LE(i))>300){sound=i/16000;break;}
 }
 for(let start=0;start+frameSize<=video.stdout.length;start+=frameSize){
  const time=start/(frameSize*fps);
  const marker=start+3*(10*width+10);
  if(picture===undefined&&Math.min(video.stdout[marker],video.stdout[marker+1],video.stdout[marker+2])>200)picture=time;
  if(caption!==undefined)continue;
  let yellow=0;
  for(let i=start+frameSize/2;i<start+frameSize;i+=3){
   if(video.stdout[i]>120&&video.stdout[i+1]>120&&video.stdout[i+2]<100)yellow++;
  }
  if(yellow>12)caption=time;
 }
 const times=[picture,sound,caption];
 const spread=Math.max(...times)-Math.min(...times);
 return {expected,picture,sound,caption,spread,passed:times.every(time=>Math.abs(time-expected)<0.20)&&spread<0.125};
}
const sync=hevcSync();
const result={passed:rows.every(r=>r.passed)&&streaming.every(r=>r.passed)&&sizeChecks.every(r=>r.passed)&&sync.passed,rows,streaming,sizeChecks,sync};
fs.writeFileSync(path.join(root,'text-overlay-check.json'),JSON.stringify(result,null,2));console.log(JSON.stringify(result));
if(!result.passed)process.exitCode=1;
