import test from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {mkdtempSync, writeFileSync, rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'

test('Main10 UHD copy preserves frames and separates embedded text', () => {
  const cwd = mkdtempSync(join(tmpdir(), 'cast-uhd-'))
  const run = (tool, args) => execFileSync(tool, ['-v','error',...args], {cwd, encoding:'utf8'})
  const ff = (...args) => run(process.env.FFMPEG || 'ffmpeg', args)
  const streams = file => JSON.parse(run(process.env.FFPROBE || 'ffprobe',
    ['-show_streams','-of','json',file])).streams
  const frames = file => ff('-threads','2','-i',file,'-map','0:v','-vsync','0','-threads','2',
    '-f','framemd5','-').split(/\r?\n/).filter(s => /^0,/.test(s)).map(s => s.split(',').at(-1).trim())
  try {
    const labels = ['prima','seconda']
    labels.forEach((s,i) => writeFileSync(join(cwd,i+'.srt'),'1\n00:00:00,500 --> 00:00:01,500\n'+s+'\n\n'))
    ff('-f','lavfi','-i','testsrc2=size=3840x1604:rate=24000/1001:duration=2',
      '-f','lavfi','-i','sine=duration=2','-i','0.srt','-i','1.srt',
      '-map','0:v','-map','1:a','-map','2:s','-map','3:s','-c:s','srt',
      '-c:v','libx265','-pix_fmt','yuv420p10le','-preset','ultrafast','-crf','16',
      '-x265-params','pools=2:frame-threads=2:log-level=error','-g','24','-ac','6','-c:a','aac','source.mkv')
    ff('-i','source.mkv','-map','0:v','-map','0:a','-c:v','copy','-tag:v','hvc1',
      '-c:a','aac','-ac','2','-movflags','frag_keyframe+empty_moov+default_base_moof','copy.mp4')
    const [v,a] = streams('copy.mp4')
    assert.deepEqual([v.width,v.height,v.pix_fmt,v.codec_tag_string,a.channels,streams('source.mkv')[1].channels],
      [3840,1604,'yuv420p10le','hvc1',2,6])
    const original = frames('source.mkv')
    assert.equal(original.length,48)
    assert.deepEqual(frames('copy.mp4'),original)
    labels.forEach((s,i) => {
      const text = ff('-i','source.mkv','-map','0:s:'+i,'-f','webvtt','-')
      assert.match(text,/WEBVTT[\s\S]*00\.5\d\d --> (?:00:)?00:01\.5\d\d/)
      assert.ok(text.includes(s) && !text.includes(labels[1-i]))
    })
  } finally { rmSync(cwd,{recursive:true,force:true}) }
})
