# Mac video: hardware decoding and synchronized playback

The LAMP app plays H.264 video from MP4/MOV, Matroska and Annex B files, and the
native Mac command line plays, checks and exports them. A file's audio plays with it, and the heard audio
position decides when each picture appears.

```sh
build/macos/lamp-cli --video-play movie.mp4
build/macos/lamp-cli --video-check movie.mov
build/macos/lamp-cli --video-decode movie.mp4 frames.nv12
```

Exit status is 0 on success, 1 for an input, decoder, window or output failure
and 2 for wrong usage. `--video-decode` writes headerless, cropped NV12 in
display order to a new file; it never replaces an existing one and removes only
its own partial output after a failure or Ctrl+C.

In the app, open or drop a movie as any other file. The picture appears above the
usual controls, which act on both streams; the window grows to fit it, and in
fullscreen the picture covers the whole window. Opening an audio file, or an MP4
or Matroska file without supported video, returns to the audio view. The command opens a window of
its own. Keys work in both:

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
  `AVSampleBufferDisplayLayer` handles color, aspect ratio and scaling. The window wakes once per picture and
  sleeps while paused. The command line loads
  AppKit and AVFoundation only for `--video-play`.

Audio decoding runs on Core Audio's thread while video parsing runs on the main
thread, so the audio decoder, the video parser and the clock reader each have
their own private translated-code stack.

Seeking is exact: decoding restarts at the last container sync sample at or
before the target that really is an IDR picture, otherwise at the first picture,
and pictures that end before the target are not shown. Those that no later
picture refers to are not decoded; the rest are submitted without waiting for each
one. How long a seek takes depends on the distance from that IDR picture.

## Verification

```sh
python3 tests/verify-macos-video.py
python3 tests/verify-macos-movie.py
python3 tests/verify-macos-components.py
```

[Decoding](../reports/macos-video-verification.json): 109 encoded files,
6,116 pictures and 547,827,270 NV12 bytes equal independent FFmpeg decodes exactly.
They cover Baseline/Main/High, CABAC, weights, scaling matrices, 16 references,
B-pyramids, open GOPs, multiple slices, four-sided crops, full range, VFR, edits,
fragments, MOV and Matroska remuxes. Every file also passes replay from several positions,
cancellation, repeated reopening with released memory, and timestamps compared
with FFprobe. Nineteen refusals and controlled failures check High 10, 4:2:2,
HEVC, interlaced, truncated and audio-only input, existing and aliased outputs, a
write failure and Ctrl+C.

[Playback](../reports/macos-movie-verification.json): seventeen stream shapes play
through the real default output at volume zero, with an index drawn into every
picture: AAC, ALAC, MP3 and Opus in MP4/MOV, AAC, Opus, FLAC and AC-3 in
Matroska, 44.1/48 kHz, VFR, fragments, open GOPs, audio shorter and longer than
the video, no audio, and Annex B. No picture was dropped
and all 408 paused seeks showed the picture whose interval contains the target.
Pause, stepping, end of file and replay are checked for each. In a run by
itself, pictures appeared at most 3.0 ms after the audio position reached their
time (1.4 ms on average), including the test's own 2 ms polling interval. The
window test compares the pixels its display layer reports with the scheduled
picture. The app's own shell is driven through its buttons, timeline, keys and
open handler, including switches between video, audio and audio-only MP4. Its
fullscreen layout is checked without entering fullscreen.

Two five-second files with x264's default 250-picture GOP play without a drop:

| File | Player CPU | Wakeups/s | Slowest of seven seeks |
| --- | --- | --- | --- |
| 1920×1080, 60 fps, MP4 | 4.1% of one core | 67 | 178 ms |
| 3840×2160, 30 fps, Matroska | 2.9% of one core | 36 | 457 ms |

That is LAMP's own process, without a window. VideoToolbox also works in a system
service and the window server composes the picture; their use is not included.
Seeking blocks the window meanwhile. In the decoding suite, 800 seeks return
pictures identical to continuous decoding.

Lateness is relative to the AudioQueue position. **Physical speaker and display
latency are not measured**, and neither are whole-system CPU/GPU use, power, or
displays with other refresh rates.

## Remaining work

Other video containers, HEVC/VP9/AV1, higher bit depths, HDR,
rotation, deinterlacing, screenshots, subtitles and track selection are not
implemented. The app has no video queue, playlist or resume. Decoding runs on the window's thread, so very large pictures
may delay it. A picture with a left or top crop is exported exactly but is
displayed without that offset. Audio tracks that begin with an empty edit have
not been checked against video.
