// --video-play INPUT | --video-check INPUT | --video-decode INPUT NEW.nv12
// (P010 for ten bits; pictures are exported as stored, without rotation),
// matching the Windows commands: one input, a new output, exit status 0/1/2.
// Playback also plays the file's audio. Included by cli.s.
.text

// argc, argv -> -1 when this is not a video command, else the exit status.
cli_video:
    ENTER
    mov x19, x0
    mov x20, x1
    mov x24, #0 // picture
    mov w25, #0 // 1 once a created output has been closed
    cmp x19, #2
    b.lo cv_other
    ldr x21, [x20, #8]
    mov x0, x21
    ADR x1, video_check_opt
    bl _strcmp
    mov x22, #3
    cbz w0, 1f
    mov x0, x21
    ADR x1, video_play_opt
    bl _strcmp
    cbz w0, cv_play
    mov x0, x21
    ADR x1, video_decode_opt
    bl _strcmp
    mov x22, #4
    cbnz w0, cv_other
1:  cmp x19, x22
    b.ne cv_usage
    mov w0, #2 // SIGINT; the reader, parser and this loop poll the flag
    ADR x1, cv_interrupt
    bl _signal
    ldr x0, [x20, #16]
    mov w1, #1
    bl _lamp_video_open
    cbnz w0, cv_open_bad
    bl _lamp_video_picture_bytes
    mov x23, x0
    bl _malloc
    cbz x0, cv_decoder_bad
    mov x24, x0
    cmp x22, #4
    b.ne cv_next
    ldr x0, [x20, #24]
    mov w1, #0xa01 // O_WRONLY | O_CREAT | O_EXCL
    mov w9, #420
    sub sp, sp, #16
    str x9, [sp]
    bl _open
    add sp, sp, #16
    tbnz w0, #31, cv_output_bad
    ADR x9, cv_output
    str w0, [x9]
cv_next:
    bl _lamp_video_next
    cbz w0, cv_done
    cmn w0, #2
    b.eq cv_decoder_bad
    tbnz w0, #31, cv_input_bad
    mov x0, x24
    bl _lamp_video_copy
    cmp x0, x23
    b.ne cv_decoder_bad
    ADR x9, cv_output
    ldr w0, [x9]
    tbnz w0, #31, cv_next
    mov x1, x24
    mov x2, x23
    bl cli_write_all
    cbz w0, cv_output_bad
    b cv_next
cv_done:
    ADR x19, cv_output
    ldr w0, [x19]
    tbnz w0, #31, 2f
    mov w9, #-1
    str w9, [x19]
    bl _close
    mov w25, #1
    cbnz w0, cv_close_bad
2:  sub sp, sp, #96
    add x0, sp, #80
    bl _lamp_video_size
    ldp w9, w10, [sp, #80]
    ldp w11, w12, [sp, #88]
    stp x9, x10, [sp, #24]
    stp x11, x12, [sp, #40]
    ADR x9, _lamp_video_rotation
    ldr w9, [x9]
    ADR x10, _lamp_video_outputs
    ldr x10, [x10]
    stp x9, x10, [sp, #56]
    bl _lamp_video_hardware
    ADR x9, cv_hardware
    ADR x10, cv_software
    cmp w0, #0
    csel x10, x9, x10, ne
    ADR x9, cv_codecs // five bytes each, from VM_AVC on
    ADR x12, _lamp_video_codec
    ldr w12, [x12]
    sub w12, w12, #1
    add w12, w12, w12, lsl #2
    add x9, x9, w12, uxtw
    stp x9, x10, [sp]
    ADR x9, cv_nv12
    ADR x10, cv_p010
    ADR x11, _lamp_video_depth
    ldr w11, [x11]
    cmp w11, #8
    csel x9, x9, x10, eq
    str x9, [sp, #16]
    ADR x0, cv_format
    bl _printf
    add sp, sp, #96
    mov w19, #0
    b cv_finish
cv_open_bad:
    cmp w0, #2
    b.eq cv_decoder_bad
cv_input_bad:
    ADR x0, cv_input_message
    b cv_failed
cv_decoder_bad:
    ADR x0, cv_decoder_message
    b cv_failed
cv_close_bad:
cv_output_bad:
    ADR x0, cv_output_message
cv_failed:
    ADR x9, _lamp_video_cancel
    ldr w9, [x9]
    ADR x10, cv_cancel_message
    cmp w9, #0
    csel x0, x0, x10, eq
    bl _puts
    mov w19, #1
    // Remove only a file this invocation created.
    ADR x21, cv_output
    ldr w0, [x21]
    mvn w9, w0
    cbz w9, 3f
    mov w9, #-1
    str w9, [x21]
    bl _close
    mov w25, #1
3:  cbz w25, cv_finish
    ldr x0, [x20, #24]
    bl _unlink
cv_finish:
    mov x0, x24
    bl _free
    bl _lamp_video_close
    mov w0, w19
    b cv_return
cv_play:
    cmp x19, #3
    b.ne cv_usage
    bl _lamp_audio_init
    ldr x0, [x20, #16]
    fmov d0, xzr
    bl _lamp_movie_window
    cbz w0, cv_return
    ADR x9, cv_input_message
    ADR x10, cv_decoder_message
    ADR x11, cv_window_message
    cmp w0, #2
    csel x9, x9, x10, lo
    csel x0, x9, x11, ls
    bl _puts
    mov w0, #1
    b cv_return
cv_usage:
    ADR x0, usage
    bl _puts
    mov w0, #2
    b cv_return
cv_other:
    mov w0, #-1
cv_return:
    LEAVE
    ret

cv_interrupt:
    ADR x9, _lamp_video_cancel
    mov w10, #1
    str w10, [x9]
    ret

.section __TEXT,__cstring,cstring_literals
video_play_opt: .asciz "--video-play"
video_check_opt: .asciz "--video-check"
video_decode_opt: .asciz "--video-decode"
cv_hardware: .asciz "hardware"
cv_software: .asciz "software"
cv_nv12: .asciz "nv12"
cv_p010: .asciz "p010"
cv_format: .asciz "video=%s backend=videotoolbox decoder=%s format=%s width=%u height=%u coded_width=%u coded_height=%u rotation=%u frames=%llu\n"
cv_input_message: .asciz "Unsupported, malformed or inaccessible video. LAMP plays H.264, HEVC, VP9 and AV1 (MP4/MOV, Matroska/WebM or H.264 Annex B)."
cv_decoder_message: .asciz "VideoToolbox could not decode this video."
cv_window_message: .asciz "No window can be opened in this session."
cv_output_message: .asciz "Cannot create or write video output; existing files are preserved."
cv_cancel_message: .asciz "Video operation cancelled."
// Not C strings: the linker may move those apart.
.section __TEXT,__const
cv_codecs: .ascii "h264\0hevc\0vp9\0\0av1\0\0"
.data
.p2align 2
cv_output: .long -1
