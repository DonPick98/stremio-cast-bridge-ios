// Deliberately opt-in. No endpoint, implicit demux, local self-signing,
// issuer key, secret, media title or source URL is included.
#if CAST_AUTONOMOUS_PREVIEW || CAST_R8_INPLACE
import Foundation
import CryptoKit
import JavaScriptCore

@MainActor struct CB2CaptionEvidence {
    typealias Selection = CB2CaptionTransfer.Selection
    typealias Receipt = CB2CaptionTransfer.Receipt

    let selection: Selection
    let receipt: Receipt
    let text: String
    // Sidecars and embedded receipts have different provenance. The latter
    // are tied to the live gesture and its immutable selection nonce.
    private let validUntil: Int
    private var validity: EmbeddedValidity?
    var expiresAt: Int {
        guard validity?.live() != false else { return 0 }
        return validUntil
    }

    @MainActor private final class EmbeddedValidity {
        private var valid: (@MainActor () -> Bool)?
        private let wall: Int
        private let deadline: TimeInterval
        init(expiresAt: Int, current: @escaping @MainActor () -> Bool) {
            valid = current
            wall = expiresAt
            deadline = ProcessInfo.processInfo.systemUptime +
                max(0, Double(expiresAt) - Date().timeIntervalSince1970)
        }
        func live() -> Bool {
            guard let check = valid, Date().timeIntervalSince1970 < Double(wall),
                  ProcessInfo.processInfo.systemUptime < deadline,
                  check(), valid != nil else { valid = nil; return false }
            return true
        }
        func revoke() { valid = nil }
    }
    private static var observingEmbedded = false
    // Copying a value does not copy its grant. Withdrawing any copy retires all.
    func revokeEmbedded() { validity?.revoke() }

    // Only canonical values are signed. This is intentionally not Decodable:
    // the caller rejects ambiguous wire types/duplicate keys before constructing
    // this object. Authority and the current selection are separate inputs.
    struct Manifest {
        let source: String
        let revision: String
        let track: String
        let lang: String
        let role: String
        let bytes: Int
        let cues: Int
        let sha256: String
        let issuedAt: Int
        let expiresAt: Int
    }
    enum Failure: Error {
        case format, expired, selection, signature, digest, document
    }
    // Suppress the memberwise initializer. Construction is intentionally
    // unavailable to legacy flags, extraction windows or raw VTT alone.
    private init(selection: Selection, receipt: Receipt, text: String, expiresAt: Int) {
        self.selection = selection
        self.receipt = receipt
        self.text = text
        self.validUntil = expiresAt
        self.validity = nil
    }
    private static func hex(_ value: String, _ count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func declaration(_ m: Manifest) -> Data {
        let lines = [
            "CB2-SIDECAR-V1", "source=\(m.source)", "revision=\(m.revision)",
            "track=\(m.track)", "lang=\(m.lang)", "role=\(m.role)",
            "bytes=\(m.bytes)", "cues=\(m.cues)", "sha256=\(m.sha256)",
            "issuedAt=\(m.issuedAt)", "expiresAt=\(m.expiresAt)", ""
        ]
        return Data(lines.joined(separator: "\n").utf8)
    }

    // trustedIssuer must be pinned independently by the application. It must
    // never originate in the sidecar response, be generated on the phone for
    // this purpose, or be substituted with a transport-signing key.
    // Signature: P-256 ECDSA SHA-256, DER-encoded, over declaration(manifest).
    // Only the exact declared, already-timed document is accepted. A changed
    // timing, source or catalogue revision needs its own independent proof.
    static func verifySidecar(selection: Selection, payload: Data, manifest m: Manifest,
                              signature: Data, trustedIssuer: P256.Signing.PublicKey,
                              now: Int) throws -> Self {
        guard hex(m.source, 32), hex(m.revision, 32), hex(m.track, 32), hex(m.sha256, 64),
              m.lang.utf8.count == 2, m.lang.utf8.allSatisfy({ (97...122).contains($0) }),
              m.role == "full" || m.role == "sdh",
              (1...CB2CaptionTransfer.maximumDocument).contains(m.bytes),
              (1...16384).contains(m.cues), payload.count == m.bytes,
              (1...9_007_199_254_740_991).contains(m.issuedAt),
              (1...9_007_199_254_740_991).contains(m.expiresAt) else { throw Failure.format }
        guard m.issuedAt <= now, now < m.expiresAt else { throw Failure.expired }
        guard selection.source == m.source, selection.revision == m.revision,
              selection.track == m.track, selection.lang == m.lang,
              selection.role == m.role else { throw Failure.selection }
        guard (8...72).contains(signature.count),
              let checked = try? P256.Signing.ECDSASignature(derRepresentation: signature),
              trustedIssuer.isValidSignature(checked, for: declaration(m)) else { throw Failure.signature }
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        guard hash == m.sha256 else { throw Failure.digest }
        guard let text = String(data: payload, encoding: .utf8), Data(text.utf8) == payload else {
            throw Failure.document
        }
        do { try CB2CaptionTransfer.validatePlain(text, cues: m.cues) }
        catch { throw Failure.document }
        let receipt = Receipt(source: m.source, revision: m.revision, track: m.track,
                              lang: m.lang, role: m.role, proof: "sidecar", complete: true,
                              cues: m.cues, sha256: m.sha256)
        return Self(selection: selection, receipt: receipt, text: text, expiresAt: m.expiresAt)
    }
}

extension CB2CaptionEvidence {
    // All values are from a previously acquired local catalogue. No decoder,
    // URL initializer or API for promoting a submitted text document.
    struct EmbeddedTrack: Encodable, Sendable {
        let track: String
        let uid, number, ordinal: Int
        let lang, role, label, codec: String
    }
    struct EmbeddedSelection {
        let selection: Selection
        let file, episode: String
        let objectBytes: Int
        let objectSHA256: String
        let catalogue: [EmbeddedTrack]
        let ordinal: Int
        let explicit: Bool
        let originMs: Int
        let expiresAt: Int
    }

