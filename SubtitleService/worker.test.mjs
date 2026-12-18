import {test} from 'node:test';
import assert from 'node:assert/strict';
import worker from './worker.mjs';
const token='test-only-token';
function env(){const rows=new Map();return {UPLOAD_TOKEN:token,DB:{prepare(sql){let args;return {bind(...v){args=v;return this;},async run(){if(sql.startsWith('DELETE')){for(const [id,row] of rows)if(row.expires<=args[0])rows.delete(id);return {meta:{changes:0}};}if(rows.size>=100)return {meta:{changes:0}};rows.set(args[0],{text:args[1],expires:args[2]});return {meta:{changes:1}};},async first(){const row=rows.get(args[0]);return row&&row.expires>args[1]?row:null;}};}}};}
const post=(body,key=token)=>new Request('https://test.example/subtitles',{method:'POST',headers:{'Content-Type':'text/vtt',Authorization:'Bearer '+key},body});
test('authenticated upload, anonymous CORS retrieval, unpredictable URL and missing ID',async()=>{const e=env(),vtt='WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello\n';const r=await worker.fetch(post(vtt),e);assert.equal(r.status,201);const data=await r.json();assert.match(data.url,/\/vtt\/[a-f0-9]{64}\.vtt$/);assert.ok(data.expires>Date.now()/1000);const get=await worker.fetch(new Request(data.url),e);assert.equal(await get.text(),vtt);assert.equal(get.headers.get('Access-Control-Allow-Origin'),'*');assert.equal((await worker.fetch(new Request(data.url.replace(/(\/vtt\/)([a-f0-9])/,(_,prefix,first)=>prefix+(first==='a'?'b':'a'))),e)).status,404);});
test('rejects unauthorized, invalid and oversized uploads',async()=>{const e=env();assert.equal((await worker.fetch(post('WEBVTT\n','wrong'),e)).status,401);assert.equal((await worker.fetch(post('not captions'),e)).status,400);assert.equal((await worker.fetch(post('x'.repeat(1000001)),e)).status,413);});
test('expired captions cannot be fetched',async()=>{const e=env();const r=await worker.fetch(post('WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello\n'),e);const {url}=await r.json();const original=Date.now;try{Date.now=()=>original()+86401000;assert.equal((await worker.fetch(new Request(url),e)).status,404);}finally{Date.now=original;}});
test('invalid UTF-8 is rejected without throwing, CRLF captions are readable',async()=>{
  const e=env();
  const invalid=await worker.fetch(post(new Uint8Array([0xff])),e);
  assert.equal(invalid.status,400);
  assert.deepEqual(await invalid.json(),{error:'INVALID_VTT'});
  const data='WEBVTT\r\n\r\n00:00:00.000 --> 00:00:01.000\r\nA\r\n';
  const uploaded=await worker.fetch(post(data),e);
  assert.equal(uploaded.status,201);
  const {url}=await uploaded.json();
  assert.equal(await (await worker.fetch(new Request(url),e)).text(),data);
});
