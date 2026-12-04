import assert from 'node:assert/strict';
import {execFile, spawn} from 'node:child_process';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {pathToFileURL} from 'node:url';
import {promisify} from 'node:util';

const exec = promisify(execFile);
const ffmpeg = process.env.FFMPEG_PATH || 'ffmpeg';
const ffprobe = process.env.FFPROBE_PATH || 'ffprobe';
const fixture = [
  ['00:00:00,500', '00:00:01,600', 'EARLY'],
  ['00:00:02,800', '00:00:04,200', 'CROSSING'],
  ['00:00:09,000', '00:00:10,300', 'LATE'],
];

function seconds(time) {
  return time.split(':').reduce((value, part) => value * 60 + Number(part), 0);
}

function completedCues(document, finished) {
  // FFmpeg terminates each flushed packet with a newline. The second newline
  // delimiting the cue arrives with the next packet, which may be far away.
  const blocks = document.split('\n\n');
  if (!finished && !document.endsWith('\n')) blocks.pop();
  return blocks.slice(1).map(block => block.trimEnd()).filter(Boolean).map(block => {
    const match = /^(\S+) --> (\S+)[^\n]*\n/.exec(block);
    assert.ok(match, 'FFmpeg returned an invalid WebVTT cue');
    return {start: seconds(match[1]), end: seconds(match[2]), block};
  });
}

function videoSegments(playlist) {
  let start = 0;
  return Array.from(playlist.matchAll(/^#EXTINF:([\d.]+),.*\n[\w.-]+$/gm), ([, duration]) => {
    const end = start + Number(duration);
    const segment = {start, end, duration};
    start = end;
    return segment;
  });
}

function overlaps(cue, segment) {
  return cue.start < segment.end && cue.end > segment.start;
}

async function checkColdSeek(directory, input) {
  await fs.mkdir(directory);
  const seek = 7.25;
  const output = "[select='v,a':f=hls:hls_time=1:hls_segment_type=fmp4:hls_playlist_type=event]video.m3u8" +
    '|[select=s:f=webvtt:flush_packets=1]captions.vtt';
  await exec(ffmpeg, ['-v', 'error', '-ss', String(seek), '-noaccurate_seek', '-copyts', '-i', input,
    '-map', '0:v:0', '-map', '0:a:0', '-map', '0:s:0', '-c:v', 'copy', '-c:a', 'copy', '-c:s', 'webvtt',
    '-avoid_negative_ts', 'disabled', '-f', 'tee', output], {cwd: directory, timeout: 8000});
  const {stdout} = await exec(ffprobe, ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=start_time', '-of', 'json', 'video.m3u8'],
    {cwd: directory, timeout: 8000});
  const origin = Number(JSON.parse(stdout).streams[0].start_time);
  assert.ok(origin <= seek && origin > seek - 1.1, 'Keep the keyframe before the seek, with its original timestamp');
  const cues = completedCues(await fs.readFile(path.join(directory, 'captions.vtt'), 'utf8'), true);
  assert.equal(cues.length, 1);
  assert.match(cues[0].block, /LATE/);
  assert.ok(Math.abs(cues[0].start - 9) < 0.06, 'Cold seek must retain the subtitle clock from the source');
  console.log(JSON.stringify({coldSeek: seek, videoOrigin: origin, subtitleTime: cues[0].start}));
}

