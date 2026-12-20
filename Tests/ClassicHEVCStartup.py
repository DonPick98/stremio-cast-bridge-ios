"""Offline smoke test for the Classic HEVC + AC3 + text tee output."""
import json
from pathlib import Path
import subprocess
import tempfile


def check(directory):
    def run(*args):
        return subprocess.check_output(args, cwd=directory)

    Path(directory, 'input.srt').write_text('1\n00:00:01,000 --> 00:00:03,000\nTest\n')
    run('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=24000/1001:d=6',
        '-f', 'lavfi', '-i', 'anullsrc=cl=5.1:r=48000:d=6', '-i', 'input.srt',
        '-c:v', 'libx265', '-x265-params', 'pools=none:log-level=error:keyint=48',
        '-c:a', 'ac3', '-c:s', 'srt', '-live', '1', 'source.mkv')
    assert bytes.fromhex('1c53bb6b') not in Path(directory, 'source.mkv').read_bytes()
    run('ffmpeg', '-v', 'error', '-i', 'source.mkv', '-map', '0:v:0', '-map', '0:a:0',
        '-map', '0:s:0', '-c:v', 'copy', '-tag:v', 'hvc1', '-c:a', 'aac', '-ac', '2',
        '-b:a', '192k', '-c:s', 'webvtt', '-max_interleave_delta', '250000',
        '-flush_packets', '1', '-f', 'tee',
        "[select='v,a':f=hls:hls_time=1:hls_segment_type=fmp4:hls_list_size=60:"
        "master_pl_name=private.m3u8:hls_flags=temp_file]video.m3u8|[select=s:f=webvtt:flush_packets=1]captions.vtt")
    master = Path(directory, 'private.m3u8').read_text()
    assert 'CODECS="hvc1.' in master and 'mp4a.40.2' in master
    assert 'Test' in Path(directory, 'captions.vtt').read_text()
    playlist = Path(directory, 'video.m3u8').read_text()
    assert '#EXT-X-MAP:URI="init.mp4"' in playlist
    segments = [line for line in playlist.splitlines() if line.endswith('.m4s')]
    assert segments[:3] == ['video0.m4s', 'video1.m4s', 'video2.m4s']
    for name in segments:
        Path(directory, 'one.mp4').write_bytes(Path(directory, 'init.mp4').read_bytes()
                                              + Path(directory, name).read_bytes())
        packets = json.loads(run('ffprobe', '-v', 'error', '-select_streams', 'v',
                                 '-show_packets', '-of', 'json', 'one.mp4'))['packets']
        assert 'K' in packets[0]['flags'], name
    Path(directory, 'start.mp4').write_bytes(b''.join(
        Path(directory, name).read_bytes() for name in ['init.mp4', *segments[:3]]))
    info = json.loads(run('ffprobe', '-v', 'error', '-show_streams', '-show_packets',
                          '-of', 'json', 'start.mp4'))
    video, audio = info['streams']
    assert video['codec_tag_string'] == 'hvc1' and video['codec_name'] == 'hevc'
    assert audio['codec_name'] == 'aac' and audio['channels'] == 2
    for stream in (video, audio):
        packets = [p for p in info['packets'] if p['stream_index'] == stream['index']]
        assert 'K' in packets[0]['flags']
        assert all(a['dts'] < b['dts'] for a, b in zip(packets, packets[1:]))
        assert abs(float(packets[0]['pts_time'])) < 0.25
    run('ffmpeg', '-v', 'error', '-xerror', '-i', 'start.mp4', '-f', 'null', '-')


with tempfile.TemporaryDirectory() as root:
    check(root)
