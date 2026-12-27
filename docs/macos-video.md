# Mac video: hardware decoding and synchronized playback

The LAMP app plays H.264, HEVC, VP9 and AV1 video from MP4/MOV, Matroska and WebM
files, including 10-bit video and the movies Apple's own tools write, and H.264 from
Annex B files.
The native Mac command line plays, checks and exports them. A file's audio plays
with it, and the heard audio position decides when each picture appears. Pictures
marked as rotated, as phones record them, are shown upright.

```sh
build/macos/lamp-cli --video-play movie.mp4
build/macos/lamp-cli --video-check movie.mov
build/macos/lamp-cli --video-decode movie.mp4 frames.nv12
```

Exit status is 0 on success, 1 for an input, decoder, window or output failure
and 2 for wrong usage. `--video-decode` writes headerless, cropped NV12, or P010
for 10-bit video, in display order to a new file. Pictures are exported as stored;
`--video-check` prints the rotation for display. The command never replaces an
existing file and removes only its own partial output after a failure or Ctrl+C.

In the app, open or drop a movie as any other file. The picture appears above the
usual controls, which act on both streams; the window grows to fit it, and in
fullscreen the picture covers the whole window. Opening an audio file, or an MP4
or Matroska file without supported video, returns to the audio view. The command
opens a window of its own. Keys work in both:

| Control | Action |
| --- | --- |
| Space | Pause, resume, or replay after the end |
| `.` | Pause and show the next picture |
| Left / Right | Seek five seconds |
| Home | Beginning |
| Up / Down, M | Volume, mute |
| F, double click | Fullscreen |
| Esc, Q, Cmd+Q | Leave fullscreen (Esc), otherwise close |

## How it works