    // Only for the immutable object already held by the caller. A miss does
    // NOT authorize a fallback download, lookup, second demux or new LOAD.
    // The issuing owner must use a monotonic gesture identity, not merely
    // compare the current language, URL, human-readable label or index.
    static func verifyEmbedded(selection: Selection, object: Data, proof: EmbeddedSelection,
                               current: @escaping @MainActor () -> Bool) async throws -> Self {
        try Task.checkCancellation()
        guard !observingEmbedded, current(), proof.selection == selection,
              selection.lang == "en", selection.role == "full",
              [selection.source, selection.revision, selection.track, proof.file, proof.episode]
                .allSatisfy({ hex($0, 32) }),
              hex(proof.objectSHA256, 64), proof.originMs == 0,
              (1...33_554_432).contains(proof.objectBytes), object.count == proof.objectBytes,
              (1...256).contains(proof.catalogue.count),
              proof.catalogue.indices.contains(proof.ordinal),
              proof.catalogue[proof.ordinal].track == selection.track else { throw Failure.selection }
        var keys = Set<String>(), ids = Set<Int>(), numbers = Set<Int>()
        for (i,t) in proof.catalogue.enumerated() {
            guard t.ordinal == i, hex(t.track, 32), keys.insert(t.track).inserted,
                  (1...9_007_199_254_740_991).contains(t.uid), ids.insert(t.uid).inserted,
                  (1...9_007_199_254_740_991).contains(t.number), numbers.insert(t.number).inserted,
                  t.lang == "en" || t.lang == "it",
                  ["full", "sdh", "forced"].contains(t.role), t.codec == "S_TEXT/UTF8",
                  t.label.utf8.count <= 512 else { throw Failure.selection }
        }
        let now = Int(Date().timeIntervalSince1970)
        guard proof.expiresAt > now, proof.expiresAt <= now + 86_400 else { throw Failure.expired }
        let grant = EmbeddedValidity(expiresAt: proof.expiresAt, current: current)
        let spec = CB2MemoryVerifier.Spec(catalogue: proof.catalogue, ordinal: proof.ordinal,
                                          explicit: proof.explicit, originMs: proof.originMs)
        let expected = proof.objectSHA256, expiry = proof.expiresAt
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        observingEmbedded = true
        defer { observingEmbedded = false }
        let work = Task.detached(priority: .utility) {
            try CB2MemoryVerifier.observe(snapshot: object, spec: spec, expected: expected,
                                          expiry: expiry, deadline: deadline)
        }
        let result = try await withTaskCancellationHandler(operation: {
            try await work.value
        }, onCancel: { work.cancel() })
        try Task.checkCancellation()
        guard grant.live(), ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.expired }
        let receipt = Receipt(source: selection.source, revision: selection.revision,
                              track: selection.track, lang: selection.lang, role: selection.role,
                              proof: "demux", complete: true, cues: result.cues, sha256: result.sha256)
        var verified = Self(selection: selection, receipt: receipt, text: result.text, expiresAt: expiry)
        verified.validity = grant
        return verified
    }
}