async function checkTrack(directory, input, ordinal, browser, hlsScript, splitByTime = false) {
  await fs.mkdir(directory);
  const mediaURL = 'video.m3u8';
  const subtitleURL = 'subtitles.m3u8';
  const flags = splitByTime ? 'temp_file+split_by_time' : 'temp_file';
  const target = `[select='v,a':f=hls:hls_time=1:hls_segment_type=fmp4:hls_playlist_type=event:hls_flags=${flags}]video.m3u8` +
    '|[select=s:f=webvtt:flush_packets=1]captions.vtt';
  const args = ['-v', 'error', '-re', '-i', input, '-map', '0:v:0', '-map', '0:a:0', '-map', `0:s:${ordinal}`,
    '-c:v', 'copy', '-c:a', 'copy', '-c:s', 'webvtt', '-max_interleave_delta', '250000', '-flush_packets', '1', '-f', 'tee', target];
  const master = '#EXTM3U\n#EXT-X-VERSION:7\n' +
    `#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",AUTOSELECT=YES,DEFAULT=YES,URI="${subtitleURL}"\n` +
    `#EXT-X-STREAM-INF:BANDWIDTH=2000000,SUBTITLES="subs"\n${mediaURL}\n`;
  const writes = new Map();
  const published = [];
  let exit;
  let firstMs;
  let firstBeforeLate;
  let castBufferMs;
  let stderr = '';
  let page;
  let earlyPlayback;
  let producer;
  let producerDone;

  const server = http.createServer(async (request, response) => {
    const name = request.url?.slice(1) ?? '';
    if (!/^(?:master|video|subtitles)\.m3u8$|^(?:init\.mp4|video\d+\.m4s|cue\d+\.vtt)$/.test(name)) {
      response.writeHead(404).end();
      return;
    }
    try {
      const body = await fs.readFile(path.join(directory, name));
      const type = name.endsWith('.m3u8') ? 'application/vnd.apple.mpegurl' : name.endsWith('.vtt') ? 'text/vtt' : 'video/mp4';
      response.writeHead(200, {'Content-Type': type, 'Access-Control-Allow-Origin': '*', 'Cache-Control': 'no-store'}).end(body);
    } catch (error) {
      response.writeHead(error.code === 'ENOENT' ? 404 : 500).end();
    }
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}/`;
  async function write(name, value) {
    if (writes.get(name) === value) return;
    const destination = path.join(directory, name);
    await fs.writeFile(destination + '.tmp', value);
    await fs.rename(destination + '.tmp', destination);
    writes.set(name, value);
  }

  async function read(name) {
    try { return await fs.readFile(path.join(directory, name), 'utf8'); }
    catch (error) { if (error.code !== 'ENOENT') throw error; return ''; }
  }

  try {
    if (browser) {
      page = await browser.newPage();
      await page.route(base + 'browser-test', route => route.fulfill({contentType: 'text/html', body: '<video muted></video>'}));
      await page.goto(base + 'browser-test');
      await page.addScriptTag({path: hlsScript});
    }
    const clock = performance.now();
    producer = spawn(ffmpeg, args, {cwd: directory, stdio: ['ignore', 'ignore', 'pipe']});
    producer.stderr.setEncoding('utf8').on('data', chunk => { stderr += chunk; });
    producer.once('error', error => { exit = {error}; });
    producerDone = new Promise(resolve => producer.once('close', (code, signal) => {
      exit ??= {code, signal};
      resolve();
    }));
    while (true) {
      assert.ok(performance.now() - clock < 25_000, 'HLS producer timed out');
      if (exit?.error) throw exit.error;
      if (exit) assert.equal(exit.code, 0, stderr || exit.signal);
      const video = await read(mediaURL);
      const journal = await read('captions.vtt');
      const segments = videoSegments(video);
      const cues = completedCues(journal, Boolean(exit));
      // One completed video segment is held back while the tee muxer drains
      // interleaved subtitle packets. Detect changes to already published cues.
      const ready = exit ? segments.length : Math.max(0, segments.length - 1);
      for (let index = 0; index < ready; index++) {
        const segment = segments[index];
        const content = cues.filter(cue => overlaps(cue, segment)).map(cue => cue.block).join('\n\n');
        if (index < published.length) {
          assert.equal(published[index], content, 'A subtitle arrived after its segment was published');
          continue;
        }
        published.push(content);
        await write(`cue${index}.vtt`, `WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0\n\n${content}\n\n`);
      }
      if (published.length) {
        const targetDuration = /^#EXT-X-TARGETDURATION:(\d+)$/m.exec(video)?.[1];
        assert.ok(targetDuration);
        const lines = segments.slice(0, published.length).map((segment, index) => `#EXTINF:${segment.duration},\ncue${index}.vtt`);
        await write(subtitleURL, `#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:${targetDuration}\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXT-X-MEDIA-SEQUENCE:0\n${lines.join('\n')}\n${exit ? '#EXT-X-ENDLIST\n' : ''}`);
        await write('master.m3u8', master);
        // Google Cast leaves three target durations behind the live edge.
        // Measure when there is already a usable window without an ENDLIST.
        if (castBufferMs === undefined && !exit && segments.at(-1).end >= 4 * Number(targetDuration)) {
          castBufferMs = Math.round(performance.now() - clock);
        }
        if (firstMs === undefined && published[0].includes('EARLY')) {
          firstMs = performance.now() - clock;
          firstBeforeLate = !journal.includes('LATE') && !exit;
          const response = await fetch(base + 'cue0.vtt');
          assert.equal(response.status, 200);
          assert.match(await response.text(), /EARLY/);
          if (page) {
            await page.evaluate(url => {
              const video = document.querySelector('video');
              const hls = new Hls({startPosition: 0});
              hls.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, () => { hls.subtitleTrack = 0; });
              hls.on(Hls.Events.MANIFEST_PARSED, () => { video.play().catch(() => {}); });
              hls.attachMedia(video);
              hls.loadSource(url);
            }, base + 'master.m3u8');
            earlyPlayback = page.waitForFunction(() => Array.from(document.querySelector('video').textTracks)
              .some(track => Array.from(track.activeCues ?? []).some(cue => cue.text.includes('EARLY'))), null, {timeout: 8000})
              .then(() => exit ? null : Math.round(performance.now() - clock), () => null);
          }
        }
      }
      if (exit) break;
      await delay(50);
    }

    assert.ok(firstBeforeLate, 'First subtitle must be available before the final dialogue block and EOF');
    assert.ok(firstMs < 4500, `First subtitle segment took ${Math.round(firstMs)} ms`);
    assert.ok(castBufferMs && castBufferMs < 7000, 'Initial seekable window must be ready while the source is being read');
    assert.ok(published[2].includes('CROSSING') && published[3].includes('CROSSING') && published[4].includes('CROSSING'));
    assert.equal(published[6], '', 'Silent segments must be served as empty WebVTT');
    const later = await fetch(base + 'cue9.vtt');
    assert.equal(later.status, 200);
    assert.match(await later.text(), /00:09\.\d{3} --> 00:10\.\d{3}\nLATE/);

    const {stdout} = await exec(ffprobe, ['-v', 'error', '-show_entries', 'stream=codec_name', '-of', 'json', base + 'master.m3u8'], {timeout: 8000});
    const output = JSON.parse(stdout).streams.map(stream => stream.codec_name);
    assert.ok(output.includes('h264') && output.includes('aac'));
    const report = {firstSegmentMs: Math.round(firstMs), castBufferMs, segmentCount: published.length};
    if (page) {
      const firstCueMs = await earlyPlayback;
      assert.ok(firstCueMs, 'Browser must render the first cue while FFmpeg is still running');
      async function seek(time) {
        await page.evaluate(target => {
          const video = document.querySelector('video');
          video.pause();
          video.currentTime = target;
        }, time);
        await page.waitForFunction(target => {
          const video = document.querySelector('video');
          return !video.seeking && Math.abs(video.currentTime - target) < 0.05;
        }, time, {timeout: 8000});
      }
      await seek(0.9);
      await seek(9.5);
      await page.waitForFunction(() => Array.from(document.querySelector('video').textTracks)
        .some(track => Array.from(track.activeCues ?? []).some(cue => cue.text.includes('LATE'))), null, {timeout: 8000});
      report.firstBrowserCueMs = firstCueMs;
      report.browserCueAfterSeek = true;
    }
    return report;
  } finally {
    if (exit === undefined) producer?.kill();
    await producerDone;
    await page?.close();
    await new Promise(resolve => server.close(resolve));
  }
}

