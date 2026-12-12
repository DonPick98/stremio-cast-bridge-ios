import fs from 'node:fs'
import vm from 'node:vm'
import path from 'node:path'
const [repo,dir]=process.argv.slice(2)
const script=fs.readFileSync(path.resolve(repo,'Resources/MKVSubtitleExtractor.js'),'utf8')
import {execFileSync} from "node:child_process"
import {createHash} from "node:crypto"
let fixture
async function exec({ordinal=2,lang='it',data=fixture,status=206,failAt=Infinity,mbps=3,rtt=40}={}){
  let bytes=0,reads=[],parallel=0,limit=0,source=data
  const local={Uint8Array,TextDecoder,TextEncoder,fetch:async(url,{headers})=>{
    if(url!=='offline')throw Error('forbidden')
    const match=/^bytes=(\d+)-(\d+)$/.exec(headers.Range);if(!match) throw Error('unbounded')
    const left=+match[1],right=Math.min(+match[2],data.length-1)
    if(reads.length>=2048||right-left>=1048576||left<0||left>right)throw Error('limit')
    reads.push([left,right])
    if(reads.length>=failAt)throw Error('network')
    parallel++;limit=Math.max(limit,parallel);await Promise.resolve();parallel--
    return {status,headers:{get:()=> 'bytes '+left+'-'+right+'/'+data.length},arrayBuffer:async()=>{
      if(bytes+right-left+1>8388608)throw Error('limit')
      const a=source.subarray(left,right+1);bytes+=a.length
      return a.buffer.slice(a.byteOffset,a.byteOffset+a.byteLength)
    }}
  }}
  vm.runInNewContext(script,local)
  let result,error
  try {result=await local.CastMKV.indexedText('offline',ordinal,lang,'vtt')}catch(e){error=e.message||String(e)}
  return {result,error,bytes,reads,parallel:limit,conservativeMs:8*bytes/(1000*mbps)+rtt*reads.length}
}

let report={execution:'bounded-index-host',ios:false,jsSha256:createHash('sha256').update(script).digest('hex'),inputs:[]}
for(const [name,ordinal,track,position,n] of [['qa-h264.mkv',3,12,9.112,3],['qa-hevc.mkv',2,5,80.981,8]]){
 const file=path.join(dir,name)
 fixture=fs.readFileSync(file)
 const probe=JSON.parse(execFileSync('ffprobe',['-v','error','-select_streams','s:'+ordinal,'-show_entries','packet=stream_index,pts_time,duration_time','-print_format','json',file])).packets
 const ok=await exec({ordinal})
 const seconds=s=>s.split(':').reduce((n,x)=>60*n+Number(x),0)
 const cues=[...(ok.result?.text||'').matchAll(/([0-9:.]+) --> ([0-9:.]+)\r?\n([^\r\n]+)/g)]
 const timing=cues.length===probe.length && cues.every(([_,a,b,t],i)=>probe[i].stream_index===track && Math.abs(+probe[i].pts_time-seconds(a))<.001 && Math.abs(+probe[i].pts_time+ +probe[i].duration_time-seconds(b))<.001 && t==='CBQA ITA '+String(i+1).padStart(2,'0'))
 const hit=cues.filter(([_,a,b,t])=>seconds(a)<=position && seconds(b)>position && t==='CBQA ITA '+String(n).padStart(2,'0')).length===1
 const rejects=[]
 for (const [label,opts] of Object.entries({badOrdinal:{ordinal:1},badLanguage:{ordinal,lang:'fr'},noRange:{ordinal,status:200},partial:{ordinal,failAt:3}})) {
  const err=await exec(opts)
  if(err.error && !err.result && (opts.status!==200 || (err.bytes===0 && err.reads.length===1))) rejects.push(label)
 }
 const altered=Buffer.from(fixture.toString('latin1').replaceAll("NUMBER_OF_FRAMES","NO_TEST_COUNT_XX"),'latin1')
 const missingCount=await exec({ordinal,data:altered})
 const refusesTruncated=missingCount.error==='count' && !missingCount.result && missingCount.reads.length===1 && missingCount.bytes<=98304
 const pass=refusesTruncated && !ok.error && timing && hit && cues.length===12 && rejects.length===4 && ok.reads.length===ok.result.requests && ok.bytes===ok.result.bytes && ok.bytes<fixture.length/3 && ok.parallel<=4
 report.inputs.push({name,ordinal,track,position,bytes:ok.bytes,requests:ok.reads.length,concurrency:ok.parallel,pass,cues:cues.length,hit,timing,rejects,noCountFailsClosed:refusesTruncated,error:ok.error || null})
 if(!pass)process.exitCode=1
}
console.log(JSON.stringify(report))
