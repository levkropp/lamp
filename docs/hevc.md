# HEVC configuration and packet checks

`src/hevc.s` checks HEVC (H.265) video before a system decoder receives it. It is
not a decoder and does not parse slices beyond their first bit. The
[Mac player](macos-video.md) uses it with VideoToolbox. The Windows and Linux
programs do not play HEVC yet.

| Function | Arguments | Result |
| --- | --- | --- |
| `hevc_open` | 1,024-byte context, `hvcC` record, bytes | 1 ready, 0 failure |
| `hevc_packet` | ready context, one access unit, bytes | 1 checked, -1 sticky error |

Both use the Microsoft x64 convention, allocate nothing and have no global state.
The configuration stays borrowed while the context is used. Errors are 1
malformed, 2 unsupported and 3 limit. `src/hevc.inc` names the context fields; the [VP9 and AV1
checkers](vp9-av1.md) share the common ones.

[MP4](mp4-video.md) and [Matroska](mkv-video.md) select HEVC tracks only when the
caller sets `VM_ACCEPT_HEVC` in their options, so existing callers keep choosing
H.264. `VM_CODEC` tells which was found.

## Accepted streams

- One VPS, one SPS and up to 32 parameter sets in all, with 1-, 2- or 4-byte unit
  lengths. The parameter sets are listed in order for the system decoder.
- 4:2:0 at 8 or 10 bits, luma and chroma alike, 16 to 8,192 pixels a side, with a
  cropping window. Main, Main 10, Main Still Picture and range-extension profiles
  are accepted when the format itself fits, for example Main Intra.
- One complete picture in every packet. Its slice segments must agree on their
  type. Parameter sets inside a packet must repeat the configuration.
- Units of other layers (an alpha channel, a second view) are not checked. Their
  parameter sets are listed too, because VideoToolbox needs them.

`hevc_packet` reports whether decoding can start at a picture, whether it is a
leading picture that becomes undecodable when decoding starts just before it, and
whether no other picture can refer to it.

## Verification

`python3 tests/verify-hevc.py`

A separate Python writer produces the bitstreams from the specification: 216
configurations (200 randomized), 33 refused ones, 298 pictures of every defined
type and sub-layer, and 16 damaged packets. Every prefix and 88,000 mutations end
at a protected page. Real x265, VideoToolbox and Apple-written files are decoded
in the [Mac suite](macos-video.md#verification).

This ran natively on ARM64 ([report](../reports/hevc-macos-verification.json)). The
source assembles for Linux and Windows but has not been executed there.
