import fs from 'node:fs';import vm from 'node:vm';import assert from 'node:assert/strict';import path from 'node:path';
const concat=(...parts)=>Buffer.concat(parts),uint=n=>{const b=Buffer.alloc(8);b.writeBigUInt64BE(BigInt(n));return b;};
const size=n=>{for(let bytes=1;bytes<=8;bytes++){if(n<2**(7*bytes)-1){let v=BigInt(n)|(1n<<BigInt(7*bytes));const b=Buffer.alloc(bytes);for(let i=bytes-1;i>=0;i--){b[i]=Number(v&255n);v>>=8n;}return b;}}throw Error('size');};
const id=n=>Buffer.from(n.toString(16).padStart(n.toString(16).length+(n.toString(16).length%2),'0'),'hex');
const el=(n,b)=>concat(id(n),size(b.length),b),u=(n,v)=>el(n,uint(v)),str=(n,s)=>el(n,Buffer.from(s));
const header='[Script Info]\nScriptType: v4.00+\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n';
const track=format=>el(0x1654ae6b,el(0xae,concat(u(0xd7,2),u(0x73c5,1234),u(0x83,17),str(0x86,format==='ass'?'S_TEXT/ASS':'S_TEXT/UTF8'),str(0x22b59c,'eng'),...(format==='ass'?[str(0x63a2,header)]:[]))));
const info=el(0x1549a966,u(0x2ad7b1,1000000));
const tag=count=>el(0x1254c367,el(0x7373,concat(el(0x63c0,u(0x63c5,1234)),el(0x67c8,concat(str(0x45a3,'NUMBER_OF_FRAMES'),str(0x4487,String(count)))))));
const group=(order,time,text,duration,format)=>el(0xa0,concat(el(0xa1,concat(Buffer.from([0x82,time>>8,time&255,0]),Buffer.from(format==='ass'?`${order},0,Default,,0,0,0,,${text}`:text))),...(duration===null?[]:[u(0x9b,duration)])));
const timestamp=u(0xe7,0),padding=el(0xec,Buffer.alloc(8*1024*1024,0x5a));
const seek=positions=>el(0x114d9b74,concat(...positions.map(([key,p])=>el(0x4dbb,concat(el(0x53ab,id(key)),u(0x53ac,p))))));
function fixture(count=2,omit=false,lateDuration=2000,cueDuration=null,format='ass',noHead=false,fill=padding){
const tracks=track(format);
const cluster=el(0x1f43b675,concat(timestamp,group(0,1000,'EARLY CAPTION',2000,format),fill));
const finalCluster=el(0x1f43b675,concat(timestamp,group(1,9000,'LATE CAPTION',lateDuration,format)));
let head=seek([[0x1549a966,0],[0x1654ae6b,0],[0x1254c367,0],[0x1c53bb6b,0]]);const tags=tag(count),clusterPos=head.length+info.length+tracks.length+tags.length;
const cue=(time,rel,at=clusterPos)=>el(0xbb,concat(u(0xb3,time),el(0xb7,concat(u(0xf7,2),u(0xf1,at),u(0xf0,rel),...(time===9000&&cueDuration!==null?[u(0xb2,cueDuration)]:[])))));
const cues=el(0x1c53bb6b,concat(cue(1000,timestamp.length),...(omit?[]:[cue(9000,timestamp.length,clusterPos+cluster.length)])));
head=seek([[0x1549a966,head.length],[0x1654ae6b,head.length+info.length],[0x1254c367,head.length+info.length+tracks.length],[0x1c53bb6b,clusterPos+cluster.length+finalCluster.length]]);
if(noHead)head=el(0xec,Buffer.alloc(head.length-2));
return concat(Buffer.from('1a45dfa3a34286810142f7810142f2810442f381084282886d6174726f736b614287810442858102','hex'),el(0x18538067,concat(head,info,tracks,tags,cluster,finalCluster,cues)));}
vm.runInThisContext(fs.readFileSync(new URL('../Resources/MKVSubtitleExtractor.js',import.meta.url),'utf8'));
let bytes=0,requests=0,current=fixture();
globalThis.fetch=async(_url,options)=>{const m=/bytes=(\d+)-(\d+)/.exec(options.headers.Range),start=Number(m[1]),end=Math.min(Number(m[2]),current.length-1),body=current.subarray(start,end+1);bytes+=body.length;requests++;return{status:206,headers:{get:()=>`bytes ${start}-${end}/${current.length}`},arrayBuffer:async()=>body.buffer.slice(body.byteOffset,body.byteOffset+body.length)}};
const start=performance.now(),result=await CastMKV.indexedASS('native',0,'eng');
assert.equal(result.frames,2);assert.match(result.text,/EARLY CAPTION/);assert.match(result.text,/LATE CAPTION/);assert.match(result.text,/0:00:09.00,0:00:11.00/);assert(bytes<current.length/8);
const report={passed:true,fileBytes:current.length,readBytes:bytes,requests,milliseconds:Math.round(performance.now()-start)};
const original=current, before=bytes
current=fixture(2,false,2000,null,'ass',true)
const recovered=await CastMKV.indexedASS('native',0,'eng')
assert.equal(recovered.text,result.text)
assert(bytes-before<current.length/8);report.missingHeadBytes=bytes-before
current=fixture(2,true,2000,null,'ass',true)
await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'))
current=original

