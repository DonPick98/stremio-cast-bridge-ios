// Cast Bridge adapter for mkv-subtitle-extractor, MIT (Shy), pinned in UPSTREAM.md.
// Only complete, frame-count-verified indexed text tracks are accepted.
import {RangeReader} from './src/io/range-reader.js';
import {parseSegment} from './src/mkv/segment.js';
import {parseTracks} from './src/mkv/tracks.js';
import {parseCues} from './src/mkv/cues.js';
import {readTargetedBlocks} from './src/mkv/clusters.js';
import {assembleAss} from './src/subtitle/ass.js';
import {assembleVtt} from './src/subtitle/vtt.js';
import {parseElementHeader,iterateChildren,readUint,readUtf8} from './src/ebml/parser.js';

export async function indexedASS(url:string,ordinal:number,language:string) {
  return indexedText(url,ordinal,language,'ass');
}

export async function indexedText(url:string,ordinal:number,language:string,format:'ass'|'vtt') {
  const reader=new RangeReader(url);
  await reader.init();
  const seg=await parseSegment(reader);
  // A missing SeekHead need not mean missing cues. Walk only declared
  // top-level boundaries, never search inside compressed media for IDs.
  const needed=new Set([0x1654AE6B,0x1254C367,0x1C53BB6B]);
  for(const entry of seg.seekEntries)needed.delete(entry.id);
  if(needed.size){
    const base=seg.segmentDataOffset,end=base+seg.segmentDataSize;
    if(!Number.isSafeInteger(end)||end>reader.size)throw Error('index');
    let at=base;
    for(let i=0;i<16 && at<end && needed.size;i++){
      const h=parseElementHeader(await reader.read(at,Math.min(12,end-at),true),0);
      const next=at+h.dataOffset+h.dataSize;
      if(h.unknownSize||!Number.isSafeInteger(next)||next<=at||next>end)throw Error('index');
      if(needed.delete(h.id))seg.seekEntries.push({id:h.id,position:at-base});
      at=next;
    }
    if(needed.size)throw Error('index');
  }
  const seek=(id:number)=>{const e=seg.seekEntries.find(x=>x.id===id);if(!e)throw Error('index');return e.position+seg.segmentDataOffset;};
  async function element(at:number) {
    const h=parseElementHeader(await reader.read(at,12),0);
    if(h.unknownSize||h.dataSize<0||h.dataSize>524288)throw Error('limit');
    const data=await reader.read(at,h.dataOffset+h.dataSize);
    if(data.length!==h.dataOffset+h.dataSize)throw Error('truncated');
    return {data,h};
  }
  const all=await parseTracks(reader,seg.segmentDataOffset,seek(0x1654AE6B)-seg.segmentDataOffset);
  const chosen=all[ordinal];
  const codecs=format==='ass'?['S_TEXT/ASS','S_TEXT/SSA']:['S_TEXT/UTF8'];
  if(!chosen||!codecs.includes(chosen.codecId))throw Error('codec');
  const lang=(s:string)=>{
    const primary=s.toLowerCase().split(/[-_]/)[0];
    const aliases:Record<string,string>={eng:'en',ita:'it',fra:'fr',fre:'fr',deu:'de',ger:'de',spa:'es',jpn:'ja',kor:'ko',por:'pt',zho:'zh',chi:'zh',rus:'ru',ukr:'uk',ara:'ar',heb:'he',hin:'hi',pol:'pl',nld:'nl',dut:'nl',tur:'tr'};
    return aliases[primary]||primary;
  };
  if(lang(language)!=='und'&&chosen.language&&lang(chosen.language)!==lang(language))throw Error('track');
  const {data:tracks,h:th}=await element(seek(0x1654AE6B));
  const hex=(data:Uint8Array,o:number,n:number)=>Array.from(data.subarray(o,o+n)).map(x=>x.toString(16).padStart(2,'0')).join('').replace(/^0+/,'');
  let uid='';
  for(const entry of iterateChildren(tracks,th.dataOffset,th.dataSize)) {
    if(entry.id!==0xAE)continue;
    const children=Array.from(iterateChildren(tracks,entry.dataOffset,entry.dataSize));
    const number=children.find(x=>x.id===0xD7);
    if(!number||readUint(tracks,number.dataOffset,number.dataSize)!==chosen.trackNumber)continue;
    if(children.some(x=>x.id===0x6D80||x.id===0x23314F||x.id===0x537F||x.id===0x56AA))throw Error('encoding');
    const id=children.find(x=>x.id===0x73C5);if(id)uid=hex(tracks,id.dataOffset,id.dataSize);
  }
  if(!uid)throw Error('uid');
  const {data:tags,h:tagHeader}=await element(seek(0x1254C367));
  let expected=0;
  for(const tag of iterateChildren(tags,tagHeader.dataOffset,tagHeader.dataSize)) {
    if(tag.id!==0x7373)continue;
    const children=Array.from(iterateChildren(tags,tag.dataOffset,tag.dataSize));
    const targets=children.find(x=>x.id===0x63C0);if(!targets)continue;
    const ids=Array.from(iterateChildren(tags,targets.dataOffset,targets.dataSize)).filter(x=>x.id===0x63C5);
    if(!ids.some(x=>hex(tags,x.dataOffset,x.dataSize)===uid))continue;
    for(const simple of children.filter(x=>x.id===0x67C8)) {
      const fields=Array.from(iterateChildren(tags,simple.dataOffset,simple.dataSize));
      const name=fields.find(x=>x.id===0x45A3),value=fields.find(x=>x.id===0x4487);
      if(name&&value&&readUtf8(tags,name.dataOffset,name.dataSize)==='NUMBER_OF_FRAMES') {
        const v=readUtf8(tags,value.dataOffset,value.dataSize);
        if(!/^\d{1,5}$/.test(v))throw Error('count');expected=Number(v);
      }
    }
  }
  if(expected<1||expected>12000)throw Error('count');
  // Cap index size before upstream parse allocates entries.
  await element(seek(0x1C53BB6B));
  const cues=(await parseCues(reader,seg.segmentDataOffset,seek(0x1C53BB6B)-seg.segmentDataOffset)).filter(c=>c.track===chosen.trackNumber);
  if(cues.length!==expected||cues.some(c=>c.relativePosition===undefined)||new Set(cues.map(c=>c.clusterPosition+':'+c.relativePosition)).size!==expected)throw Error('frames_'+expected+'_'+cues.length);
  // Read only a fixed-size cluster prefix to attest the clock and bounds.
  // Nonstandard placement outside that prefix uses the existing native fallback.
  const verifiedClusters=new Map<number,{headerSize:number;ticks:number;end:number}>();let next=0;
  const positions=Array.from(new Set(cues.map(c=>c.clusterPosition)));
  if(!Number.isSafeInteger(seg.info.timestampScale)||seg.info.timestampScale<=0)throw Error('timestamp');
  const prefixBytes: (at:number)=>number = at=>Math.min(64,reader.size-at);
  // Native reads stop at 2,048 requests. Abort before the first cluster
  // when even an optimistic cache-aware request count cannot fit. A cluster
  // header spans 5...12 bytes, so a nominal gap >4096+7 is never merged.
  if(reader.requestCount+positions.length+cues.length>2048){
    const headers=positions.filter(p=>{
      const at=seg.segmentDataOffset+p;
      return !reader.intersectsCache(at,prefixBytes(at));
    }).length;
    const targets=cues.map(c=>seg.segmentDataOffset+c.clusterPosition+c.relativePosition!).sort((a,b)=>a-b);
    let groups=0,charged=false;
    for(let i=0;i<targets.length;i++){
      if(i>0 && targets[i]-targets[i-1]>4096+7)charged=false;
      if(!charged && !reader.intersectsCache(targets[i]+5,8)){groups++;charged=true;}
    }
    if(reader.requestCount+headers+groups>2048)throw Error('limit');
  }
  async function verifyHeaders(){while(next<positions.length){
    const pos=positions[next++],at=seg.segmentDataOffset+pos;
    if(!Number.isSafeInteger(at)||at<seg.segmentDataOffset||at>=reader.size)throw Error('cluster');
    const wanted=prefixBytes(at),prefix=await reader.read(at,wanted,true);
    if(prefix.length!==wanted)throw Error('truncated');
    const h=parseElementHeader(prefix,0),end=at+h.dataOffset+h.dataSize;
    if(h.id!==0x1F43B675||h.unknownSize||!Number.isSafeInteger(end)||end>reader.size)throw Error('cluster');
    let ticks;
    for(const child of iterateChildren(prefix,h.dataOffset,Math.min(h.dataSize,prefix.length-h.dataOffset))){
      const childEnd=child.dataOffset+child.dataSize;
      if(child.unknownSize||childEnd>prefix.length||at+childEnd>end)break;
      if(child.id===0xE7){
        if(child.dataSize<1||child.dataSize>8)break;
        const t=readUint(prefix,child.dataOffset,child.dataSize);
        if(Number.isSafeInteger(t)&&t>=0)ticks=t;
        break;
      }
    }
    if(ticks===undefined)throw Error('timestamp');
    verifiedClusters.set(pos,{headerSize:h.dataOffset,ticks,end});
  }}
  await Promise.all(Array.from({length:Math.min(4,positions.length)},verifyHeaders));
  const blocks=await readTargetedBlocks(reader,seg.segmentDataOffset,cues,new Set([chosen.trackNumber]),seg.info.timestampScale,4,undefined,verifiedClusters);
  if(blocks.length!==expected||blocks.some(b=>!Number.isFinite(b.timestampMs)||b.timestampMs<0))throw Error('blocks_'+expected+'_'+blocks.length);
  // An unspecified end still requires FFmpeg. An explicit zero duration is
  // an empty interval and can be discarded after every indexed block is verified.
  if(blocks.some(b=>b.durationMs===undefined||!Number.isFinite(b.durationMs)||b.durationMs<0))throw Error('coverage');
  const visible=blocks.filter(b=>b.durationMs!==0);
  if(!visible.length)throw Error('coverage');
  const output=format==='ass'?assembleAss(chosen,visible):assembleVtt(chosen,visible);
  if(output.length>1048576)throw Error('limit');
  const text=new TextDecoder().decode(output);
  if(format==='ass'&&text.split(/\r?\n/).filter(line=>line.startsWith('Dialogue:')).length!==visible.length)throw Error('coverage');
  return {text,frames:expected,bytes:reader.bytesDownloaded,requests:reader.requestCount};
}
