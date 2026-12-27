// Native H.264, HEVC, VP9 and AV1 decoding for macOS: the shared assembly reads
// MP4/MOV, Matroska or H.264 Annex B and checks every picture; VideoToolbox
// decodes it. One owner thread. Output is in display order: H.264 follows the
// shared parser's epoch and picture order, the others the container's
// presentation order.
// See docs/macos-video.md.
.include "mac.inc"
.include "layouts.inc"

.equ VQ_CAPACITY, 32
.equ VQ_ITEM, 64
.equ VQ_EPOCH, 0
.equ VQ_POC, 8
.equ VQ_FLAGS, 12
.equ VQ_BUFFER, 16
.equ VQ_SHOW, 24
.equ VQ_DURATION, 32
.equ STREAM_DEPTH, 6 // unfinished streamed pictures under a deadline
.equ PACKET_PTS, 24
.equ PACKET_DURATION, 32
.equ PACKET_EPOCH, 40
.equ PACKET_FLAGS, 48
.equ PACKET_INDEX, 52
.equ PACKET_SHOW, 56
.equ PACKET_SHOW_DURATION, 64

.macro GET reg, name
    ADR x16, \name
    ldr \reg, [x16]
.endm
.macro PUT reg, name
    ADR x16, \name
    str \reg, [x16]
.endm

// path, preflight every picture first (1/0) -> 0 opened, 1 input error,
// 2 decoder error. Any failure is closed. The mapping stays until close.
FN _lamp_video_open
    ENTER
    mov x19, x0
    mov w20, w1
    bl _lamp_video_close
    mov x0, x19
    mov w1, #0
    movk w1, #0x100, lsl #16 // O_RDONLY | O_CLOEXEC
    bl _open
    tbnz w0, #31, open_input
    mov w21, w0
    mov x1, #0
    mov w2, #2
    bl _lseek
    mov x22, x0
    mov x23, #-1
    cmp x22, #0
    b.le 1f
    mov x0, #0
    mov x1, x22
    mov w2, #1
    mov w3, #2
    mov w4, w21
    mov x5, #0
    bl _mmap
    mov x23, x0
1:  mov w0, w21
    bl _close
    cmn x23, #1
    b.eq open_input
    PUT x23, view
    PUT x22, view_bytes
    bl open_parser
    cbz w0, open_input
    cbz w20, 4f
    // Headers and framing of the whole file, before any output is created.