// One worker, one context, one bounded snapshot. Never attached to a web
// view or an account. There is no native range/URL/FFmpeg callback.
// The bundled index is independently pinned. Parsing, hashing and all
// large or potentially blocking work happen outside the main actor.
private enum CB2MemoryVerifier {
    struct Spec: Encodable, Sendable {
        let catalogue: [CB2CaptionEvidence.EmbeddedTrack]
        let ordinal: Int
        let explicit: Bool
        let originMs: Int
    }
    struct Checked: Sendable {
        let text: String
        let cues: Int
        let sha256: String
    }
    private struct Result: Decodable {
        let text: String
        let cues: Int
    }
    private enum Problem: Error { case unsupported, rejected, expired }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func observe(snapshot: Data, spec: Spec, expected: String, expiry: Int,
                        deadline: TimeInterval) throws -> Checked {
        let alive: @convention(block) () -> Bool = {
            !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline &&
                Date().timeIntervalSince1970 < Double(expiry)
        }
        guard alive(), !snapshot.isEmpty, snapshot.count <= 33_554_432 else { throw Problem.expired }
        // Exclude a shared mutable backing store while crossing JS boundaries.
        let frozen = snapshot.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data in Data(bytes) }
        guard digest(frozen) == expected, alive() else { throw Problem.rejected }
        let shape = try JSONEncoder().encode(spec)
        guard shape.count <= 1_048_576, let specJSON = String(data: shape, encoding: .utf8),
              let asset = Bundle.main.url(forResource: "MKVSubtitleExtractor", withExtension: "js"),
              let source = try? Data(contentsOf: asset), source.count < 131_072,
              digest(source) == "483eabc8c7562c98c476bb6144a5d204172f4095654d10cab463fed23f500966",
              let script = String(data: source, encoding: .utf8), let js = JSContext() else {
            throw Problem.unsupported
        }
        // Values are injected as data only, never interpolated into scripts.
        js.setObject(alive, forKeyedSubscript: "cb2Live" as NSString)
        js.setObject(specJSON, forKeyedSubscript: "cb2Spec" as NSString)
        js.setObject(frozen.count, forKeyedSubscript: "cb2Size" as NSString)
        js.evaluateScript(witness)
        guard js.exception == nil, alive() else { throw Problem.rejected }
        js.evaluateScript(script)
        guard js.exception == nil, alive(),
              js.evaluateScript("cb2.begin(cb2Size)")?.toBool() == true else { throw Problem.rejected }
        for start in stride(from: 0, to: frozen.count, by: 65_536) {
            guard alive() else { throw Problem.expired }
            try autoreleasepool {
                let piece = frozen[start..<min(start + 65_536, frozen.count)].base64EncodedString()
                js.setObject(piece, forKeyedSubscript: "cb2Piece" as NSString)
                guard js.evaluateScript("cb2.append(cb2Piece)")?.toBool() == true,
                      js.exception == nil else { throw Problem.rejected }
            }
        }
        // All promises resolve against resident memory. If this JSC runtime
        // does not drain local jobs at script boundaries, fail closed. No
        // main thread semaphore, polling loop, timer or hidden I/O.
        js.evaluateScript("cb2.run(JSON.parse(cb2Spec))")
        guard js.exception == nil, alive(),
              let value = js.objectForKeyedSubscript("cb2Result" as NSString), value.isString,
              let json = value.toString(), !json.isEmpty, json.utf8.count <= 2_097_280,
              let result = try? JSONDecoder().decode(Result.self, from: Data(json.utf8)),
              (1...16_384).contains(result.cues), (1...1_048_576).contains(result.text.utf8.count) else {
            throw Problem.rejected
        }
        let hash = digest(Data(result.text.utf8))
        guard alive() else { throw Problem.expired }
        return Checked(text: result.text, cues: result.cues, sha256: hash)
    }

    private static let witness = #"""
