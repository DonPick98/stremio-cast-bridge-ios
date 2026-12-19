import fs from 'node:fs';
import {checkSeekContent} from './check-seek-content.mjs';
import path from 'node:path';
import {checkOverlaySeek} from './verify-overlay-seek.mjs';
const root=process.argv[2],report=JSON.parse(fs.readFileSync(path.join(root,'seek-trials.json'),'utf8'));
for(const row of report.trials){
 try {row.frames=row.captured ? checkOverlaySeek(path.join(root,`seek-trial-${row.name}.mp4`),path.join(root,'source.mkv'),report.position):{passed:false};}
 catch {row.frames={passed:false,error:'decode'};}
 try {row.content=row.captured ? checkSeekContent(path.join(root,`seek-trial-${row.name}.mp4`),report.position):{passed:false};}
 catch {row.content={passed:false,error:"decode"};}
}
fs.writeFileSync(path.join(root,'seek-trial-checks.json'),JSON.stringify(report,null,2));
console.log(JSON.stringify(report));
// Report every missing or failed variant, including the independent control.
for(const name of ["libass",...["ffv1","rawvideo"].flatMap(codec=>
   ["baseline","software","clock","software-clock"].map(mode=>codec+"-"+mode))]) {
 const rows=report.trials.filter(r=>r.name===name);
 if(rows.length!==1 || !rows[0].frames?.passed || !rows[0].content?.passed ||
    (name.startsWith("rawvideo-") && rows[0].frames.frames!==rows[0].frames.expectedFrames)) {
    console.error("Failed seek validation",name);process.exitCode=1;
 }
}