The demuxing and H.264 syntax are the shared assembly readers for
[MP4](mp4-video.md) and [Matroska](mkv-video.md) and the
[parser](h264-packets.md) that Windows uses, translated to ARM64. They
validate every picture, supply its timestamps and edit-clipped interval, and
enforce the same [supported profiles](h264.md#supported-boundary). Unsupported
or malformed pictures are refused before the system decoder sees them.

- `src/mac/video.s` submits each parsed picture to VideoToolbox, with slice
  lengths in place of start codes, and returns pictures in display order using
  the parser's coding epoch and picture order count. The output keeps the
  stream's own full or limited range, so no sample is converted. This is the
  only system codec LAMP uses; audio is still decoded by LAMP's assembly alone.
- An HEVC, VP9 or AV1 packet passes its shared checker ([HEVC](hevc.md),
  [VP9 and AV1](vp9-av1.md)) and goes to VideoToolbox unchanged. Pictures come out in the container's presentation order. Leading HEVC
  pictures that refer to something before the starting point are left out, as the
  standard requires.
- `src/mac/audio.s` maps Core Audio's playback time onto the frames submitted to
  the queue through the shared [`audio_clock`](audio-clock.md) component. Every
  start and seek begins a new generation. A paused AudioQueue reports a time
  rounded up to a buffer boundary, so the position is read just before pausing.
- `src/mac/movie.s` keeps up to six decoded pictures in the shared
  [scheduler](video-sync.md) and applies its decisions. A picture more than
  20 ms past its interval is dropped only when a newer one is due. Without a
  playable audio track, or once the audio ends, the host clock continues from
  the same media time.
- `src/mac/movie_window.s` provides the video view and the command's window.
  `AVSampleBufferDisplayLayer` handles color, aspect ratio and scaling, inside a
  layer that turns it by the file's rotation. The window wakes once per picture
  and sleeps while paused. The command line loads AppKit and AVFoundation
  only for `--video-play`.

VP9 and AV1 need a decoder in the system: AV1 has one only on Macs with the hardware
for it, such as the M3 or A18 Pro. Without one the session cannot be created and the
file is refused; that path has not been tried on such a Mac.

Audio decoding runs on Core Audio's thread while video parsing runs on the main
thread, so the audio decoder, the video parser and the clock reader each have
their own private translated-code stack.

Seeking is exact: decoding restarts at the last container sync sample at or
before the target that really is an IDR or key picture (for HEVC, any random access picture),
otherwise at the first picture,
and pictures that end before the target are not shown. Those that no later
picture refers to are not decoded; the rest are submitted without waiting for each
one. How long a seek takes depends on the distance from that starting picture.

The window does this work in slices of about 6 ms between its events, with at most
six pictures in the system decoder, so it stays responsive during a long seek. The
old picture stays until the new one is ready. When the timeline is dragged faster
than pictures can be found, the latest request runs next.

## Verification

```sh
python3 tests/verify-macos-video.py
python3 tests/verify-macos-movie.py
python3 tests/verify-macos-components.py
```

[Decoding](../reports/macos-video-verification.json): 163 encoded files,
9,104 pictures and 1,293,257,730 NV12 and P010 bytes equal independent FFmpeg decodes exactly.
The H.264 files cover Baseline/Main/High, CABAC, weights, scaling matrices, 16 references,
B-pyramids, open GOPs, multiple slices, four-sided crops, full range, VFR, edits,
fragments, MOV and Matroska remuxes. The HEVC files cover 8 and 10 bits,
x265 and VideoToolbox encoders, pyramids, sub-layers, open GOPs including a file
cut inside one, slices, intra, lossless, crops, full range, VFR, fragments,
rotation, and H.264 and HEVC movies written by Apple's `avconvert`. The VP9 and AV1
files, from libvpx and SVT-AV1, cover 8 and 10 bits, hidden reference frames, film
grain, tiles, lossless, odd sizes, full range, VFR and low delay, in WebM, Matroska
and MP4; HLG and PQ color tags reach the decoded pictures. Every file also passes replay from several positions,
cancellation, repeated reopening with released memory, and timestamps compared
with FFprobe. 30 refusals and controlled failures check High 10, 4:2:2,
4:4:4, 12-bit video, VP8, resized and super-resolved AV1, damaged HEVC packets, interlaced, truncated and audio-only input, existing and aliased outputs, a
write failure and Ctrl+C. When an edit starts inside a picture, LAMP shows the rest
of that picture and FFmpeg drops it. For HEVC with an alpha layer only the luma is
compared: it is exact, but VideoToolbox returns some chroma samples that differ
from FFmpeg's.

[Playback](../reports/macos-movie-verification.json): twenty-four stream shapes play
through the real default output at volume zero, with an index drawn into every
picture: AAC, ALAC, MP3 and Opus in MP4/MOV, AAC, Opus, FLAC and AC-3 in
Matroska, HEVC, VP9 and AV1 at 8 and 10 bits, 44.1/48 kHz, VFR, fragments, open GOPs, audio shorter and longer than
the video, no audio, and Annex B. No picture was dropped
and all 576 blocking and 576 sliced seeks showed the picture whose interval
contains the target, as did rapid bursts of requests and seeks interrupted by
pausing, stepping, another seek or closing.
Pause, stepping, end of file and replay are checked for each. In a run by
itself, pictures appeared at most 3.0 ms after the audio position reached their
time (1.3 ms on average), including the test's own 2 ms polling interval. The
window test compares the pixels its display layer reports with the scheduled
picture. Another captures its own window on screen and finds the four colored
corners of a rotated file in the right places, for each rotation, from MP4 and
Matroska, in three window shapes. The first comparison needs an unlocked screen
and is skipped, and reported as skipped, without one. The app's own shell is driven through its buttons, timeline, keys and
open handler, including switches between video, audio and audio-only MP4. Its
fullscreen layout is checked without entering fullscreen.

Five five-second files with up to 250 pictures between key frames play without a
drop:

| File | Player CPU | Wakeups/s | Slowest of seven seeks | Longest stall |
| --- | --- | --- | --- | --- |
| H.264 1920×1080, 60 fps, MP4 | 5.1% of one core | 68 | 182 ms | 8.4 ms |
| H.264 3840×2160, 30 fps, Matroska | 3.5% of one core | 38 | 472 ms | 11.3 ms |
| HEVC 10-bit 3840×2160, 30 fps, MP4 | 1.4% of one core | 39 | 405 ms | 11.3 ms |
| VP9 3840×2160, 30 fps, WebM | 1.7% of one core | 37 | 763 ms | 17.5 ms |
| AV1 10-bit 3840×2160, 30 fps, Matroska | 1.3% of one core | 38 | 585 ms | 28.1 ms |

That is LAMP's own process, without a window. VideoToolbox also works in a system
service and the window server composes the picture; their use is not included.
The last column is the longest time a seek held the window's thread. LAMP hands
pictures to the system decoder on that thread, so on a hot or overloaded machine,
where that service is slow to answer, the window waits longer: hundreds of
milliseconds were seen once. The test rests and retries, and the report lists each
attempt. In the
decoding suite, 1,664 seeks return
pictures identical to continuous decoding.

Lateness is relative to the AudioQueue position. **Physical speaker and display
latency are not measured**, and neither are whole-system CPU/GPU use, power, or
displays with other refresh rates.

## Remaining work

Other video containers, VP8, 10-bit H.264, HEVC in Annex B, 4:2:2, 4:4:4 or 12-bit
video, frame sizes that change inside a stream, multiview, mirrored pictures, deinterlacing, screenshots, subtitles and track selection are not
implemented. The app has no video queue, playlist or resume. Decoding runs on the window's thread, so very large pictures
may delay it. A picture with a left or top crop is exported exactly but is
displayed without that offset. HDR streams keep their color tags up to the
system's display layer, but how they look has not been checked. Audio tracks that begin with an empty edit have
not been checked against video.
