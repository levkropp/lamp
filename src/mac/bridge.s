// Native Apple ABI -> shared decoder ABI. One decoder instance, one owner thread.
.include "mac.inc"
.include "abi.inc"

// The audio decoder, the video reader/parser and a clock reader may each run on
// a different thread, so each has its own guarded private stack.
FN _lamp_init
    ENTER
    ADR x0, _lamp_stack_top
    bl make_stack
    cbz w0, 1f
    ADR x0, _lamp_video_stack_top
    bl make_stack
    cbz w0, 1f
    ADR x0, _lamp_clock_stack_top
    bl make_stack
    cbz w0, 1f
    ADR x0, _lamp_sync_stack_top
    bl make_stack
1:  LEAVE
    ret

make_stack:
    ENTER
    mov x20, x0
    ldr x9, [x20]
    cbnz x9, 4f
    mov x0, #0
    mov x1, #0x1000000
    mov w2, #3
    mov w3, #0x1002
    mov w4, #-1
    mov x5, #0
    bl _mmap
    cmn x0, #1
    b.eq 1f
    mov x19, x0
    mov x1, #16384
    mov w2, #0
    bl _mprotect
    cbnz w0, 2f
    mov x9, #0x1000000
    add x9, x19, x9
    str x9, [x20]
4:
    mov w0, #1
    b 3f
2:  mov x0, x19
    mov x1, #0x1000000
    bl _munmap
1:  mov w0, #0
3:  LEAVE
    ret

// AAPCS integer arguments x0-x7 become RCX/RDX/R8/R9 and Windows stack args.
// Translated SIMD registers do not alias AAPCS's saved d8-d15 (x87 does).
.macro BRIDGE name, stack=_lamp_stack_top
FN _\name
    ENTER 192
    stp q8, q9, [sp]
    stp q10, q11, [sp, #32]
    stp q12, q13, [sp, #64]
    stp q14, q15, [sp, #96]
    stp x0, x1, [sp, #128]
    stp x2, x3, [sp, #144]
    stp x4, x5, [sp, #160]
    stp x6, x7, [sp, #176]
    ADR x9, \stack
    ldr x28, [x9]
    sub x28, x28, #64
    stp x4, x5, [x28, #32]
    stp x6, x7, [x28, #48]
    mov x5, x3
    mov x4, x2
    mov x2, x1
    mov x3, x0
    .ifc \name,op_celt_renormalize
    ins v2.s[0], v0.s[0]
    .endif
    // Trailing float arguments: Apple passes the first in s0; the decoder
    // convention expects the fourth in XMM3 and a seventh on its stack.
    .ifc \name,spx_noise_decode
    ins v3.s[0], v0.s[0]
    .endif
    .ifc \name,spx_bw_lpc
    ins v3.s[0], v0.s[0]
    .endif
    .ifc \name,spx_lsp_interpolate
    str s0, [x28, #48]
    .endif
    .ifc \name,resample_open
    cbz x4, Lresample_native_none\@
    ADR x9, native_resample_source
    str x4, [x9]
    ADR x4, mac_resample_source
Lresample_native_none\@:
    .endif
    XCALL \name
    mov x0, x8
    ldp q8, q9, [sp]
    ldp q10, q11, [sp, #32]
    ldp q12, q13, [sp, #64]
    ldp q14, q15, [sp, #96]
    LEAVE
    ret
.endm

BRIDGE decoder_open
BRIDGE decoder_read
BRIDGE decoder_seek
BRIDGE decoder_close

// The public resampler bridge accepts an Apple ABI source callback. Internal
// translated queue/chain callbacks already use the private convention.
FN mac_resample_source
    WIN_ENTER
    mov x0, x3
    mov w1, w2
    ADR x9, native_resample_source
    ldr x9, [x9]
    blr x9
    WIN_LEAVE

// These leaf getters return several private-ABI registers. Give native callers
// explicit output pointers; the generic C bridges remain single-result calls.
// lamp_tag_info(index, uint32_t *length) -> UTF-8 pointer.
FN _lamp_tag_info
    ENTER
    mov x19, x1
    mov x3, x0
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL tags_get
    str w2, [x19]
    mov x0, x8
    LEAVE
    ret

// lamp_cover_info(uint64_t *bytes, uint32_t *kind) -> borrowed image pointer.
FN _lamp_cover_info
    ENTER
    mov x19, x0
    mov x20, x1
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL cover_get
    str x2, [x19]
    str w4, [x20]
    mov x0, x8
    LEAVE
    ret

// Integer-only helpers with additional private-ABI results.
// lamp_parse_time(text, uint64_t *milliseconds) -> 1 for a valid time.
FN _lamp_parse_time
    ENTER
    mov x19, x1
    mov x3, x0
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL parse_time
    cset w0, hs // the private x86 carry is the inverse of ARM C
    str x8, [x19]
    LEAVE
    ret

// lamp_playlist_expand(paths, count, uint32_t *expanded_count) -> paths.
FN _lamp_playlist_expand
    ENTER
    mov x19, x2
    mov x3, x0
    mov w2, w1
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL playlist_expand
    str w2, [x19]
    mov x0, x8
    LEAVE
    ret

// lamp_queue_heard(frame, uint64_t *boundary) -> signed file index.
FN _lamp_queue_heard
    ENTER
    mov x19, x1
    mov x3, x0
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL queue_heard
    str x2, [x19]
    mov w0, w8
    LEAVE
    ret

// command, heard index, milliseconds, seek seconds, *start milliseconds.
// Navigation opens a decoder, so preserve the native SIMD callee-saved bank.
FN _lamp_queue_navigate
    ENTER 128
    stp q8, q9, [sp]
    stp q10, q11, [sp, #32]
    stp q12, q13, [sp, #64]
    stp q14, q15, [sp, #96]
    mov x19, x4
    mov x5, x3
    mov x4, x2
    mov x2, x1
    mov x3, x0
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL queue_navigate
    str x2, [x19]
    mov w0, w8
    ldp q8, q9, [sp]
    ldp q10, q11, [sp, #32]
    ldp q12, q13, [sp, #64]
    ldp q14, q15, [sp, #96]
    LEAVE
    ret

// text, end, key, *milliseconds, *heard length -> borrowed heard path, or NULL.
FN _lamp_resume_find
    ENTER
    mov x19, x3
    mov x20, x4
    mov x4, x2
    mov x2, x1
    mov x3, x0
    ADR x9, _lamp_stack_top
    ldr x28, [x9]
    sub x28, x28, #32
    XCALL resume_find
    cbz w8, 1f
    str x2, [x19]
    str w5, [x20]
    mov x0, x4
    b 2f
1:  mov x0, #0
2:  LEAVE
    ret

.data
.p2align 3
.globl _lamp_stack_top, _lamp_video_stack_top, _lamp_clock_stack_top, _lamp_sync_stack_top
_lamp_stack_top: .quad 0
_lamp_video_stack_top: .quad 0
_lamp_clock_stack_top: .quad 0
_lamp_sync_stack_top: .quad 0
native_resample_source: .quad 0
