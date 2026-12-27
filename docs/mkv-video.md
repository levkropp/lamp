# Matroska and WebM video packets

`src/video_mkv.s` indexes one H.264, [HEVC](hevc.md) or [VP9 or AV1](vp9-av1.md) video track of a mapped Matroska or WebM
file. It fills the same context and record table as the
[MP4 reader](mp4-video.md), so `video_mp4_next`, `video_mp4_rewind`,
`video_mp4_close` and the H.264 packet source work on either container without
change. The [Mac player](macos-video.md) uses it. The Windows video commands do
not open Matroska yet.

`video_mkv_open(context, input, bytes, options)` takes the arguments, options and
ownership rules of `video_mp4_open`: a zeroed 8,192-byte context, borrowed input,
an optional one-based video ordinal, a cancellation pointer and a nonzero epoch.
Errors are 1 malformed, 2 unsupported, 3 limit or clock range, 12 allocation and
61 cancellation. It has no global state.

## Layout

- `V_MPEG4/ISO/AVC` tracks whose CodecPrivate is an `avcC` record, and
  when the options accept them `V_MPEGH/ISO/HEVC` with `hvcC`, `V_AV1` with `av1C` and
  `V_VP9`, whose CodecPrivate is ignored. The first
  enabled supported track is used, preferring one with FlagDefault; an ordinal
  counts every video track and may choose a disabled one.
- SimpleBlock and BlockGroup, one picture per Block, with Clusters and Segments of
  known or unknown size. A Cluster's Timestamp may follow its Blocks, and Info may
  follow the Clusters. Cues are not needed or used.
- A SimpleBlock's keyframe flag, or a BlockGroup without references, marks a sync
  picture. That is a hint only; exact seeking checks for a real IDR picture.
- `VM_ROTATION` comes from a rectangular Projection whose ProjectionPoseRoll is a
  right angle. Any other projection or angle is shown upright.
- Laced pictures, ContentEncodings (compressed or encrypted tracks), a
  TrackTimestampScale other than 1 and other codecs are refused as unsupported.
  A Segment or Cluster cut off by the end of the file is malformed, as in the
  [audio reader](matroska.md).

## Time

Presentation time is `(Cluster Timestamp + Block offset) × TimestampScale −
CodecDelay`, in integer nanoseconds. Overflow is refused.

Matroska stores no decode times. The reader uses the earliest presentation time
still to come, which never decreases and never follows the picture's own time.

A picture lasts until the next one in presentation order. The last one uses its
BlockDuration, else the track's DefaultDuration, else the average interval; a
lone picture without either lasts 1/24 second. Pictures before time zero and
pictures marked invisible are decoded but not shown.

FFmpeg writes whole-millisecond timestamps, so a remuxed file's times differ from
the original's by up to half a millisecond.

## Verification

`python3 tests/verify-mkv-video.py --large --encoded-dir tests/generated/mp4-video`

The expected packets come from a separate Python writer, not from the reader or
FFmpeg. 150 layouts (120 randomized) cover 2,598 packets, with nine track
selections, 46 refusals, 16 projections, 16 codec choices and six Colour elements. Every allocation failure and cancellation point,
independent contexts, 1,025 truncated prefixes and 2,048 mutations of each of
four layouts at a protected page, and the exact 1,048,576-picture limit are
checked by the oracle that checks MP4. Fifteen FFmpeg remuxes match FFprobe's
timestamps, sizes, keyframe flags and payload hashes for 1,185 packets.

These ran natively on ARM64 ([report](../reports/mkv-video-macos-verification.json)). The source assembles for Linux and Windows but has
not been executed there.
