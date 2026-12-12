#!/usr/bin/env bash
set -euo pipefail
out="${1:?output directory required}"
mkdir -p "$out"
printf '1\n00:00:06,000 --> 00:00:09,000\nEARLY CAPTION\n\n2\n00:01:02,000 --> 00:01:05,000\nLATE CAPTION\n' > "$out/link-fixture.srt"
ffmpeg -v error -y -f lavfi -i 'testsrc2=s=1280x720:r=24' \
  -f lavfi -i 'sine=frequency=440:sample_rate=48000' -i "$out/link-fixture.srt" \
  -t 72 -map 0:v -map 1:a -map 2:s -vf 'drawbox=x=0:y=510:w=iw:h=210:color=0x505050:t=fill' \
  -c:v libx264 -preset ultrafast -threads 2 -g 48 -pix_fmt yuv420p -c:a eac3 -ac 6 -c:s srt "$out/link-fixture.mkv"