2:  bl next_parsed
    cmp w0, #2
    b.eq 2b
    cmp w0, #1
    b.eq 2b
    cbnz w0, open_input
    ADR x9, parser
    ldr x9, [x9, #HP_FRAMES]
    ADR x10, checker
    ldr x10, [x10, #PK_PICTURES] // only one of them counts
    orr x9, x9, x10
    cbz x9, open_input
    PUT x9, _lamp_video_inputs
    b 5f
    // Playback reads parameter sets only: avcC, or the first Annex B picture.
    // VP9, and sometimes AV1, tells its size in the first picture only.
4:  GET w9, _lamp_video_timed
    cbz w9, 1f
    GET w9, _lamp_video_codec
    cmp w9, #VM_VP9
    b.lo 5f
1:  bl next_parsed
    cmp w0, #1
    b.ne open_input
5:  bl measure_end
    cbz w0, open_input
    bl make_session
    cbz w0, open_decoder
    bl _lamp_video_rewind
    cbz w0, open_input
    mov w0, #0
    b 9f
open_input:
    mov w20, #1
    b 8f
open_decoder:
    mov w20, #2
8:  bl _lamp_video_close
    mov w0, w20
9:  LEAVE
    ret

// Restart decoding at the first picture, discarding queued output.
// -> 1 ready, 0 failure.
FN _lamp_video_rewind
    ENTER
    bl flush_queue
    ADR x0, parser
    bl _h264_close
    bl open_parser
    PUT wzr, at_end
    PUT wzr, pending
    PUT wzr, failure
    PUT wzr, have_order
    PUT wzr, have_time
    PUT xzr, skip_until
    LEAVE
    ret

// Continue decoding so that the picture shown at a time (ns) can be produced:
// restart at the last container sync sample composed at or before it, when that
// sample really is an IDR or key picture, or for HEVC any random access picture;
// otherwise at the first picture. Pictures that
// end by the target, except the last of all, only serve later references and do
// not come out. -> 1/0
FN _lamp_video_seek
    ENTER
    mov x19, x0
    bl _lamp_video_rewind
    cbz w0, 9f
    GET w9, _lamp_video_timed
    cbz w9, 8f
    cmp x19, #0
    b.le 8f
    GET x9, _lamp_video_end
    sub x9, x9, #1
    cmp x9, x19
    csel x24, x9, x19, lt
    ADR x20, mp4
    ADR x21, packet
    mov w22, #0 // best index
    mov w23, #0 // packets seen
1:  mov x0, x20
    mov x1, x21
    bl _video_mp4_next
    cbz w0, 4f
    tbnz w0, #31, 7f
    ldr w9, [x21, #PACKET_FLAGS]
    tst w9, #VM_EMPTY
    b.ne 3f
    tbz w9, #0, 3f
    ldr x9, [x21, #PACKET_PTS]
    cmp x9, x19
    b.gt 3f
    // Composition order of a real IDR never precedes earlier IDR output. Nor
    // does that of an HEVC random access picture, whose undecodable leading
    // pictures all come before it, and so before the target.
    ldp x0, x1, [x21]
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.hs 2f
    bl first_slice_type
    cmp w0, #5
    csel w22, w23, w22, eq
    b 3f
2:  mov x2, x1
    mov x1, x0
    bl check_unit
    ADR x9, checker
    str wzr, [x9, #PK_ERROR] // a bad candidate is only passed over
    cmp w0, #1
    b.ne 3f
    ldr w9, [x9, #PK_FLAGS]
    tst w9, #PK_IRAP
    csel w22, w23, w22, ne
3:  add w23, w23, #1
    b 1b
4:  cbz w22, 7f
    bl _lamp_video_rewind
    cbz w0, 9f
5:  mov x0, x20
    mov x1, x21
    bl _video_mp4_next
    cmp w0, #1
    b.ne 7f
    subs w22, w22, #1
    b.ne 5b
    PUT x24, skip_until
    b 8f
7:  bl _lamp_video_rewind
    cbz w0, 9f
    PUT x24, skip_until
    b 9f
8:  mov w0, #1
9:  LEAVE
    ret

// length-prefixed access unit, bytes -> NAL type of its first slice, or 0
first_slice_type:
    // avcC's lengthSizeMinusOne follows its version and three profile bytes.
    ADR x11, mp4
    ldr x11, [x11, #VM_CONFIG]
    ldrb w11, [x11, #4]
    and w11, w11, #3
    add w11, w11, #1
1:  cmp x1, x11
    b.ls 3f
    mov w12, w11
    mov x9, #0
2:  ldrb w13, [x0], #1
    orr x9, x13, x9, lsl #8
    subs w12, w12, #1
    b.ne 2b
    sub x1, x1, x11
    cmp x9, x1
    b.hi 3f
    cbz x9, 3f
    ldrb w13, [x0]
    and w13, w13, #31
    cmp w13, #1
    b.lo 4f
    cmp w13, #5
    b.ls 5f
4:  add x0, x0, x9
    sub x1, x1, x9
    b 1b
5:  mov w0, w13
    ret
3:  mov w0, #0
    ret

// *{time scale u32, units per tick u32}, zero when the SPS has no timing
FN _lamp_video_timing
    ADR x9, geometry
    ldp w10, w11, [x9, #24]
    stp w10, w11, [x0]
    ret

FN _lamp_video_close
    ENTER
    bl flush_queue
    ADR x19, session
    ldr x0, [x19]
    cbz x0, 1f
    bl _VTDecompressionSessionInvalidate
    ldr x0, [x19]
    bl _CFRelease
    str xzr, [x19]
1:  ADR x19, format
    ldr x0, [x19]
    cbz x0, 2f
    bl _CFRelease
    str xzr, [x19]
2:  ADR x0, parser
    bl _h264_close
    ADR x0, mp4
    bl _video_mp4_close
    ADR x19, compressed
    ldr x0, [x19]
    bl _free
    stp xzr, xzr, [x19]
    ADR x19, view
    ldp x0, x1, [x19]
    cbz x0, 3f
    bl _munmap
    stp xzr, xzr, [x19]
3:  PUT wzr, _lamp_video_timed
    PUT xzr, _lamp_video_inputs
    PUT xzr, _lamp_video_outputs
    PUT xzr, _lamp_video_end
    PUT wzr, _lamp_video_codec
    PUT wzr, _lamp_video_depth
    PUT wzr, _lamp_video_rotation
    ADR x9, checker
    str xzr, [x9, #PK_PICTURES]
    PUT wzr, at_end
    PUT wzr, pending
    PUT wzr, failure
    PUT wzr, have_order
    PUT wzr, have_time
    PUT xzr, external_epoch
    LEAVE
    ret

// Release every queued picture and the current one.
flush_queue:
    ENTER
    bl finish_streaming
    ADR x19, queue_count
    ldr w20, [x19]
    ADR x21, queue
1:  cbz w20, 2f
    sub w20, w20, #1
    add x9, x21, x20, lsl #6
    ldr x0, [x9, #VQ_BUFFER]
    bl _CVPixelBufferRelease
    b 1b
2:  str wzr, [x19]
    ADR x19, _lamp_video_picture
    ldr x0, [x19]
    bl _CVPixelBufferRelease
    str xzr, [x19]
    ADR x19, decoded
    ldr x0, [x19]
    bl _CVPixelBufferRelease
    str xzr, [x19]
    LEAVE
    ret

// path -> 1 when the file opens like MP4/MOV, Matroska/WebM or Annex B, before
// any indexing.
// Lets a player try video first without scanning ordinary audio files.
FN _lamp_video_probe
    ENTER 16
    mov w1, #0
    movk w1, #0x100, lsl #16
    bl _open
    mov w20, #0
    tbnz w0, #31, 2f
    mov w19, w0
    mov x1, sp
    mov x2, #8
    bl _read
    mov x21, x0
    mov w0, w19
    bl _close
    cmp x21, #8
    b.ne 2f
    ldp w9, w10, [sp]
    ADR x11, container_boxes
1:  ldr w12, [x11], #4
    cmp w12, w10
    ccmp w12, #0, #4, ne
    b.ne 1b
    cmp w12, #0
    cset w20, ne
    and w10, w9, #0xffffff
    mov w11, #0x10000
    cmp w10, w11
    csinc w20, w20, wzr, ne
    mov w11, #0x01000000
    cmp w9, w11
    csinc w20, w20, wzr, ne
    mov w11, #0x451a // EBML
    movk w11, #0xa3df, lsl #16
    cmp w9, w11
    csinc w20, w20, wzr, ne
2:  mov w0, w20
    LEAVE
    ret

// Recognize EBML and common MP4/MOV opening boxes; anything else is Annex B, as
// on Windows. Both containers fill the same index, which restarts with a greater
// epoch once it exists. -> 1/0
open_parser:
    ENTER 32
    ADR x19, mp4
    ldr w9, [x19, #VM_READY]
    cmp w9, #1
    b.eq reset_mp4
    ADR x9, view
    ldp x20, x21, [x9]
    cmp x21, #8
    b.lo open_annex
    ldr w9, [x20]
    mov w10, #0x01000000 // a four-byte Annex B prefix
    cmp w9, w10
    b.eq open_annex
    and w9, w9, #0xffffff
    mov w10, #0x10000 // three bytes, then any NAL header
    cmp w9, w10
    b.eq open_annex
    ADR x22, _video_mkv_open
    ldr w9, [x20]
    mov w10, #0x451a // 1a 45 df a3
    movk w10, #0xa3df, lsl #16
    cmp w9, w10
    b.eq 2f
    ADR x22, _video_mp4_open
    ldr w9, [x20, #4]
    ADR x10, container_boxes
1:  ldr w11, [x10], #4
    cbz w11, open_annex
    cmp w9, w11
    b.ne 1b
2:  mov w10, #1
    PUT w10, _lamp_video_timed
    mov x9, #VM_ACCEPT_ALL
    lsl x9, x9, #32
    str x9, [sp] // first supported enabled video track
    ADR x9, _lamp_video_cancel
    str x9, [sp, #8]
    mov x9, #1
    str x9, [sp, #16]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, sp
    blr x22
    cbz w0, 3f
    ldr w9, [x19, #VM_CODEC]
    PUT w9, _lamp_video_codec
    ldr w9, [x19, #VM_ROTATION]
    PUT w9, _lamp_video_rotation
    mov w9, #8
    PUT w9, _lamp_video_depth
reset_mp4:
    mov x0, x19
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.hs reset_hevc
    ADR x1, parser
    bl _video_mp4_h264_reset
    b 3f
reset_hevc:
    PUT wzr, next_rank
    mov w9, #-1
    PUT w9, first_index
    ldr x1, [x19, #VM_EPOCH]
    add x1, x1, #1
    bl _video_mp4_rewind
    cbz w0, 3f
    ADR x20, checker
    ldr x21, [x20, #PK_PICTURES] // counts across restarts, like the parser's
    mov x0, x20
    ldr x1, [x19, #VM_CONFIG]
    ldr w2, [x19, #VM_CONFIG_BYTES]
    GET w9, _lamp_video_codec
    ADR x10, checker_opens
    add x10, x10, w9, uxtw #3
    ldr x10, [x10, #-(VM_HEVC * 8)]
    blr x10
    cbz w0, 3f
    str x21, [x20, #PK_PICTURES]
    b 3f
open_annex:
    mov w9, #VM_AVC
    PUT w9, _lamp_video_codec
    mov w9, #8
    PUT w9, _lamp_video_depth
    ADR x0, parser
    ADR x9, view
    ldp x1, x2, [x9]
    ADR x3, _lamp_video_cancel
    bl _h264_open
3:  LEAVE
    ret

// -> 1 one parsed picture, 0 end, -1 failure, 2 cooperative yield.
next_parsed:
    ENTER
    GET w9, _lamp_video_timed
    cbz w9, 1f
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.hs 3f
    ADR x0, mp4
    ADR x1, parser
    ADR x2, packet
    bl _video_mp4_h264_next
    b 2f
1:  ADR x0, parser
    bl _h264_next
2:  LEAVE
    ret
3:  ADR x19, packet
4:  ADR x0, mp4
    mov x1, x19
    bl _video_mp4_next
    cmp w0, #1
    b.ne 2b
    ldr w9, [x19, #PACKET_FLAGS]
    tst w9, #VM_EMPTY
    b.ne 4b
    ldp x1, x2, [x19]
    bl check_unit
    cmp w0, #1
    b.ne 2b
    // Decoding starts at a random access picture. Leading pictures that refer to
    // something before it cannot be decoded: H.265 8.1.3 says to leave them out.
    ADR x9, checker
    ldr w10, [x9, #PK_FLAGS]
    GET w11, first_index
    cmn w11, #1
    b.ne 5f
    tst w10, #PK_IRAP
    b.eq 7f
    ldr w11, [x19, #PACKET_INDEX]
    PUT w11, first_index
    orr w10, w10, #PK_BLA // the same rule as after a broken link
5:  tst w10, #PK_IRAP
    b.eq 6f
    ubfx w11, w10, #2, #1 // PK_BLA
    PUT w11, drop_leading
6:  GET w11, drop_leading
    ubfx w12, w10, #3, #1 // PK_RASL
    and w11, w11, w12
    PUT w11, undecodable
    b 2b
7:  mov w0, #-1
    b 2b

// data x1, bytes x2 -> the codec's checker's result
check_unit:
    ADR x0, checker
    GET w9, _lamp_video_codec
    ADR x10, checker_packets
    add x10, x10, w9, uxtw #3
    ldr x10, [x10, #-(VM_HEVC * 8)]
    br x10

// The display end in nanoseconds, from the container index alone (Annex B
// has no timestamps: 0). Reads no compressed payload. -> 1/0
measure_end:
    ENTER
    GET w9, _lamp_video_timed
    mov w0, #1
    cbz w9, 5f
    ADR x19, mp4
    ldr w9, [x19, #VM_EDIT_FOUND]
    cmp w9, #2
    b.ne 1f
    ldr x20, [x19, #VM_GAP_NS] // an edit list with only an empty edit
    b 4f
1:  mov x0, x19
    ldr x1, [x19, #VM_EPOCH]
    adds x1, x1, #1
    b.cs 6f
    bl _video_mp4_rewind
    cbz w0, 5f
    mov x20, #0
    ADR x21, packet
2:  mov x0, x19
    mov x1, x21
    bl _video_mp4_next
    cbz w0, 4f
    tbnz w0, #31, 6f
    ldr x10, [x21, #PACKET_SHOW_DURATION]
    cbz x10, 2b
    ldr x9, [x21, #PACKET_SHOW]
    adds x9, x9, x10
    b.vs 6f
    cmp x9, x20
    csel x20, x9, x20, gt
    b 2b
4:  PUT x20, _lamp_video_end
    mov w0, #1
    b 5f
6:  mov w0, #0
5:  LEAVE
    ret

// Format description from the parser's SPS/PPS, then a session whose output
// keeps the stream's own range, so decoded samples are not converted. Also
// keeps the one fixed SPS's geometry: reopening an Annex B parser clears it
// until the next picture. -> 1/0
make_session:
    ENTER 64
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.hs session_checked
    ADR x19, parser
    ADR x9, geometry
    ldp w10, w11, [x19, #HP_VISIBLE_W]
    stp w10, w11, [x9]
    ldp w10, w11, [x19, #HP_WIDTH]
    stp w10, w11, [x9, #8]
    ldp w10, w11, [x19, #HP_LEFT] // left, top
    stp w10, w11, [x9, #16]
    ldr w10, [x19, #HP_TIME_SCALE]
    ldr w11, [x19, #HP_TIME_TICK]
    stp w10, w11, [x9, #24]
    mov x9, #HP_SPS_RAW
    add x9, x19, x9
    mov x10, #HP_PPS_RAW
    add x10, x19, x10
    stp x9, x10, [sp]
    ldr w9, [x19, #HP_SPS_BYTES]
    ldr w10, [x19, #HP_PPS_BYTES]
    cbz w9, 8f
    cbz w10, 8f
    stp x9, x10, [sp, #16]
    mov x0, #0
    mov x1, #2
    mov x2, sp
    add x3, sp, #16
    mov w4, #4
    ADR x5, format
    bl _CMVideoFormatDescriptionCreateFromH264ParameterSets
    cbnz w0, 8f
    ldr w10, [x19, #HP_FULL_RANGE]
    b session_output
session_checked:
    ADR x19, checker
    ADR x9, geometry
    ldp w10, w11, [x19, #PK_VISIBLE_W]
    stp w10, w11, [x9]
    ldp w10, w11, [x19, #PK_WIDTH]
    stp w10, w11, [x9, #8]
    ldp w10, w11, [x19, #PK_LEFT] // left, top
    stp w10, w11, [x9, #16]
    str xzr, [x9, #24] // containers carry the times
    ldr w9, [x19, #PK_DEPTH]
    PUT w9, _lamp_video_depth
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.ne session_atoms
    ADR x2, set_pointers
    ADR x3, set_sizes
    add x9, x19, #HV_SETS
    ldr w1, [x19, #HV_SET_COUNT]
    mov w10, #0
1:  ldp x11, x12, [x9], #16
    str x11, [x2, x10, lsl #3]
    str x12, [x3, x10, lsl #3]
    add w10, w10, #1
    cmp w10, w1
    b.lo 1b
    mov x0, #0
    ldr w4, [x19, #HV_LENGTH]
    mov x5, #0
    ADR x6, format
    bl _CMVideoFormatDescriptionCreateFromHEVCParameterSets
    cbnz w0, 8f
    GET x0, format
    GOT x1, _kCMFormatDescriptionExtension_FullRangeVideo
    ldr x1, [x1]
    bl _CMFormatDescriptionGetExtension
    GOT x9, _kCFBooleanTrue
    ldr x9, [x9]
    cmp x0, x9
    cset w10, eq
    b session_output
session_atoms:
    bl describe
    cbnz w0, 8f
    mov w10, w1
session_output: // w10 = full range
    mov w9, #0x3076 // '420v'
    mov w11, #0x3066 // '420f'
    cmp w10, #0
    csel w9, w9, w11, eq
    movk w9, #0x3432, lsl #16
    mov w12, #0x3230 // 'x420', ten bits at the top of each sixteen
    mov w11, w12 // 'xf20'
    movk w12, #0x7834, lsl #16
    movk w11, #0x7866, lsl #16
    csel w12, w12, w11, eq
    GET w11, _lamp_video_depth
    cmp w11, #8
    csel w9, w9, w12, eq
    str w9, [sp, #32]
    mov x0, #0
    mov x1, #3 // kCFNumberSInt32Type
    add x2, sp, #32
    bl _CFNumberCreate
    mov x20, x0
    mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
    GOT x4, _kCFTypeDictionaryKeyCallBacks
    GOT x5, _kCFTypeDictionaryValueCallBacks
    bl _CFDictionaryCreate
    mov x21, x0
    GOT x9, _kCVPixelBufferPixelFormatTypeKey
    ldr x9, [x9]
    GOT x10, _kCVPixelBufferIOSurfacePropertiesKey
    ldr x10, [x10]
    stp x9, x10, [sp]
    stp x20, x21, [sp, #16]
    mov x22, #0
    cbz x20, 1f
    cbz x21, 1f
    mov x0, #0
    mov x1, sp
    add x2, sp, #16
    mov x3, #2
    GOT x4, _kCFTypeDictionaryKeyCallBacks
    GOT x5, _kCFTypeDictionaryValueCallBacks
    bl _CFDictionaryCreate
    mov x22, x0
1:  mov w23, #1
    cbz x22, 2f
    ADR x9, decoded_callback
    stp x9, xzr, [sp, #32]
    mov x0, #0
    GET x1, format
    mov x2, #0
    mov x3, x22
    add x4, sp, #32
    ADR x5, session
    bl _VTDecompressionSessionCreate
    mov w23, w0
    mov x0, x22
    bl _CFRelease
2:  cbz x21, 3f
    mov x0, x21
    bl _CFRelease
3:  cbz x20, 4f
    mov x0, x20
    bl _CFRelease
4:  cmp w23, #0
    cset w0, eq
    b 9f
8:  mov w0, #0
9:  LEAVE
    ret

// Format description of VP9 or AV1: the configuration box as MP4 stores it, and
// colors from the stream, or from the container where the stream has none.
// -> w0 0 or an error, w1 full range
describe:
    ENTER 32
    ADR x19, checker
    ADR x20, mp4
    ldr w24, [x20, #VM_PRIMARIES]
    ldr w25, [x20, #VM_TRANSFER]
    ldr w26, [x20, #VM_MATRIX]
    ldr x21, [x20, #VM_CONFIG]
    ldr w22, [x20, #VM_CONFIG_BYTES]
    GET w9, _lamp_video_codec
    cmp w9, #VM_AV1
    b.eq 4f
    // VP9. A WebM file has no such box: write one from the first key frame.
    mov w0, #0x3039
    movk w0, #0x7670, lsl #16 // 'vp09' ships with the system but is opt-in
    bl _VTRegisterSupplementalVideoDecoderIfAvailable
    ldr w27, [x19, #VP_FULL_RANGE]
    cbnz x21, 2f
    mov w9, #1 // version 1, no flags
    str w9, [sp]
    ldr w9, [x19, #VP_PROFILE]
    strb w9, [sp, #4]
    ldp w10, w11, [x19, #PK_WIDTH]
    mul w10, w10, w11
    mov w11, #2228224
    cmp w10, w11
    mov w9, #41
    mov w10, #51
    csel w9, w9, w10, ls
    strb w9, [sp, #5]
    ldr w9, [x19, #PK_DEPTH]
    lsl w9, w9, #4
    orr w9, w9, #2 // 4:2:0
    orr w9, w9, w27
    strb w9, [sp, #6]
    mov w10, #2 // unspecified
    cmp w24, #0
    csel w9, w24, w10, ne
    strb w9, [sp, #7]
    cmp w25, #0
    csel w9, w25, w10, ne
    strb w9, [sp, #8]
    cmp w26, #0
    csel w9, w26, w10, ne
    strb w9, [sp, #9]
    strh wzr, [sp, #10]
    mov x21, sp
    mov w22, #12
    b 3f
2:  cbnz w24, 3f // no color box: its own fields
    ldrb w24, [x21, #7]
    ldrb w25, [x21, #8]
    ldrb w26, [x21, #9]
3:  cmp w26, #0
    mov w9, #2
    ccmp w26, w9, #4, ne
    b.ne 5f
    ldr w9, [x19, #VP_MATRIX] // the frame header names the matrix at least
    ADR x10, vp9_matrices
    ldrb w26, [x10, w9, uxtw]
    b 5f
4:  ldr w27, [x19, #AV_FULL_RANGE]
    ldp w9, w10, [x19, #AV_PRIMARIES]
    ldr w11, [x19, #AV_MATRIX]
    cmp w9, #2
    csel w24, w24, w9, eq
    cmp w10, #2
    csel w25, w25, w10, eq
    cmp w11, #2
    csel w26, w26, w11, eq
5:  mov x0, #0
    mov x1, x21
    mov w2, w22
    bl _CFDataCreate
    mov x21, x0
    GET w9, _lamp_video_codec
    ADR x1, box_vpcc
    ADR x10, box_av1c
    cmp w9, #VM_AV1
    csel x1, x10, x1, eq
    mov x0, #0
    mov w2, #0x0100
    movk w2, #0x0800, lsl #16 // UTF-8
    bl _CFStringCreateWithCString
    mov x22, x0
    bl new_dictionary
    mov x23, x0
    bl new_dictionary
    mov x20, x0
    mov w28, #-1
    cbz x21, 9f
    cbz x22, 9f
    cbz x23, 9f
    cbz x20, 9f
    mov x0, x23
    mov x1, x22
    mov x2, x21
    bl _CFDictionarySetValue
    GOT x1, _kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
    ldr x1, [x1]
    mov x0, x20
    mov x2, x23
    bl _CFDictionarySetValue
    mov w0, w24
    bl _CVColorPrimariesGetStringForIntegerCodePoint
    mov x2, x0
    GOT x1, _kCMFormatDescriptionExtension_ColorPrimaries
    mov w0, w24
    bl set_color
    mov w0, w25
    bl _CVTransferFunctionGetStringForIntegerCodePoint
    mov x2, x0
    GOT x1, _kCMFormatDescriptionExtension_TransferFunction
    mov w0, w25
    bl set_color
    mov w0, w26
    bl _CVYCbCrMatrixGetStringForIntegerCodePoint
    mov x2, x0
    GOT x1, _kCMFormatDescriptionExtension_YCbCrMatrix
    mov w0, w26
    bl set_color
    cbz w27, 6f
    GOT x1, _kCMFormatDescriptionExtension_FullRangeVideo
    ldr x1, [x1]
    GOT x2, _kCFBooleanTrue
    ldr x2, [x2]
    mov x0, x20
    bl _CFDictionarySetValue
6:  GET w9, _lamp_video_codec
    mov w1, #0x3039
    movk w1, #0x7670, lsl #16 // 'vp09'
    mov w10, #0x3031
    movk w10, #0x6176, lsl #16 // 'av01'
    cmp w9, #VM_AV1
    csel w1, w10, w1, eq
    mov x0, #0
    ldp w2, w3, [x19, #PK_WIDTH]
    mov x4, x20
    ADR x5, format
    bl _CMVideoFormatDescriptionCreate
    mov w28, w0
9:  mov x0, x21
    bl release
    mov x0, x22
    bl release
    mov x0, x23
    bl release
    mov x0, x20
    bl release
    mov w0, w28
    mov w1, w27
    LEAVE
    ret

// dictionary x20: key *x1 = string x2, unless code point w0 is not specified
set_color:
    cbz x2, 1f
    cbz w0, 1f
    cmp w0, #2
    b.eq 1f
    ldr x1, [x1]
    mov x0, x20
    b _CFDictionarySetValue
1:  ret

new_dictionary:
    mov x0, #0
    mov x1, #0
    GOT x2, _kCFTypeDictionaryKeyCallBacks
    GOT x3, _kCFTypeDictionaryValueCallBacks
    b _CFDictionaryCreateMutable

release:
    cbz x0, 1f
    b _CFRelease
1:  ret

// Wait for pictures submitted without waiting for each. -> 1, or 0 when any of
// them failed
finish_streaming:
    ENTER
    ADR x19, streaming
    ldr w9, [x19]
    cbz w9, 1f
    str wzr, [x19]
    GET x0, session
    cbz x0, 1f
    bl _VTDecompressionSessionWaitForAsynchronousFrames
1:  ADR x19, in_flight
    str wzr, [x19]
    ADR x19, stream_failed
    ldr w0, [x19]
    str wzr, [x19]
    eor w0, w0, #1
    LEAVE
    ret

// VideoToolbox output callback. An ordinary submission is synchronous, so this
// completes before the submit call returns. Streamed pictures have no output;
// for them (x1 = 1) it may run on another thread, and only counts down and
// records a failure.
decoded_callback:
    ENTER
    cbz x1, 3f
    ADR x9, in_flight
    mov w10, #-1
    ldaddal w10, w10, [x9]
3:  cbz w2, 2f
    mov w9, #1
    PUT w9, stream_failed
    b 1f
2:
    cbz x4, 1f
    mov x0, x4
    bl _CVPixelBufferRetain
    mov x19, x0
    ADR x20, decoded
    ldr x0, [x20]
    str x19, [x20]
    bl _CVPixelBufferRelease
1:  LEAVE
    ret

// Submit the parsed picture. HEVC, VP9 and AV1 packets already have the form
// VideoToolbox takes, including HEVC units of other layers. H.264 sends its slices, with four-byte lengths instead of start codes. The parser's padding after the last slice is not part of a NAL
// unit, whose final byte is never zero. w0=1 streams a picture that only later
// pictures need: no output and no waiting. -> 1/0
submit:
    ENTER 80
    mov w27, w0
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.lo 1f
    ADR x9, packet
    ldp x23, x21, [x9]
    b submit_block
1:  ADR x19, parser
    ldr w20, [x19, #HP_SLICES]
    ldr w9, [x19, #HP_FRAME_BYTES]
    add x21, x9, x20 // each start code grows by one byte
    ADR x22, compressed
    ldp x0, x10, [x22]
    cmp x21, x10
    b.ls 1f
    add x23, x21, #0x10000
    mov x1, x23
    bl _realloc
    cbz x0, 8f
    stp x0, x23, [x22]
1:  mov x23, x0 // destination
    mov x24, x0
    ldr x25, [x19, #HP_BITS_BUFFER]
    mov x26, #HP_SHORTS
    add x26, x19, x26
2:  ldr w9, [x26]
    ldr w10, [x26, #4]
    add x26, x26, #10
    add x1, x25, x9
    add x1, x1, #3
    subs x10, x10, #3
    b.ls 8f
3:  add x11, x1, x10
    ldurb w11, [x11, #-1]
    cbnz w11, 4f
    subs x10, x10, #1
    b.ne 3b
    b 8f
4:  rev w11, w10
    str w11, [x24], #4
    mov x0, x24
    mov x2, x10
    add x24, x24, x10
    bl _memcpy
    subs w20, w20, #1
    b.ne 2b
    sub x21, x24, x23
submit_block:
    stp xzr, xzr, [sp, #16]
    add x9, sp, #16
    str x9, [sp]
    mov x0, #0
    mov x1, x23
    mov x2, x21
    GOT x3, _kCFAllocatorNull
    ldr x3, [x3]
    mov x4, #0
    mov x5, #0
    mov x6, x21
    mov w7, #0
    cbz w27, 1f
    mov x1, #0 // a streamed picture owns its bytes
    mov x3, #0
    mov w7, #1 // allocate now
1:  bl _CMBlockBufferCreateWithMemoryBlock
    mov w20, #0
    cbnz w0, 7f
    cbz w27, 1f
    mov x0, x23
    ldr x1, [sp, #16]
    mov x2, #0
    mov x3, x21
    bl _CMBlockBufferReplaceDataBytes
    cbnz w0, 7f
1:
    str x21, [sp, #32]
    add x9, sp, #24
    str x9, [sp]
    mov x0, #0
    ldr x1, [sp, #16]
    GET x2, format
    mov x3, #1
    mov x4, #0
    mov x5, #0
    mov x6, #1
    add x7, sp, #32
    bl _CMSampleBufferCreateReady
    cbnz w0, 7f
    PUT xzr, decoded
    GET x0, session
    ldr x1, [sp, #24]
    mov w9, #3 // asynchronous, without output
    cmp w27, #0
    csel w2, wzr, w9, eq
    mov w3, w27
    cbz w27, 1f
    ADR x9, in_flight
    mov w10, #1
    ldaddal w10, w10, [x9]
1:
    add x4, sp, #40
    bl _VTDecompressionSessionDecodeFrame
    cbnz w0, 7f
    cbz w27, 1f
    mov w20, #1
    PUT w20, streaming
    b 7f
1:  bl finish_streaming // earlier references must have decoded too
    cbz w0, 7f
    GET x9, decoded
    cmp x9, #0
    cset w20, ne
7:  ldr x0, [sp, #24]
    cbz x0, 5f
    bl _CFRelease
5:  ldr x0, [sp, #16]
    cbz x0, 6f
    bl _CFRelease
6:  mov w0, w20
    b 9f
8:  mov w0, #0
9:  LEAVE
    ret

// Decode until the next visible picture in display order. The previous one is
// released. -> 1 (_lamp_video_picture and its times), 0 end, -1 input failure,
// -2 decoder failure. Failures stick until rewind or close. With a nonzero
// _lamp_video_deadline (host ns) it may also return 2: call again to continue.
// It then stops after the picture that passes the deadline, and never waits for
// streamed pictures.
FN _lamp_video_next
    ENTER
    GET w0, failure
    cbnz w0, next_return
    ADR x19, parser
    ADR x20, queue
    ADR x21, queue_count
next_loop:
    GET w9, _lamp_video_cancel
    cbnz w9, next_input_bad
    ldr w22, [x21]
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.lo 1f
    bl due_picture
    mov x23, x0
    cbnz x0, next_take
    GET w9, pending
    cbnz w9, next_parsed_ready
    GET w9, at_end
    cbz w9, next_more
    cbnz w22, next_input_bad // every queued picture has its turn before the end
    b next_drain
1:  ldr w9, [x19, #HP_MAX_REORDER]
    cmp w22, w9
    b.hi next_pop
    GET w9, at_end
    cbnz w9, next_drain
    GET w9, pending
    cbnz w9, next_parsed_ready
next_more:
    bl next_parsed
    cmp w0, #2
    b.eq next_loop
    tbnz w0, #31, next_input_bad
    cbnz w0, 1f
    mov w9, #1
    PUT w9, at_end
    b next_drain
1:  bl check_packet
    cbz w0, next_input_bad
    mov w9, #1
    PUT w9, pending
next_parsed_ready:
    // A new coding epoch waits until the old one has been shown, unless its
    // IDR picture says the old output is not wanted.
    cbz w22, next_decode
    GET w9, _lamp_video_codec
    cmp w9, #VM_HEVC
    b.hs next_decode
    ldr x9, [x19, #HP_EPOCH]
    ldr x10, [x20, #VQ_EPOCH]
    cmp x9, x10
    b.eq next_decode
    ldr w9, [x19, #HP_FRAME_NAL]
    cmp w9, #5
    b.ne next_pop
    ldr w9, [x19, #HP_FRAME_NOOUTPUT]
    cbz w9, next_pop
2:  sub w22, w22, #1
    add x9, x20, x22, lsl #6
    ldr x0, [x9, #VQ_BUFFER]
    bl _CVPixelBufferRelease
    str w22, [x21]
    cbnz w22, 2b
next_decode:
    // Before a seek target, skip what nothing refers to and stream the rest.
    mov w25, #0
    GET w26, _lamp_video_codec
    cmp w26, #VM_HEVC
    b.lo 3f
    GET w9, undecodable
    cbz w9, 3f
    mov w25, #1
    b 2f
3:  GET x9, skip_until
    cbz x9, 1f
    ADR x10, packet
    ldp x11, x12, [x10, #PACKET_SHOW]
    add x11, x11, x12
    cmp x11, x9
    b.gt 1f
    mov w25, #1
    ldr w9, [x19, #HP_FRAME_REF]
    ADR x10, checker
    ldr w10, [x10, #PK_FLAGS]
    mvn w10, w10
    and w10, w10, #PK_DISPOSABLE
    cmp w26, #VM_HEVC
    csel w9, w10, w9, hs
    cbz w9, 2f
1:  GET x9, _lamp_video_deadline
    cbz x9, 4f
    GET w9, in_flight
    mov w10, #STREAM_DEPTH-1
    cmp w25, #0
    csel w10, wzr, w10, eq // a wanted picture comes after all of them
    cmp w9, w10
    b.gt next_yield // the parsed picture stays pending
4:  mov w0, w25
    bl submit
    cbz w0, next_decoder_bad
2:  PUT wzr, pending
    mov x23, #1 // not H.264: one epoch, ordered by the container's index
    ADR x9, packet
    ldr w24, [x9, #PACKET_INDEX]
    cmp w26, #VM_HEVC
    b.hs 5f
    ldr x23, [x19, #HP_EPOCH]
    ldrsw x24, [x19, #HP_OUTPUT_POC]
    // Output order may never step back within an epoch.
    GET w9, have_order
    cbz w9, 3f
    GET x9, last_epoch
    cmp x23, x9
    b.lo next_input_bad
    b.hi 3f
    ADR x9, last_poc
    ldrsw x9, [x9]
    cmp x24, x9
    b.le next_input_bad
3:  mov w9, #0
4:  cmp w9, w22
    b.hs 5f
    add x10, x20, x9, lsl #6
    ldrsw x11, [x10, #VQ_POC]
    cmp x11, x24
    b.eq next_input_bad
    add w9, w9, #1
    b 4b
5:  cmp w22, #VQ_CAPACITY
    b.hs next_input_bad
    add x10, x20, x22, lsl #6
    str x23, [x10, #VQ_EPOCH]
    str w24, [x10, #VQ_POC]
    ADR x11, packet
    GET w12, _lamp_video_timed
    cbz w12, 6f
    ldr w12, [x11, #PACKET_FLAGS]
    orr w12, w12, w25, lsl #1 // a skipped picture is hidden and has no buffer
6:  str w12, [x10, #VQ_FLAGS]
    ldp x12, x13, [x11, #PACKET_SHOW]
    stp x12, x13, [x10, #VQ_SHOW]
    ADR x11, decoded
    ldr x12, [x11]
    str xzr, [x11]
    str x12, [x10, #VQ_BUFFER]
    add w22, w22, #1
    str w22, [x21]
    GET x23, _lamp_video_deadline
    cbz x23, next_loop
    mov w0, #8 // CLOCK_UPTIME_RAW
    bl _clock_gettime_nsec_np
    cmp x0, x23
    b.lo next_loop
next_yield:
    mov w0, #2
    b next_return
next_drain:
    cbnz w22, next_pop
    ADR x19, _lamp_video_picture
    ldr x0, [x19]
    bl _CVPixelBufferRelease
    str xzr, [x19]
    mov w0, #0
    b next_return
next_pop: // one epoch is queued; take its lowest picture order count
    mov x23, x20
    ldrsw x9, [x20, #VQ_POC]
    mov w10, #1
7:  cmp w10, w22
    b.hs 8f
    add x11, x20, x10, lsl #6
    ldrsw x12, [x11, #VQ_POC]
    cmp x12, x9
    csel x23, x11, x23, lt
    csel x9, x12, x9, lt
    add w10, w10, #1
    b 7b
8:
next_take: // x23 = the queued picture whose turn it is
    ldp x9, x10, [x23, #VQ_EPOCH]
    PUT x9, last_epoch
    PUT w10, last_poc
    mov w9, #1
    PUT w9, have_order
    ldr w24, [x23, #VQ_FLAGS]
    ldr x25, [x23, #VQ_BUFFER]
    ldp x26, x27, [x23, #VQ_SHOW]
    sub w22, w22, #1
    str w22, [x21]
    add x9, x20, x22, lsl #6
    ldp x10, x11, [x9]
    stp x10, x11, [x23]
    ldp x10, x11, [x9, #16]
    stp x10, x11, [x23, #16]
    ldr x10, [x9, #32]
    str x10, [x23, #32]
    tbz w24, #1, 9f // hidden preroll/postroll only feeds later references
    mov x0, x25
    bl _CVPixelBufferRelease
    b next_loop
9:  GET w9, _lamp_video_timed
    cbz w9, 10f
    GET w9, have_time
    cbz w9, 10f
    GET x9, _lamp_video_show
    cmp x26, x9
    b.ge 10f
    mov x0, x25
    bl _CVPixelBufferRelease
    b next_input_bad
10: mov w9, #1
    PUT w9, have_time
    PUT x26, _lamp_video_show
    PUT x27, _lamp_video_show_duration
    ADR x9, _lamp_video_picture
    ldr x0, [x9]
    str x25, [x9]
    bl _CVPixelBufferRelease
    ADR x9, _lamp_video_outputs
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    mov w0, #1
    b next_return
next_input_bad:
    mov w0, #-1
    b 11f
next_decoder_bad:
    mov w0, #-2
11: PUT w0, failure
next_return:
    LEAVE
    ret

// The queued picture that comes next in the container's presentation order, for
// every codec but H.264. w22 = queued. Empty samples, and those before the starting picture, have no
// turn. A picture not decoded yet keeps its turn. -> x0 item, or 0
due_picture:
    ADR x9, mp4
    ldr x10, [x9, #VM_SORT]
    ldr w11, [x9, #VM_COUNT]
    ldr x12, [x9, #VM_RECORDS]
    ADR x13, next_rank
    ldr w14, [x13]
    GET w15, first_index
    cmn w15, #1
    b.eq 4f
1:  cmp w14, w11
    b.hs 4f
    ldr w1, [x10, x14, lsl #2]
    cmp w1, w15
    b.lo 5f
    mov w2, #VM_RECORD_BYTES
    umaddl x2, w1, w2, x12
    ldr w2, [x2, #12]
    tst w2, #VM_EMPTY
    b.ne 5f
    ADR x0, queue
    mov w2, w22
2:  cbz w2, 4f
    ldr w3, [x0, #VQ_POC]
    cmp w3, w1
    b.eq 3f
    add x0, x0, #VQ_ITEM
    sub w2, w2, #1
    b 2b
3:  add w14, w14, #1
    str w14, [x13]
    ret
4:  str w14, [x13]
    mov x0, #0
    ret
5:  add w14, w14, #1
    b 1b

// The container packet's epoch and display interval, as the shared reader
// documents them. -> 1 consistent
check_packet:
    GET w9, _lamp_video_timed
    cbz w9, 2f
    ADR x9, packet
    ldr x10, [x9, #PACKET_EPOCH]
    cbz x10, 1f
    PUT x10, external_epoch
    ldr x10, [x9, #PACKET_DURATION]
    cmp x10, #0
    b.le 1f
    ldr w11, [x9, #PACKET_FLAGS]
    tst w11, #~7 // empty samples are skipped by the source
    b.ne 1f
    ldp x12, x13, [x9, #PACKET_SHOW]
    tbnz x12, #63, 1f
    tbnz x13, #63, 1f
    adds x12, x12, x13
    b.vs 1f
    cmp x13, #0 // hidden exactly when the interval is empty
    cset w12, eq
    ubfx w11, w11, #1, #1
    cmp w11, w12
    b.ne 1f
2:  mov w0, #1
    ret
1:  mov w0, #0
    ret

// Origin of the visible picture on one axis. VideoToolbox trims the right and
// bottom to the SPS crop but may leave the left/top offset to us, with the
// pixels kept as documented extended pixels beyond the buffer's nominal size.
// buffer size x0, extended before x1/after x2, visible w3, crop offset w4
// -> x0 origin, or -1
crop_origin:
    subs x9, x4, x1
    b.lo 1f
    add x10, x9, w3, uxtw
    add x11, x0, x2
    cmp x10, x11
    b.hi 1f
    mov x0, x9
    ret
1:  cmp x0, w3, uxtw // already cropped into its own storage
    csinv x0, xzr, xzr, eq
    ret

// Copy the current picture's visible NV12, or P010 for ten bits, into
// destination, whose capacity is _lamp_video_picture_bytes. -> bytes, or 0
FN _lamp_video_copy
    ENTER 48
    mov x19, x0
    GET w9, _lamp_video_depth
    cmp w9, #8
    cset w28, ne // log2 of bytes per sample
    GET x20, _lamp_video_picture
    cbz x20, 8f
    mov x0, x20
    mov x1, #1
    bl _CVPixelBufferLockBaseAddress
    cbnz w0, 8f
    mov x21, #0
    mov x0, x20
    bl _CVPixelBufferGetPlaneCount
    cmp x0, #2
    b.ne 7f
    ADR x22, geometry
    mov x0, x20
    mov x1, sp
    add x2, sp, #8
    add x3, sp, #16
    add x4, sp, #24
    bl _CVPixelBufferGetExtendedPixels // left, right, top, bottom
    mov x0, x20
    bl _CVPixelBufferGetWidth
    ldp x1, x2, [sp]
    ldr w3, [x22]
    ldr w4, [x22, #16]
    bl crop_origin
    tbnz x0, #63, 7f
    mov x23, x0
    mov x0, x20
    bl _CVPixelBufferGetHeight
    ldp x1, x2, [sp, #16]
    ldr w3, [x22, #4]
    ldr w4, [x22, #20]
    bl crop_origin
    tbnz x0, #63, 7f
    mov x24, x0
    mov x25, #0 // plane
1:  mov x0, x20
    mov x1, x25
    bl _CVPixelBufferGetBaseAddressOfPlane
    mov x26, x0
    mov x0, x20
    mov x1, x25
    bl _CVPixelBufferGetBytesPerRowOfPlane
    mov x27, x0
    lsr w9, w24, w25 // chroma has half the rows, interleaved UV
    madd x26, x9, x27, x26
    lsl x9, x23, x28
    add x26, x26, x9
    ldr w9, [x22, #4]
    add w9, w9, w25 // VP9 and AV1 allow odd sizes; chroma rounds up
    lsr w9, w9, w25
    str x9, [sp]
2:  mov x0, x19
    mov x1, x26
    ldr w2, [x22]
    add w2, w2, w25
    bic w2, w2, w25
    lsl x2, x2, x28
    add x19, x19, x2
    add x21, x21, x2
    add x26, x26, x27
    bl _memcpy
    ldr x9, [sp]
    subs x9, x9, #1
    str x9, [sp]
    b.ne 2b
    add x25, x25, #1
    cmp x25, #2
    b.lo 1b
7:  mov x0, x20
    mov x1, #1
    bl _CVPixelBufferUnlockBaseAddress
    mov x0, x21
    b 9f
8:  mov x0, #0
9:  LEAVE
    ret

// *{visible width, height, coded width, height}
FN _lamp_video_size
    ADR x9, geometry
    ldp w10, w11, [x9]
    ldp w12, w13, [x9, #8]
    stp w10, w11, [x0]
    stp w12, w13, [x0, #8]
    ret

// -> bytes of one visible NV12 or P010 picture
FN _lamp_video_picture_bytes
    ADR x9, geometry
    ldp w10, w11, [x9]
    umull x0, w10, w11
    add w10, w10, #1
    and w10, w10, #~1
    add w11, w11, #1
    lsr w11, w11, #1
    umaddl x0, w10, w11, x0
    GET w9, _lamp_video_depth
    cmp w9, #8
    cset w9, ne
    lsl x0, x0, x9
    ret

// -> 1 when VideoToolbox reports a hardware decoder, else 0
FN _lamp_video_hardware
    ENTER 16
    str xzr, [sp]
    GET x0, session
    cbz x0, 1f
    GOT x1, _kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder
    ldr x1, [x1]
    mov x2, #0
    mov x3, sp
    bl _VTSessionCopyProperty
    cbnz w0, 1f
    ldr x0, [sp]
    cbz x0, 1f
    GOT x9, _kCFBooleanTrue
    ldr x9, [x9]
    cmp x0, x9
    cset w19, eq
    bl _CFRelease
    mov w0, w19
    b 2f
1:  mov w0, #0
2:  LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
box_vpcc: .asciz "vpcC"
box_av1c: .asciz "av1C"
.section __TEXT,__const
vp9_matrices: .byte 0, 6, 1, 6, 7, 9, 0, 0 // VP9 color_space -> CICP matrix
.p2align 2
container_boxes: // ftyp moov mdat free skip wide uuid pdin sidx styp
    .ascii "ftypmoovmdatfreeskipwideuuidpdinsidxstyp"
    .long 0

.data
.p2align 3
checker_opens: .quad _hevc_open, _vp9_open, _av1_open // from VM_HEVC on
checker_packets: .quad _hevc_packet, _vp9_packet, _av1_packet
.globl _lamp_video_picture, _lamp_video_show, _lamp_video_show_duration, _lamp_video_end
.globl _lamp_video_inputs, _lamp_video_outputs, _lamp_video_cancel, _lamp_video_timed
.globl _lamp_video_codec, _lamp_video_depth, _lamp_video_rotation, _lamp_video_deadline
_lamp_video_picture: .quad 0
_lamp_video_show: .quad 0
_lamp_video_show_duration: .quad 0
_lamp_video_end: .quad 0
_lamp_video_inputs: .quad 0
_lamp_video_outputs: .quad 0
view: .quad 0
view_bytes: .quad 0
compressed: .quad 0, 0 // buffer, capacity
format: .quad 0
session: .quad 0
decoded: .quad 0
external_epoch: .quad 0
skip_until: .quad 0 // 0 outside a seek
_lamp_video_deadline: .quad 0 // 0: never yield
last_epoch: .quad 0
geometry: .long 0, 0, 0, 0, 0, 0, 0, 0 // visible w/h, coded w/h, crop left/top, timing
last_poc: .long 0
queue_count: .long 0
at_end: .long 0
pending: .long 0
failure: .long 0
have_order: .long 0
streaming: .long 0
stream_failed: .long 0
in_flight: .long 0 // streamed pictures not finished yet
have_time: .long 0
_lamp_video_cancel: .long 0
_lamp_video_timed: .long 0
_lamp_video_codec: .long 0 // a VM_CODEC value while open
_lamp_video_depth: .long 0 // bits per sample
_lamp_video_rotation: .long 0 // clockwise degrees to display
next_rank: .long 0 // not H.264: presentation position to show next
first_index: .long 0 // decode position where decoding started, -1 before that
drop_leading: .long 0 // since the last random access picture
undecodable: .long 0 // this picture
.bss
.p2align 6
parser: .zero HP_BYTES
mp4: .zero VM_BYTES
packet: .zero 80
.p2align 6
checker: .zero PK_BYTES
set_pointers: .zero HV_MAX_SETS * 8
set_sizes: .zero HV_MAX_SETS * 8
.p2align 6
queue: .zero VQ_CAPACITY * VQ_ITEM
