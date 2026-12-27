# VP9 and AV1 packet checks

`src/vp9.s` and `src/av1.s` check VP9 and AV1 video before a system decoder
receives it, as [`src/hevc.s`](hevc.md) does for HEVC. They are not decoders. The
[Mac player](macos-video.md) uses them with VideoToolbox. The Windows and Linux
programs do not play either codec yet.

| Function | Arguments | Result |
| --- | --- | --- |
| `vp9_open` | 1,024-byte context (other arguments are ignored) | 1 |
| `vp9_packet` | context, one WebM/MP4 sample, bytes | 1 checked, -1 sticky error |
| `av1_open` | 1,024-byte context, `av1C` record, bytes | 1 ready, 0 failure |
| `av1_packet` | ready context, one temporal unit, bytes | 1 checked, -1 sticky error |

All use the Microsoft x64 convention, allocate nothing and have no global state.
Errors are 1 malformed and 2 unsupported. `src/packet_check.inc` names the context
fields that the three checkers share: size, bit depth, picture type and flags. For
VP9, and for AV1 configurations without a sequence header, they are known after the
first packet. AV1's sequence header is borrowed and must stay mapped.

[MP4](mp4-video.md) and [Matroska](mkv-video.md) select these tracks only when the
caller sets `VM_ACCEPT_VP9` or `VM_ACCEPT_AV1`. WebM stores no VP9 configuration in
the form of MP4's `vpcC`, so `VM_CONFIG` is empty there.

## Accepted streams

- 4:2:0 at 8 or 10 bits: VP9 profiles 0 and 2, AV1 profile 0 with chroma. Sides of
  16 to 8,192 pixels, odd ones included.
- One frame size and format for the whole stream. Reference scaling, resized
  frames, spatial layers and AV1 super-resolution are refused.
- Exactly one shown frame per packet, as its last frame. Hidden frames come before
  it, in a VP9 superframe or an AV1 temporal unit.
- Every reference must name a slot that holds a frame, starting from a key frame.
- An AV1 stream's own sequence header may differ from the file's configuration, as
  SVT-AV1 writes it, and then counts instead. A changed header needs a key frame.

`PK_IRAP` marks a packet where decoding can start: it begins with a key frame, for
AV1 a shown one whose sequence header is known. `PK_DISPOSABLE` marks an AV1 packet
that replaces no reference slot, so a seek may skip it. VP9 packets are never marked,
because later frames also depend on probabilities and motion of the previous one.

Super-resolution is refused because the hardware decoder of the one Mac tested
here (A18 Pro, macOS 26.4) returns wrong pictures for it without an error, about 21
dB from dav1d's.

## Verification

```sh
python3 tests/verify-vp9.py
python3 tests/verify-av1.py
```

Separate Python writers produce the headers from the specifications, with random
values in every optional field. VP9: 560 pictures and 23 refusals. AV1: 1,238
pictures and 40 refusals. Every prefix of several packets and 24,000 mutations for
each codec end at a protected page. Real libvpx and SVT-AV1 files are decoded in the
[Mac suite](macos-video.md#verification).

These ran natively on ARM64 ([VP9](../reports/vp9-macos-verification.json),
[AV1](../reports/av1-macos-verification.json)). The sources assemble for Linux and
Windows but have not been executed there.