// CB2 immutable acquisition: two readers in a fresh JSContext with no
// native file/HTTP loader. Sole host callback = deadline/cancellation.
(function(global){
'use strict';
const check=(condition,reason='format')=>{if(!condition)throw Error(reason);};
const live=()=>check(global.cb2Live()===true,'expired');
function encode(str){
  check(str.length<=1048576);
  const bytes=new Uint8Array(str.length*3);let i=0;
  for(const s of str){
    const c=s.codePointAt(0);
    check(c<0xd800 || c>0xdfff);
    if(c<128)bytes[i++]=c;
    else if(c<2048){bytes[i++]=192|(c>>6);bytes[i++]=128|(c&63);}
    else if(c<65536){
      bytes[i++]=224|(c>>12);bytes[i++]=128|((c>>6)&63);bytes[i++]=128|(c&63);
    }else{
      bytes[i++]=240|(c>>18);bytes[i++]=128|((c>>12)&63);
      bytes[i++]=128|((c>>6)&63);bytes[i++]=128|(c&63);
    }
  }
  return bytes.subarray(0,i);
}
function decode(bytes){
  if(!bytes)return '';
  if(bytes instanceof ArrayBuffer)bytes=new Uint8Array(bytes);
  check(bytes instanceof Uint8Array && bytes.length<=1048576);
  let str='',i=0;
  const next=()=>{const b=bytes[i++];check(b>=128 && b<192);return b&63;};
  while(i<bytes.length){
    const b=bytes[i++];let c;
    if(b<128)c=b;
    else if(b>=194 && b<224)c=((b&31)<<6)|next();
    else if(b>=224 && b<240){
      c=((b&15)<<12)|(next()<<6)|next();
      check(c>=2048 && (c<0xd800 || c>0xdfff));
    }else{
      check(b>=240 && b<=244);
      c=((b&7)<<18)|(next()<<12)|(next()<<6)|next();
      check(c>=65536 && c<=0x10ffff);
    }
    str+=String.fromCodePoint(c);
  }
  return str;
}
global.TextEncoder=class{encode(s){return encode(s);}};
global.TextDecoder=class{decode(d){return decode(d);}};
const str={decode},enc={encode};
const alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const table=new Int16Array(128).fill(-1);
for(let i=0;i<64;i++)table[alphabet.charCodeAt(i)]=i;
let snapshot,filled=0,sealed=false,calls=0,cost=0;
function begin(length){
  live();
  check(!snapshot && !sealed && Number.isSafeInteger(length) && length>=1 && length<=33554432);
  snapshot=new Uint8Array(length);return true;
}
function append(base64){
  live();check(!sealed && snapshot && typeof base64==='string' && base64.length>0 &&
   base64.length<=87384 && base64.length%4===0);
  const take=i=>{const v=table[base64.charCodeAt(i)];check(v>=0);return v;};
  const pad=base64.endsWith('==')?2:base64.endsWith('=')?1:0;
  const end=filled+base64.length/4*3-pad;
  check(end<=snapshot.length);
  for(let i=0;i<base64.length;i+=4){
    const a=take(i),b=take(i+1),c=i+2<base64.length-pad?take(i+2):0,d=i+3<base64.length-pad?take(i+3):0;
    const value=(a<<18)|(b<<12)|(c<<6)|d;
    snapshot[filled++]=value>>16;
    if(filled<end)snapshot[filled++]=value>>8;
    if(filled<end)snapshot[filled++]=value;
    if(filled===end && pad)check(!(value&(pad===2?65535:255)));
  }
  check(end===filled);return true;
}
// The old reader knows the static identifier 'cb2-memory', nothing else.
// Every read returns bytes of that very same snapshot. No URL dispatch.
global.fetch=async (id,opt)=>{
  live();check(snapshot && sealed && id==='cb2-memory' && ++calls<=2048,'range');
  const m=/^bytes=(\d+)-(\d+)$/.exec(opt.headers.Range);
  check(m,'range');
  const a=Number(m[1]),z=Number(m[2]),n=snapshot.length;
  check(Number.isSafeInteger(a) && Number.isSafeInteger(z) &&
        a>=0 && a<n && z>=a && z-a<1048576,'range');
  const stop=Math.min(n,z+1);
  check((cost+=stop-a)<=8388608,'range');
  const copy=snapshot.slice(a,stop);
  return {status:206,headers:{get:()=> 'bytes '+a+'-'+(stop-1)+'/'+n},arrayBuffer:async()=>copy.buffer};
};
const crcTable=Uint32Array.from({length:256},(_,i)=>{
  let v=i;
  for(let n=0;n<8;n++)v=(v>>>1)^(v&1?0xedb88320:0);
  return v>>>0;
});
function crc32(bytes){
  let x=0xffffffff;
  for(let i=0;i<bytes.length;i++){
    if((i&65535)===0)live();
    x=(x>>>8)^crcTable[(x^bytes[i])&255];
  }
  return (x^0xffffffff)>>>0;
}
// Validate bounds before consuming the body; unknown sizes cannot prove EOF.
function vint(d,pos,end,isID=false){
  check(pos<end && d[pos]!==0);
  let length=1,bit=128;
  while(!(d[pos]&bit)){length++;bit>>>=1;}
  check(length<=(isID?4:8) && pos+length<=end);
  let value=isID?d[pos]:(d[pos]&(bit-1));
  let unknown=!isID && value===bit-1;
  for(let i=1;i<length;i++){
    const b=d[pos+i]; unknown=unknown && b===255;
    value=value*256+b;
  }
  check(!unknown,'unknown-size');check(Number.isSafeInteger(value));
  return {value,next:pos+length};
}
function* sequence(d,{start=0,end=d.length}={}){
  for(let i=start;i<end;){
    const t=vint(d,i,end,true);
    const n=vint(d,t.next,end);
    check(n.value<=end-n.next,'truncated');
    const e={id:t.value,start:n.next,end:n.next+n.value,header:i};
    yield e;i=e.end;
  }
}
function fields(d,e,max=256){
  const values=[];
  for(const field of sequence(d,e)){
    check(values.length<max,'limit');values.push(field);
  }
  return values;
}
function one(values,id,required=true){
  const list=values.filter(x=>x.id===id);
  check(list.length<=1 && (!required || list.length===1));
  return list[0];
}
function uint(d,e,fallback=null){
  if(e===undefined)return fallback;
  check(e.end-e.start>0 && e.end-e.start<=8);let n=0;
  for(let i=e.start;i<e.end;i++)n=n*256+d[i];
  check(Number.isSafeInteger(n));return n;
}
function text(d,e,max=8192){
  check(e && e.end>e.start && e.end-e.start<=max,'limit');
  try{return str.decode(d.subarray(e.start,e.end));}
  catch{check(false,'encoding');}
}
function verifyCRC(d,e){
  const first=sequence(d,e).next().value;
  if(!first || first.id!==0xbf)return 'absent';
  check(first.end-first.start===4,'crc');
  const expected=new DataView(d.buffer,d.byteOffset+first.start,4).getUint32(0,true);
  check(expected===crc32(d.subarray(first.end,e.end)),'crc');
  return 'present';
}
function parseFinite(d){
  check(d instanceof Uint8Array && d.length>0 && d.length<=32*1024*1024,'limit');
  const [header,segment]=fields(d,undefined,2);
  check(header?.id===0x1a45dfa3 && segment?.id===0x18538067);
  check(text(d,one(fields(d,header),0x4282),16)==='matroska');
  return segment;
}
function stamp(t){
  const pad=(v,n=2)=>String(v).padStart(n,'0');
  return (t<3600000?'':pad(Math.floor(t/3600000))+':')+
    pad(Math.floor(t/60000)%60)+':'+pad(Math.floor(t/1000)%60)+'.'+pad(t%1000,3);
}
// Trust neither CuePoint timestamps nor a declared aggregate to stand
// in for the selected blocks. Accept only the explicit supported subset.
function catalogue(d,tracks,spec){
  verifyCRC(d,tracks);
  const numbers=new Set(),uids=new Set(),av=new Set(),selectedRows=[];
  let english=0;
  check(Array.isArray(spec.catalogue) && spec.catalogue.length>=1 && spec.catalogue.length<=256 &&
    Number.isInteger(spec.ordinal) && spec.ordinal>=0 && spec.ordinal<spec.catalogue.length);
  for(const entry of fields(d,tracks,514)){
    if(entry.id!==0xae)continue;
    const c=fields(d,entry);
    const number=uint(d,one(c,0xd7)),uid=uint(d,one(c,0x73c5)),kind=uint(d,one(c,0x83));
    check(number>0 && uid>0 && !numbers.has(number) && !uids.has(uid),'duplicate');
    numbers.add(number);uids.add(uid);
    check(!c.some(x=>[0x6d80,0x23314f,0x537f,0x56aa,0x56bb].includes(x.id)),'encoding');
    if(kind===1||kind===2){av.add(number);continue;}
    check(kind===17 && !one(c,0x22b59d,false),'track');
    const forced=uint(d,one(c,0x55aa,false),0),sdh=uint(d,one(c,0x55ab,false),0);
    check(uint(d,one(c,0xb9,false),1)===1 && [0,1].includes(forced) && [0,1].includes(sdh) && !(forced && sdh),'flags');
    const language=text(d,one(c,0x22b59c),8),codec=text(d,one(c,0x86),32);
    check(codec==='S_TEXT/UTF8' && (language==='eng'||language==='ita'),'track');
    const title=one(c,0x536e,false);
    const label=title?text(d,title,512):'';
    const ordinal=selectedRows.length;
    const wanted=spec.catalogue[ordinal];
    const role=forced?'forced':sdh?'sdh':'full',lang=language==='eng'?'en':'it';
    check(wanted && wanted.ordinal===ordinal && wanted.uid===uid && wanted.number===number &&
      wanted.label===label && wanted.codec===codec && wanted.lang===lang && wanted.role===role,'catalogue');
    if(lang==='en' && role==='full'){
      // Avoid relabeling "songs", forced-only or commentary as ordinary
      // subtitles. Unrecognized or qualified labels fail closed here.
      check(/^(?:(?:en|eng|english)(?: full| subtitles| full subtitles)?|full|full subtitles)?$/i.test(label.trim()),'role');
      ++english;
    }
    selectedRows.push({uid,number,lang,role});
  }
  const picked=selectedRows[spec.ordinal];
  check(selectedRows.length===spec.catalogue.length && picked.lang==='en' &&
    picked.role==='full' && (spec.explicit===true || english===1) && av.size>0,'selection');
  return {picked,av,numbers};
}
function observe(d,spec){
  const seg=parseFinite(d);
  let picked,av,numbers,info=false,clusters=0,totalBytes=8,last=-1,previousCluster=-1,origin=Infinity;
  let declaredDuration=0,cues=false,blocks=0,matching=0;
  const parts=['WEBVTT\n\n'];
  for(const item of sequence(d,seg)){
    live();
    if(item.id===0x1549a966){
      check(!info && !clusters);
      info=true;verifyCRC(d,item);
      const c=fields(d,item);
      check(uint(d,one(c,0x2ad7b1,false),1000000)===1000000,'scale');
      const el=one(c,0x4489);
      const n=el.end-el.start;
      check(n===4 || n===8,'duration');
      const view=new DataView(d.buffer,d.byteOffset+el.start,n);
      declaredDuration=n===4?view.getFloat32(0,false):view.getFloat64(0,false);
      check(Number.isFinite(declaredDuration) && declaredDuration>0 && declaredDuration<=172800000);
    }else if(item.id===0x1654ae6b){
      check(!picked && !clusters);
      ({picked,av,numbers}=catalogue(d,item,spec));
    }else if(item.id===0x1c53bb6b){
      check(!cues,'index');cues=true;verifyCRC(d,item);
    }else if(item.id===0x1f43b675){
      check(info && picked && ++clusters<=65536,'cluster');
      verifyCRC(d,item);
      let stampMs,entries=0;
      for(const entry of sequence(d,item)){
        check(++entries<=65536,'cluster');
        if(entry.id===0xe7){
          check(stampMs===undefined);stampMs=uint(d,entry);
          check(stampMs>=previousCluster && stampMs<=declaredDuration);
          previousCluster=stampMs;
        }else if(entry.id===0xa3 || entry.id===0xa0){
          if((++blocks&255)===0)live();
          check(stampMs!==undefined && blocks<=1048576,'cluster');
          const group=entry.id===0xa0?fields(d,entry,32):null;
          const block=group?one(group,0xa1):entry;
          const nr=vint(d,block.start,block.end);
          check(numbers.has(nr.value) && nr.next+3<block.end,'block');
          const start=stampMs+new DataView(d.buffer,d.byteOffset+nr.next,2).getInt16(0,false);
          if(av.has(nr.value))origin=Math.min(origin,start);
          if(nr.value!==picked.number)continue;
          check(group && d[nr.next+2]===0,'block');
          check(group.every(x=>[0xa1,0x9b,0xbf].includes(x.id)),'encoding');
          const dur=uint(d,one(group,0x9b));
          check(start>=0 && start>=last && dur>0 && start+dur<=declaredDuration,'pts');
          last=start;
          const value=text(d,{start:nr.next+3,end:block.end},8192);
          check(value.trim() && !value.includes('\n\n') && !/[<\r\u0000]/.test(value) && !value.includes('-->'),'payload');
          const row=(matching?'\n':'')+stamp(start)+' --> '+stamp(start+dur)+'\n'+value+'\n';
          totalBytes+=encode(row).length;
          check(++matching<=16384 && totalBytes<=1048576,'coverage');
          parts.push(row);
        }else check([0xa7,0xab,0xbf,0xec].includes(entry.id),'cluster');
      }
    }else check([0x114d9b74,0x1254c367,0xbf,0xec].includes(item.id),'segment');
  }
  check(cues && origin===0 && spec.originMs===0 && matching>0,'origin');
  return {document:parts.join(''),matching};
}
function ms(s){
  const m=/^(?:(\d{2}):)?([0-5]\d):([0-5]\d)\.(\d{3})$/.exec(s);
  check(m,'timestamps');
  const t=((Number(m[1]||0)*60+Number(m[2]))*60+Number(m[3]))*1000+Number(m[4]);
  check(t<=172800000,'timestamps');return t;
}
function timeline(text){
  check(typeof text==='string' && text.length>0 && text.length<=1048576 &&
    enc.encode(text).length<=1048576 && text.startsWith('WEBVTT\n\n'),'document');
  const lines=[];let active=[];
  let previous=-1,position=8;
  while(position<text.length){
    while(text[position]==='\n')position++;
    if(position===text.length)break;
    const eol=text.indexOf('\n',position);
    check(eol>position && eol-position<=29,'timestamps');
    const pair=text.slice(position,eol).split(' --> ');
    check(pair.length===2,'timestamps');
    const start=ms(pair[0]),end=ms(pair[1]);
    check(start>=previous && end>start,'timestamps');previous=start;
    let stop=text.indexOf('\n\n',eol);
    const next=stop===-1?text.length:stop+2;
    if(stop===-1)stop=text.length-(text.endsWith('\n')?1:0);
    const value=text.slice(eol+1,stop);
    check(value.trim() && !value.includes('-->') && !/[<\r\u0000]/.test(value) &&
      enc.encode(value).length<=8192 && lines.length<16384,'document');
    check(!/[\u0000-\u0008\u000b-\u001f\u007f\uFEFF\uFFFD]/.test(value) &&
      !/(?:[a-z][a-z0-9+.-]{0,20}:\/\/|(?:bearer|basic)\s+[a-z0-9+/_.-]{12,}|[?&](?:access_token|token|key|auth)=)/i.test(value),'document');
    const plain=value.replace(/&(lt|gt|amp|nbsp);/g,(_,name)=>({lt:'<',gt:'>',amp:'&',nbsp:' '})[name]);
    check(/[^\s\u00ad\u061c\u180e\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufe00-\ufe0f]/u.test(plain),'document');
    active=active.filter(row=>row.end>start);
    const size=encode(value).length;
    check(active.length<8&&active.reduce((n,r)=>n+1+r.size,size)<=16384&&
      !active.some(r=>r.start===start&&r.end===end&&r.plain===plain),'document');
    active.push({start,end,plain,size});
    if((lines.length&255)===0)live();
    lines.push([start,end,value]);position=next;
  }
  check(lines.length>0,'document');return lines;
}
async function verify(spec){
  live();check(!sealed && snapshot && filled===snapshot.length,'snapshot');
  sealed=true;
  const observed=observe(snapshot,spec);
  live();
  const sparse=await global.CastMKV.indexedText('cb2-memory',spec.ordinal,'en','vtt');
  live();
  check(sparse && Number.isSafeInteger(sparse.frames) && sparse.frames===observed.matching,'count');
  const a=timeline(observed.document),b=timeline(sparse.text);
  check(a.length===b.length && a.length===observed.matching,'count');
  for(let i=0;i<a.length;i++){
    check(a[i][0]===b[i][0] && a[i][1]===b[i][1],'time');
    check(a[i][2]===b[i][2],'text');
  }
  live();
  return {text:observed.document,cues:observed.matching};
}
function run(spec){
  check(!sealed);
  verify(spec).then(result=>{
    snapshot=null;global.cb2Result=JSON.stringify(result);
  },()=>{snapshot=null;global.cb2Result='';});
}
global.cb2=Object.freeze({begin,append,run});
})(globalThis);
"""#
}
extension CB2CaptionEvidence {
    enum TextIntent: Equatable { case requiredEnglish, explicitOff, previewWithoutText }
    enum TextState: Equatable { case waitingEnglish, verifiedEnglish, explicitOff, previewWithoutText }
    @MainActor struct TextAdmission {
        let state: TextState
        let proof: CB2CaptionEvidence?
        fileprivate init(_ state: TextState, _ proof: CB2CaptionEvidence? = nil) {
            self.state = state; self.proof = proof
        }
        // Local completeness only. Caller fences source/intent and receiver commitment.
        func permitsOpening(now: Int) -> Bool {
            guard now > 0 else { return false }
            switch state {
            case .waitingEnglish: return false
            case .verifiedEnglish: return (proof?.expiresAt ?? 0) > now
            case .explicitOff, .previewWithoutText: return proof == nil
            }
        }
    }
    private static func validEnglishChoice(_ selection: Selection) -> Bool {
        selection.lang == "en" && selection.role == "full" &&
            [selection.source, selection.revision, selection.track].allSatisfy { hex($0, 32) }
    }
    func checkEnglish(_ expected: Selection, now: Int) throws {
        guard Self.validEnglishChoice(expected), selection == expected,
              receipt.source == expected.source, receipt.revision == expected.revision,
              receipt.track == expected.track, receipt.lang == "en", receipt.role == "full",
              ["sidecar", "demux"].contains(receipt.proof), receipt.complete,
              (1...16384).contains(receipt.cues), Self.hex(receipt.sha256, 64)
        else { throw Failure.selection }
        guard now > 0, expiresAt > now else { throw Failure.expired }
    }
    @MainActor static func textGate(_ intent: TextIntent, expected: Selection?,
                                    proof: CB2CaptionEvidence?, now: Int) throws -> TextAdmission {
        guard now > 0 else { throw Failure.expired }
        switch intent {
        case .explicitOff, .previewWithoutText:
            guard expected == nil, proof == nil else { throw Failure.selection }
            return TextAdmission(intent == .explicitOff ? .explicitOff : .previewWithoutText)
        case .requiredEnglish:
            if let expected, !validEnglishChoice(expected) { throw Failure.selection }
            guard let proof else { return TextAdmission(.waitingEnglish) }
            guard let expected else { throw Failure.selection }
            try proof.checkEnglish(expected, now: now)
            return TextAdmission(.verifiedEnglish, proof)
        }
    }
}
#endif
