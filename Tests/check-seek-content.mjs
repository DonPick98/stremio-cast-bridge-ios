import {spawnSync} from "node:child_process";
import path from "node:path";
import fs from "node:fs";
import {fileURLToPath} from "node:url";

// The synthetic HEVC fixture has a black lower half except for the ASS cue
// at source times 6..9 and a 440 Hz tone on the selected second audio track.
export function checkSeekContent(file,position) {
  function decode(args) {
    const run=spawnSync(process.env.FFMPEG || "ffmpeg",["-v","error","-i",file,...args],{maxBuffer:8*1024*1024});
    if(run.status!==0) throw Error(run.stderr?.toString().slice(-300) || "decode failed");
    return run.stdout;
  }
  const pictures=[5.5,6.5,8.5,9.5].map(source=>{
    const data=decode(["-ss",String(source-position),"-map","0:v:0","-frames:v","1","-vf","crop=iw:ih/2:0:ih/2,format=gray","-f","rawvideo","pipe:1"]);
    const bright=data.reduce((sum,v)=>sum+(v>160?1:0),0);
    return {source,bright,passed:data.length>10000 && (source>6 && source<9 ? bright>60 : bright<10)};
  });
  const samples=decode(["-map","0:a:0","-ac","1","-ar","8000","-f","s16le","pipe:1"]);
  let n=0,energy=0,crossings=0,last=0;
  for(let i=0;i+1<samples.length;i+=2){
    const value=samples.readInt16LE(i);
    if(n && (value>=0)!==(last>=0)) crossings++;
    energy+=value*value; n++; last=value;
  }
  const hz=crossings*4000/n, rms=Math.sqrt(energy/n)/32768;
  return {pictures,hz,rms,seconds:n/8000,passed:pictures.every(p=>p.passed) && Math.abs(hz-440)<20 && rms>0.01 && Math.abs(n/8000-(12-position))<0.25};
}
if(process.argv[1] && path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  const root=process.argv[2],report=JSON.parse(fs.readFileSync(path.join(root,"seek-trials.json"),"utf8"));
  for(const row of report.trials){
    if(!row.captured) {console.log(row.name,"no capture");continue;}
    const r=checkSeekContent(path.join(root,"seek-trial-"+row.name+".mp4"),report.position);
    console.log(row.name,r.passed,r.pictures.map(p=>p.bright),r.hz.toFixed(2),r.seconds);
  }
}
