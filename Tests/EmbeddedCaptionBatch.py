"""FFmpeg smoke test for the bounded manual subtitle scan on a local file."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

with TemporaryDirectory() as tmp:
    def ffmpeg(*args):
        run(['ffmpeg', '-v', 'error', '-nostdin', '-y', *args], cwd=tmp, check=True)

    def read(name):
        return Path(tmp, name).read_text()

    inputs = []
    for i in range(4):
        path = Path(tmp, f'{i}.srt')
        path.write_text(f'1\n00:00:01,000 --> 00:00:02,000\nLingua {i} à\n\n'
                        f'2\n00:00:04,000 --> 00:00:05,000\nFine {i}\n')
        inputs += ['-i', path.name]
    for container, codecs in [('mkv', ['ass', 'srt', 'srt', 'srt']),
                              ('mp4', ['mov_text'] * 4), ('webm', ['webvtt'] * 4)]:
        source = f'source.{container}'
        options = []
        for i, codec in enumerate(codecs):
            options += ['-map', f'{i+1}:s', f'-c:s:{i}', codec]
        ffmpeg('-f', 'lavfi', '-i', 'color=size=64x64:rate=2:duration=6', *inputs,
               '-map', '0:v', '-c:v', 'libvpx' if container == 'webm' else 'mpeg4',
               *options, *(['-live', '1'] if container == 'mkv' else []), source)
        if container == 'mkv':
            assert bytes.fromhex('1c53bb6b') not in Path(tmp, source).read_bytes()
        outputs = []
        files = {}
        for i in [3, 0, 1, 2]:
            ass = codecs[i] == 'ass'
            fmt = 'ass' if ass else 'webvtt'
            files[i] = f'{container}-{i}.{fmt}'
            outputs += ['-map', f'0:{i+1}', '-an', '-vn', '-dn', '-c:s',
                        'copy' if ass else 'webvtt', '-fs', '1048577', '-f', fmt, files[i]]
        ffmpeg('-copyts', '-start_at_zero', '-i', source, *outputs)
        for i, name in files.items():
            text = read(name)
            assert f'Lingua {i} à' in text and f'Fine {i}' in text
            assert text.count('Lingua ') == 1
            assert ('0:00:04.00' if name.endswith('.ass') else '00:04.000') in text
        print(container, '4 tracks OK')
