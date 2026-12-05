import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
const root = process.argv[2];
const load = name => JSON.parse(fs.readFileSync(path.join(root,name)));
const app = load('link-app-report.json');
const checks = ['control','stalled'].map(name=>{
  const row=load(name+'-transfer.json'), appRow=app.find(x=>x.name===name);
  const media=path.join(root,name+'.mp4'), bytes=fs.readFileSync(media);
  let p=0, fragments=0;
  while(p+8<=bytes.length) {
    const short=bytes.readUInt32BE(p);
    if(short===1 && p+16>bytes.length)break;
    const size=short===1?Number(bytes.readBigUInt64BE(p+8)):short;
    if(size<(short===1?16:8) || size>bytes.length-p)break;
    if(bytes.toString('ascii',p+4,p+8)==='mdat')fragments++;
    p+=size;
  }
  const ff=spawnSync('ffprobe',['-v','error','-select_streams','v:0','-show_entries','frame=best_effort_timestamp_time','-of','json',media],{encoding:'utf8',maxBuffer:10e6});
  const times=(JSON.parse(ff.stdout||'{}').frames||[]).map(x=>Number(x.best_effort_timestamp_time));
  const gap=times.slice(1).reduce((max,t,i)=>Math.max(max,t-times[i]),0);
  function yellow(seconds) {
    const frame=spawnSync('ffmpeg',['-v','error','-ss',String(seconds),'-i',media,'-frames:v','1','-vf','crop=iw:200:0:ih-200','-pix_fmt','rgb24','-f','rawvideo','-'],{maxBuffer:2e6});
    if(frame.status!==0 || !frame.stdout?.length)return -1;
    let n=0; for(let i=0;i<frame.stdout.length;i+=3) if(frame.stdout[i]>145&&frame.stdout[i+1]>125&&frame.stdout[i+2]<100)n++;
    return n;
  }
  const captions=[yellow(6),yellow(8.5),yellow(60),yellow(65.5),yellow(69)];
  return {name,...row,app:appRow,fragments,completeBytes:p,frames:times.length,end:times.at(-1),maxGap:gap,captions,
    passed:row.status===200 && row.cors==='*' && row.eof && !row.error && row.bytes===p && p===bytes.length &&
      fragments>=30 && ff.status===0 && !ff.stderr && times.length>=1726 && times.at(-1)>=71.8 && gap<0.085 &&
      captions[0]===0 && captions[1]>40 && captions[2]===0 && captions[3]>40 && captions[4]===0 &&
      appRow?.cleanup && appRow.done && !appRow.failed &&
      (name==='control'||(row.stalls.length===2&&row.stalls[0].seconds>=3&&row.stalls[1].seconds>=7))};
});
const out={passed:checks.every(x=>x.passed),checks};
fs.writeFileSync(path.join(root,'link-independent.json'),JSON.stringify(out,null,2));
console.log(JSON.stringify(out));
if(!out.passed)process.exitCode=1;