const directory = await fs.mkdtemp(path.join(os.tmpdir(), 'cast-progressive-hls-'));
let browser;
try {
  const browserModules = process.env.CAST_HLS_BROWSER_MODULES;
  let hlsScript;
  if (browserModules) {
    const {chromium} = await import(pathToFileURL(path.resolve(browserModules, 'playwright-core/index.mjs')));
    hlsScript = path.resolve(browserModules, 'hls.js/dist/hls.min.js');
    browser = await chromium.launch({executablePath: process.env.CHROMIUM_PATH || '/usr/bin/chromium'});
  }
  const captions = path.join(directory, 'fixture.srt');
  const source = path.join(directory, 'fixture.mkv');
  const longGOP = path.join(directory, 'long-gop.mkv');
  await fs.writeFile(captions, fixture.map(([start, end, text], index) => `${index + 1}\n${start} --> ${end}\n${text}\n`).join('\n'));
  await exec(ffmpeg, ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=24:duration=12', '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=12',
    '-i', captions, '-map', '0:v', '-map', '1:a', '-map', '2:s', '-map', '2:s', '-c:v', 'libx264', '-preset', 'ultrafast', '-threads:v', '2',
    '-g', '24', '-keyint_min', '24', '-sc_threshold', '0', '-bf', '2', '-c:a', 'aac', '-c:s:0', 'ass', '-c:s:1', 'srt', source], {timeout: 12000});
  const {stdout: probe} = await exec(ffprobe, ['-v', 'error', '-select_streams', 's', '-show_entries', 'stream=codec_name:stream_tags=NUMBER_OF_FRAMES', '-of', 'json', source], {timeout: 8000});
  const tracks = JSON.parse(probe).streams;
  assert.deepEqual(tracks.map(track => track.codec_name), ['ass', 'subrip']);
  assert.ok(tracks.every(track => track.tags?.NUMBER_OF_FRAMES === undefined));
  await exec(ffmpeg, ['-v', 'error', '-i', source, '-map', '0', '-c', 'copy', '-c:v', 'libx264', '-preset', 'ultrafast',
    '-threads:v', '2', '-g', '120', '-keyint_min', '120', '-sc_threshold', '0', '-bf', '2', longGOP], {timeout: 12000});
  const jobs = await Promise.allSettled([
    checkTrack(path.join(directory, 'ass'), source, 0, browser, hlsScript),
    checkTrack(path.join(directory, 'srt'), source, 1, browser, hlsScript),
    checkTrack(path.join(directory, 'ass-long-gop'), longGOP, 0, browser, hlsScript, true),
  ]);
  const labels = ['ass', 'srt', 'ass-long-gop'];
  for (const [index, result] of jobs.entries()) {
    if (result.status === 'rejected') throw result.reason;
    console.log(JSON.stringify({case: labels[index], ...result.value}));
  }
  await checkColdSeek(path.join(directory, 'cold-seek'), source);
} finally {
  await browser?.close();
  await fs.rm(directory, {recursive: true, force: true});
}
