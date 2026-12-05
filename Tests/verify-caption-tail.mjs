import fs from 'node:fs';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
const root = process.argv[2];
const report = JSON.parse(fs.readFileSync(path.join(root, 'caption-tail-trials.json')));
const checks = report.map((row, i) => {
  const file = path.join(root, `text-overlay-streaming-tail-trial-${i}.mp4`);
  if (!fs.existsSync(file)) return {...row, verified: false, issue: 'missing media'};
  const raw = fs.readFileSync(file);
  let offset = 0, fragments = 0, truncation;
  while (offset + 8 <= raw.length) {
    const short = raw.readUInt32BE(offset);
    const type = raw.toString('ascii', offset + 4, offset + 8);
    if (short === 1 && offset + 16 > raw.length) { truncation = 'extended header'; break; }
    const size = short === 1 ? Number(raw.readBigUInt64BE(offset + 8)) : short || raw.length - offset;
    if (size < (short === 1 ? 16 : 8) || size > raw.length - offset) {
      truncation = {type, offset, expectedBytes: size, actualBytes: raw.length - offset};
      break;
    }
    if (type === 'mdat') fragments++;
    offset += size;
  }
  if (!truncation && offset !== raw.length) truncation = 'incomplete header';
  const ff = spawnSync('ffprobe', ['-v', 'error', '-select_streams', 'v:0', '-show_entries',
    'stream=nb_read_frames', '-count_frames', '-of', 'json', file], {encoding: 'utf8'});
  const frames = Number(JSON.parse(ff.stdout || '{}').streams?.[0]?.nb_read_frames ?? 0);
  return {...row, fragments, truncation, frames,
    verified: row.passed === true && !truncation && fragments > 0 && ff.status === 0 && !ff.stderr && frames >= 238};
});
const out = {passed: checks.length === 8 && checks.every(x => x.verified), checks};
fs.writeFileSync(path.join(root, 'caption-tail-independent.json'), JSON.stringify(out, null, 2));
console.log(JSON.stringify(out));
if (!out.passed) process.exitCode = 1;
