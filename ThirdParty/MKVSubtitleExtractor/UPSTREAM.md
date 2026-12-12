# Upstream MKV subtitle extractor

MIT, copyright (c) 2026 Shy.
Source: https://github.com/cryguy/mkv-subtitle-extractor
Pinned commit: dbe77e997de9d305d2b45b237352a3dec51b5bb5

Sources adapted under src/. Cast Bridge's bridge.ts accepts ASS/SSA and SubRip with
complete Cues verified against NUMBER_OF_FRAMES for the exact TrackUID. It skips
fonts (the existing text-only conversion does not need them), rejects content
encodings and falls back to full FFmpeg demux if unsupported. The upstream batch
grouper is capped at 256 KiB spans to bound each read. For verified sparse
indexes, cluster headers use exact 12-byte reads, only gaps up to 4 KiB
are merged, and a 1 KiB block tail is expanded on demand. Target offsets use the
actual header size of each cluster, since VINT widths can vary. All native HTTP requests
validate status206, Content-Range, file size and available validators before body,
with cancellation, size/request/time budgets. The initial Segment probe grows
from 64 to 256 KiB as needed. A cache-aware lower bound avoids reading cluster
headers when the current 2,048-request cap cannot fit a complete result.
No untrusted script is fetched.

Build offline using Node24: node Scripts/bundle-mkv-extractor.mjs.
The generated Resources/MKVSubtitleExtractor.js runs in JavaScriptCore with a
bounded URLSession read bridge. The bridge never accepts a source URL from JS.
Partial indexes never become full subtitles. A linear fallback is a separate
caller decision, not an implicit request made by this JavaScript reader.