if(process.argv[2]){fs.mkdirSync(process.argv[2],{recursive:true});fs.writeFileSync(path.join(process.argv[2],'indexed-caption.mkv'),current);}
current=fixture(2,false,2000,null,'vtt',true,el(0xec,Buffer.alloc(128*1024,0x5a)))
const lab=await CastMKV.indexedText('native',0,'eng','vtt')
assert.equal(lab.frames,2)
assert.match(lab.text,/EARLY CAPTION[\s\S]*LATE CAPTION/)
if(process.argv[2])fs.writeFileSync(path.join(process.argv[2],'CastBridgeCaptionLab.mkv'),current)
current=original
assert.equal((await CastMKV.indexedASS('native',0,'en-US')).frames,2);
await assert.rejects(()=>CastMKV.indexedASS('native',0,'fr-FR'),/track/);
current=fixture(3);await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'));
current=fixture(2,true);await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'));
current=fixture(2,false,null,2000);
assert.match((await CastMKV.indexedASS('native',0,'eng')).text,/0:00:09.00,0:00:11.00/);
current=fixture(2,false,0);
const zero=await CastMKV.indexedASS('native',0,'eng');
assert.equal(zero.frames,2);
assert.match(zero.text,/EARLY CAPTION/);
assert.doesNotMatch(zero.text,/LATE CAPTION/);
current=fixture(2,false,0,null,'vtt');
const zeroSubRip=await CastMKV.indexedText('native',0,'eng','vtt');
assert.equal(zeroSubRip.frames,2);
assert.match(zeroSubRip.text,/00:00:01\.000 --> 00:00:03\.000\nEARLY CAPTION/);
assert.doesNotMatch(zeroSubRip.text,/LATE CAPTION/);
current=fixture(2,false,null,null);
await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'),/coverage/);
current=fixture(2,false,0,2000);
await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'),/blocks/);
current=fixture(2,false,3000,2000);
await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'),/blocks/);
// A/V payloads sit between cluster headers and between consecutive cues.
// One large cue forces an exact second read. Never truncate its text or
// give up earlier/later cues just to fit the budget.
function sparseFixture(count,prefixBytes=0,compact=false) {
  const tracks=track('vtt'), tags=tag(count), chunks=[], entries=[];
  const prefix=prefixBytes ? el(0xec,Buffer.alloc(prefixBytes)):Buffer.alloc(0);
  let head=seek([[0x1549a966,0],[0x1654ae6b,0],[0x1254c367,0],[0x1c53bb6b,0]]);
  const infoPosition=prefix.length+head.length;
  let pos=infoPosition+info.length+tracks.length+tags.length;
  for(let i=0;i<count;i++) {
    const time=1000+3000*i, pad=el(0xec,Buffer.alloc(compact ? 6200:141000+i*23)), t=u(0xe7,time);
    const text='CAPTION '+i+(i===17?' '+'a'.repeat(2600)+' LONG END':'');
    const cluster=el(0x1f43b675,concat(t,pad,group(i,0,text,1900,'vtt')));
    entries.push(el(0xbb,concat(u(0xb3,time),el(0xb7,concat(u(0xf7,2),u(0xf1,pos),u(0xf0,t.length+pad.length))))));
    chunks.push(cluster);pos+=cluster.length;
  }
  head=seek([[0x1549a966,infoPosition],[0x1654ae6b,infoPosition+info.length],[0x1254c367,infoPosition+info.length+tracks.length],[0x1c53bb6b,pos]]);
  const signature=Buffer.from('1a45dfa3a34286810142f7810142f2810442f381084282886d6174726f736b614287810442858102','hex');
  return concat(signature,el(0x18538067,concat(prefix,head,info,tracks,tags,...chunks,el(0x1c53bb6b,concat(...entries)))));
}
current=sparseFixture(48);bytes=0;requests=0;
if(process.argv[2])fs.writeFileSync(path.join(process.argv[2],'sparse-caption.mkv'),current);
const sparse=await CastMKV.indexedText('native',0,'eng','vtt');
assert.equal(sparse.frames,48);assert.match(sparse.text,/CAPTION 0\n/);
assert.match(sparse.text,/LONG END/);assert.match(sparse.text,/CAPTION 47/);
assert.equal(sparse.text.split(' --> ').length-1,48);
report.sparse={fileBytes:current.length,readBytes:bytes,requests};
assert(bytes<180_000,JSON.stringify(report.sparse));
assert(requests<=100,JSON.stringify(report.sparse));
current=sparseFixture(48,96*1024);bytes=0;requests=0;
const extended=await CastMKV.indexedText('native',0,'eng','vtt');
assert.equal(extended.text,sparse.text);
assert(bytes<220_000 && requests<=101);
current=sparseFixture(1024,0,true);bytes=0;requests=0;
await assert.rejects(()=>CastMKV.indexedText('native',0,'eng','vtt'),/limit/);
assert(requests<10);
report.overBudget={readBytes:bytes,requests};
// A server accepting the probe but ignoring Range afterwards is unsafe.
const rangeFetch=globalThis.fetch;
globalThis.fetch=async(url,options)=>options.headers.Range.startsWith('bytes=0-')?rangeFetch(url,options):{status:200};
await assert.rejects(()=>CastMKV.indexedText('native',0,'eng','vtt'));
globalThis.fetch=async()=>({status:200});await assert.rejects(()=>CastMKV.indexedASS('native',0,'eng'));
console.log(JSON.stringify(report));
