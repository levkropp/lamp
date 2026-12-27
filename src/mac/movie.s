// Synchronized playback: pictures from video.s, scheduled by the shared bounded
// queue against the engine's heard audio position. A movie without playable
// audio, or whose audio ends first, continues on the host clock. Everything here
// runs on one thread, which also owns the audio transport. While a movie is open
// feed.s decodes on another one.
.include "mac.inc"
.include "layouts.inc"

.equ AHEAD, 4 // pictures kept in the schedule, beside those the feed holds
.equ LATE_NS, 20000000
.equ SEEK_FIND, 1
.equ SEEK_FILL, 2
.equ MOVIE_CLOSED, 0
.equ MOVIE_PLAYING, 1
.equ MOVIE_PAUSED, 2
.equ MOVIE_FINISHED, 3
.equ MOVIE_FAILED, 4

.macro GET reg, name
    ADR x16, \name
    ldr \reg, [x16]
.endm
.macro PUT reg, name
    ADR x16, \name
    str \reg, [x16]
.endm

// path -> 0 ready and paused at the start, 1 input error, 2 decoder error
FN _lamp_movie_open
    ENTER
    mov x19, x0
    bl _lamp_movie_close
    mov x0, x19
    mov w1, #0
    bl _lamp_video_open
    cbnz w0, 9f
    GET w9, _lamp_video_timed
    cbnz w9, 3f
    mov x0, x19 // an elementary stream has no index: count its pictures
    mov w1, #1
    bl _lamp_video_open
    cbnz w0, 9f
3:  ADR x0, scheduler
    mov w1, #(LATE_NS & 0xffff)
    movk w1, #(LATE_NS >> 16), lsl #16
    bl _video_sync_init
    PUT xzr, movie_epoch
    GET w9, _lamp_video_timed
    cbz w9, 1f // Annex B carries no audio
    mov w20, #1
    PUT w20, _lamp_start_paused
    mov x0, x19
    bl _lamp_play
    PUT wzr, _lamp_start_paused
    PUT w0, movie_audio
    cbnz w0, 1f
    bl _lamp_stop // no supported audio track: video on the host clock
    PUT wzr, _lamp_error
    PUT wzr, _lamp_decode_error
1:  bl measure_period
    bl _lamp_feed_start
    cbnz w0, 1f
    bl _lamp_stop
    bl _lamp_movie_close
    mov w0, #2
    b 9f
1:  GET w9, _lamp_video_timed
    cbnz w9, 4f
    GET x0, _lamp_video_inputs
    bl nominal_time
    PUT x0, _lamp_movie_end
4:  GET w9, movie_audio
    cbz w9, 2f
    GET x9, _lamp_frames // the movie lasts as long as its longer stream
    GET w10, _lamp_rate
    mov x11, #0xca00
    movk x11, #0x3b9a, lsl #16
    udiv x12, x9, x10
    msub x13, x12, x10, x9
    mul x13, x13, x11
    udiv x13, x13, x10
    madd x12, x12, x11, x13
    PUT x12, _lamp_movie_end
2:  mov w9, #MOVIE_PAUSED
    PUT w9, _lamp_movie_state
    mov x0, #0
    bl _lamp_movie_seek
    GET w9, _lamp_movie_state
    mov w0, #0
    cmp w9, #MOVIE_FAILED
    b.ne 9f
    bl _lamp_movie_close
    mov w0, #2
9:  LEAVE
    ret

FN _lamp_movie_close
    ENTER
    GET w9, _lamp_movie_state
    cbz w9, 1f
    bl drain
    bl drop_passed
    PUT wzr, _lamp_movie_seeking
    PUT wzr, target_queued
    bl _lamp_stop
1:  bl _lamp_feed_stop
    bl _lamp_video_close
    ADR x19, _lamp_movie_picture
    ldr x0, [x19]
    bl _CVPixelBufferRelease
    str xzr, [x19]
    PUT wzr, movie_audio
    PUT wzr, _lamp_movie_state
    PUT wzr, video_ended
    PUT wzr, audio_moved
    PUT xzr, _lamp_movie_time
    PUT xzr, _lamp_movie_end
    PUT wzr, audio_done
    PUT xzr, _lamp_movie_presented
    PUT xzr, _lamp_movie_dropped
    LEAVE
    ret

// Release every scheduled picture.
drain:
    ENTER 32
1:  ADR x0, scheduler
    mov x1, sp
    bl _video_sync_drain
    cmp w0, #1
    b.ne 2f
    ldr x0, [sp, #16]
    bl _CVPixelBufferRelease
    b 1b
2:  LEAVE
    ret

// Annex B: the nominal picture period from the SPS, or 24 per second.
measure_period:
    ENTER 16
    mov x0, sp
    bl _lamp_video_timing
    ldp w10, w9, [sp] // time scale, ticks
    cbz w9, 1f
    cbnz w10, 2f
1:  mov w9, #1
    mov w10, #48
2:  mov x11, #0x9400 // 2e9: a picture lasts two ticks
    movk x11, #0x7735, lsl #16
    mul x9, x9, x11
    udiv x11, x9, x10
    msub x9, x11, x10, x9
    ADR x12, period
    stp x11, x9, [x12]
    str x10, [x12, #16]
    LEAVE
    ret

// picture index -> its nominal time in ns
nominal_time:
    ADR x9, period
    ldp x10, x11, [x9]
    ldr x12, [x9, #16]
    mul x11, x0, x11
    udiv x11, x11, x12
    madd x0, x0, x10, x11
    ret

// Schedule at most x0 more decoded pictures, up to the queue's target, waiting for
// them (w1=1) or not. A stream error ends the video after the pictures already
// decoded. -> 2 when the next one is not ready yet, else 0
fill:
    ENTER 64
    mov x19, x0
    mov w24, w1
    ADR x20, scheduler
1:  cbz x19, 9f
    sub x19, x19, #1
    ldr w9, [x20, #VS_COUNT]
    cmp w9, #AHEAD
    b.hs 9f
    GET w9, video_ended
    cbnz w9, 9f
    add x0, sp, #32
    mov w1, w24
    bl _lamp_feed_take
    cmp w0, #1
    b.eq 2f
    cmp w0, #2
    b.eq 8f
    mov w9, #1
    PUT w9, video_ended
    PUT w1, _lamp_movie_error
    b 9f
2:  ldr x23, [sp, #32]
    ldp x21, x22, [sp, #40]
    GET w9, _lamp_video_timed
    cbnz w9, 4f
3:  ADR x9, picture_index
    ldr x0, [x9]
    add x22, x0, #1
    str x22, [x9]
    bl nominal_time
    mov x21, x0
    mov x0, x22
    bl nominal_time
    sub x22, x0, x21
4:  stp x21, x22, [sp]
    GET x9, movie_epoch
    stp x23, x9, [sp, #16]
    add x9, x21, x22
    GET x10, _lamp_movie_end
    cmp x9, x10
    b.le 5f
    PUT x9, _lamp_movie_end
5:  mov x0, x20
    mov x1, sp
    bl _video_sync_push
    cmp w0, #1
    b.eq 1b
    mov x0, x23 // refused: ownership stays here
    bl _CVPixelBufferRelease
    b 1b
9:  mov w0, #0
8:  LEAVE
    ret

// *{epoch, ns, state, 0} in the scheduler's terms. Media time never steps back
// within an epoch, including the audio-to-host handover.
read_clock:
    ENTER 48
    mov x19, x0
    GET x20, _lamp_movie_time
    mov w21, #VS_PAUSED
    GET w9, _lamp_movie_state
    cmp w9, #MOVIE_PLAYING
    b.ne 4f
    GET w9, movie_audio
    cbz w9, 2f
    mov x0, sp
    bl _lamp_clock
    mov w21, #VS_STARVED
    cbz w0, 4f
    ldr x9, [sp, #8]
    ldr w21, [sp, #16]
    cmp x9, x20
    csel x20, x9, x20, gt
    GET w9, _lamp_state // finished, or failed on the device
    cmp w9, #3
    b.hs 3f
    cmp w21, #AC_ENDED
    b.lo 4f
3:  PUT wzr, movie_audio // the audio is over: go on from its end
    mov w9, #1
    PUT w9, audio_done
    PUT x20, host_base
    bl host_now
    PUT x0, host_anchor
    mov w21, #VS_RUNNING
    b 4f
2:  bl host_now
    GET x9, host_anchor
    sub x0, x0, x9
    GET x9, host_base
    add x0, x0, x9
    cmp x0, x20
    csel x20, x0, x20, gt
    mov w21, #VS_RUNNING
4:  PUT x20, _lamp_movie_time
    GET x9, movie_epoch
    stp x9, x20, [x19]
    stp w21, wzr, [x19, #16]
    LEAVE
    ret

host_now:
    ENTER
    mov w0, #8 // CLOCK_UPTIME_RAW
    bl _clock_gettime_nsec_np
    LEAVE
    ret

// -> nanoseconds until the next picture or the end is due, from 1 to 100 ms.
// Lets a window sleep between pictures instead of polling every refresh.
FN _lamp_movie_wait
    ENTER
    GET w9, _lamp_movie_seeking
    mov x0, #0x4240
    movk x0, #0xf, lsl #16
    cbnz w9, 9f
    ADR x9, scheduler
    ldr w10, [x9, #VS_COUNT]
    GET x11, _lamp_movie_end
    cbz w10, 2f
    ldr x11, [x9, #VS_HEADER] // the queue is ordered by presentation time
    b 1f
2:  GET w12, video_ended // nothing to show until the decoder catches up
    cbz w12, 9f
1:  GET x12, _lamp_movie_time
    sub x0, x11, x12
    mov x9, #0x4240 // 1 ms
    movk x9, #0xf, lsl #16
    cmp x0, x9
    csel x0, x0, x9, gt
    mov x10, #100
    mul x9, x9, x10
    cmp x0, x9
    csel x0, x0, x9, lt
9:  LEAVE
    ret

// Advance to the current time -> 1 when _lamp_movie_picture changed. Call once
// per display refresh.
FN _lamp_movie_tick
    ENTER 32
    mov w23, #0
    GET w9, _lamp_movie_seeking
    cbz w9, 2f
    mov w0, #1
    bl seek_work
    mov w23, w0
    b 9f
2:  GET w9, _lamp_movie_state
    cmp w9, #MOVIE_PLAYING
    b.ne 9f
    GET w9, movie_audio
    cbz w9, 1f
    bl _lamp_tick
1:  mov x0, sp
    bl read_clock
    mov x0, sp
    bl advance
    mov w23, w0
    // Finished once the last picture's interval and the audio are over.
    GET w9, video_ended
    cbz w9, 9f
    GET w9, movie_audio
    cbnz w9, 9f
    ADR x9, scheduler
    ldr w9, [x9, #VS_COUNT]
    cbnz w9, 9f
    GET x9, _lamp_movie_time
    GET x10, _lamp_movie_end
    cmp x9, x10
    b.lt 9f
    PUT x10, _lamp_movie_time
    mov w9, #MOVIE_FINISHED
    GET w10, _lamp_movie_error
    mov w11, #MOVIE_FAILED
    cmp w10, #0
    csel w9, w9, w11, eq
    PUT w9, _lamp_movie_state
9:  mov w0, w23
    LEAVE
    ret

// Show or drop everything due on the clock at x0, then decode ahead.
// -> 1 when the picture changed
advance:
    ENTER 48
    mov x19, x0
    mov w23, #0
    mov w22, #64 // bounded catch-up after a stall
2:  ADR x0, scheduler
    mov x1, x19
    mov x2, sp
    bl _video_sync_select
    cmp w0, #VS_PRESENT
    b.eq 3f
    cmp w0, #VS_DROP
    b.eq 4f
    cmp w0, #VS_EMPTY
    b.ne 5f
    GET w9, video_ended
    cbnz w9, 5f
    mov x0, #1
    mov w1, #0
    bl fill
    cmp w0, #2 // not decoded yet: the shown picture stays
    b.eq 6f
    subs w22, w22, #1
    b.ne 2b
    b 5f
3:  ldr x0, [sp, #16]
    bl show
    mov w23, #1
    b 5f
4:  ldr x0, [sp, #16]
    bl _CVPixelBufferRelease
    ADR x9, _lamp_movie_dropped
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    subs w22, w22, #1
    b.ne 2b
5:  mov x0, #AHEAD
    mov w1, #0
    bl fill
6:  mov w0, w23
    LEAVE
    ret

// Take ownership of picture x0 as the displayed one.
show:
    ENTER
    ADR x9, _lamp_movie_picture
    ldr x10, [x9]
    str x0, [x9]
    mov x0, x10
    bl _CVPixelBufferRelease
    ADR x9, _lamp_movie_presented
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    LEAVE
    ret

// Play, pause, or replay after the end. During a seek, choose what follows it.
FN _lamp_movie_toggle
    ENTER 32
    GET w9, _lamp_movie_seeking
    cbz w9, 6f
    GET w9, _lamp_movie_state
    eor w9, w9, #(MOVIE_PLAYING ^ MOVIE_PAUSED)
    PUT w9, _lamp_movie_state
    b 9f
6:  GET w9, _lamp_movie_state
    cmp w9, #MOVIE_PLAYING
    b.eq 3f
    cmp w9, #MOVIE_PAUSED
    b.eq 1f
    cmp w9, #MOVIE_FINISHED
    b.ne 9f
    mov w9, #MOVIE_PAUSED
    PUT w9, _lamp_movie_state
    mov x0, #0
    bl _lamp_movie_seek
1:  GET w9, movie_audio
    cbz w9, 2f
    GET w9, audio_moved // stepping moved the picture only
    cbz w9, 4f
    GET x0, _lamp_movie_time
    bl seek_audio
4:  bl _lamp_pause // resumes
2:  GET x9, _lamp_movie_time
    PUT x9, host_base
    bl host_now
    PUT x0, host_anchor
    mov w9, #MOVIE_PLAYING
    PUT w9, _lamp_movie_state
    b 9f
3:  GET w9, movie_audio
    cbz w9, 5f
    bl _lamp_pause
    GET w9, _lamp_state
    cmp w9, #2
    b.ne 9f // it had already ended or failed; the next tick hands over
5:  mov x0, sp
    bl read_clock
    // The frozen time may have just passed another picture: show that one.
    mov w9, #VS_RUNNING
    str w9, [sp, #16]
    mov x0, sp
    bl advance
    mov w9, #MOVIE_PAUSED
    PUT w9, _lamp_movie_state
9:  LEAVE
    ret

// Reposition the audio at x0 ns, leaving it paused.
seek_audio:
    ENTER
    PUT wzr, audio_moved
    GET w9, _lamp_rate
    mov x10, #0xca00
    movk x10, #0x3b9a, lsl #16 // 1e9
    udiv x11, x0, x10 // whole seconds, so the product cannot overflow
    msub x12, x11, x10, x0
    mul x12, x12, x9
    udiv x12, x12, x10
    madd x0, x11, x9, x12
    mov w9, #2
    PUT w9, _lamp_state
    bl _lamp_seek
    LEAVE
    ret

// Move to x0 ns exactly, showing the picture at that time, and keep playing or
// paused. Past the end becomes the end. Returns when it is done.
FN _lamp_movie_seek
    ENTER
    bl seek_begin
    bl seek_complete
    LEAVE
    ret

// The same without blocking: the feed does the work, _lamp_movie_tick collects its
// result and _lamp_movie_wait paces that. Time and state are the requested ones at
// once; the
// old picture stays until the new one is ready. A request during a seek runs
// after it, and only the latest: dragging a timeline keeps showing pictures.
FN _lamp_movie_seek_soon
    ENTER
    GET w9, _lamp_movie_seeking
    cbnz w9, 1f
    bl seek_begin
    b 9f
1:  bl clamp_target
    PUT x0, queued_target
    PUT x0, _lamp_movie_time
    mov w9, #1
    PUT w9, target_queued
9:  LEAVE
    ret

// x0 ns -> within the movie, whose end covers both streams
clamp_target:
    GET x9, _lamp_movie_end
    GET x10, _lamp_video_end
    cmp x9, x10
    csel x9, x9, x10, gt
    PUT x9, _lamp_movie_end
    cmp x0, x9
    csel x0, x0, x9, lt
    cmp x0, #0
    csel x0, x0, xzr, gt
    ret

// Silence the audio and restart the video toward x0 ns. The state becomes
// playing or paused, whichever the finished seek shall resume.
seek_begin:
    ENTER
    GET w20, _lamp_movie_state
    cbz w20, 9f
    bl clamp_target
    mov x19, x0
    cmp w20, #MOVIE_PLAYING
    b.eq 1f
    mov w9, #MOVIE_PAUSED
    PUT w9, _lamp_movie_state
    b 2f
1:  GET w9, _lamp_movie_seeking
    cbnz w9, 2f // already silent
    GET w9, movie_audio
    cbz w9, 2f
    bl _lamp_pause
2:  mov w9, #SEEK_FIND
    PUT w9, _lamp_movie_seeking
    PUT wzr, target_queued
    bl drain
    bl drop_passed
    ADR x9, movie_epoch
    ldr x1, [x9]
    add x1, x1, #1
    str x1, [x9]
    ADR x0, scheduler
    mov x2, x19
    bl _video_sync_epoch
    PUT x19, _lamp_movie_time
    PUT x19, seek_target
    PUT wzr, video_ended
    PUT wzr, _lamp_movie_error
    PUT xzr, picture_index
    mov x0, x19
    bl _lamp_feed_seek
9:  LEAVE
    ret

// Finish every requested seek now.
seek_complete:
    ENTER
1:  GET w9, _lamp_movie_seeking
    cbz w9, 9f
    mov w0, #0
    bl seek_work
    b 1b
9:  LEAVE
    ret

// Continue the seek with the pictures that are ready (w0=1), or to its end (0):
// find the picture, fill the schedule, then restore the audio. -> 1 when the
// picture changed
seek_work:
    ENTER
    GET x23, _lamp_movie_presented
    eor w22, w0, #1 // wait
    GET w9, _lamp_movie_seeking
    cmp w9, #SEEK_FIND
    b.ne 2f
    // The scheduler still seeks this target while a later one is displayed.
    GET x0, seek_target
    mov w1, w22
    bl show_next
    cmp w0, #2
    b.eq 9f
    GET w9, _lamp_movie_error
    cmn w9, #3
    b.ne 1f
    PUT wzr, _lamp_movie_seeking // the position could not be reached
    PUT wzr, target_queued
    mov w9, #MOVIE_FAILED
    PUT w9, _lamp_movie_state
    b 9f
1:
    mov w9, #SEEK_FILL
    PUT w9, _lamp_movie_seeking
    GET w9, target_queued // its pictures ahead would be thrown away
    cbnz w9, 3f
2:  mov x0, #AHEAD
    mov w1, w22
    bl fill
    cmp w0, #2
    b.eq 9f
3:  GET w9, target_queued
    cbz w9, 4f
    GET x0, queued_target
    bl seek_begin
    b 9f
4:  PUT wzr, _lamp_movie_seeking
    // An audio track that had ended plays again from the new position.
    GET w9, audio_done
    GET w10, movie_audio
    orr w9, w9, w10
    PUT w9, movie_audio
    PUT wzr, audio_done
    cbz w9, 5f
    GET x0, _lamp_movie_time
    bl seek_audio
5:  GET w9, _lamp_movie_state
    cmp w9, #MOVIE_PLAYING
    b.ne 9f
    mov w9, #MOVIE_PAUSED
    PUT w9, _lamp_movie_state
    bl _lamp_movie_toggle
9:  GET x9, _lamp_movie_presented // however it was shown
    cmp x9, x23
    cset w0, ne
    LEAVE
    ret

drop_passed:
    ENTER
    ADR x9, passed_picture
    ldr x0, [x9]
    str xzr, [x9]
    bl _CVPixelBufferRelease
    LEAVE
    ret

// Present the next picture at or after time x0, whatever its own; pictures
// that end before it are only decoded, except that the last picture of all
// stays visible under a longer audio track. Waits for them when w1=1. -> 1 shown,
// 0 nothing left, or 2 not ready: call again
show_next:
    ENTER 80
    mov x21, x0
    mov w22, w1
1:  mov x0, #1
    mov w1, w22
    bl fill
    cmp w0, #2
    b.eq 9f
    GET x9, movie_epoch
    stp x9, x21, [sp]
    mov w9, #VS_STEP
    stp w9, wzr, [sp, #16]
    ADR x0, scheduler
    mov x1, sp
    add x2, sp, #24
    bl _video_sync_select
    cmp w0, #VS_PRESENT
    b.eq 3f
    cmp w0, #VS_DROP
    b.eq 2f
    cmp w0, #VS_EMPTY
    b.ne 4f
    GET w9, video_ended
    cbz w9, 1b
4:  ADR x9, passed_picture
    ldr x0, [x9]
    str xzr, [x9]
    cbz x0, 5f
    bl show
5:  mov w0, #0
    b 9f
2:  bl drop_passed
    ldr x9, [sp, #40]
    PUT x9, passed_picture
    b 1b
3:  bl drop_passed
    ldr x0, [sp, #40]
    ldr x19, [sp, #24]
    bl show
    PUT x19, picture_time
    mov w0, #1
9:  LEAVE
    ret

// Pause and show exactly the next picture; time moves to its timestamp. The
// audio follows on resume. -> 1 shown, 0 at the end
FN _lamp_movie_step
    ENTER
    bl seek_complete
    GET w9, _lamp_movie_state
    cmp w9, #MOVIE_PLAYING
    b.ne 1f
    bl _lamp_movie_toggle
    GET w9, _lamp_movie_state
1:  mov w0, #0
    cmp w9, #MOVIE_PAUSED
    b.ne 9f
    GET x0, _lamp_movie_time
    mov w1, #1
    bl show_next
    cbz w0, 9f
    mov x0, #AHEAD
    mov w1, #0
    bl fill
    GET x9, picture_time
    GET x10, _lamp_movie_time
    cmp x9, x10
    csel x9, x9, x10, gt
    PUT x9, _lamp_movie_time
    mov w9, #1
    PUT w9, audio_moved
    mov w0, #1
9:  LEAVE
    ret

.data
.p2align 3
.globl _lamp_movie_picture, _lamp_movie_time, _lamp_movie_end, _lamp_movie_state
.globl _lamp_movie_presented, _lamp_movie_dropped, _lamp_movie_error, _lamp_movie_seeking
_lamp_movie_picture: .quad 0 // owned until the next change
_lamp_movie_time: .quad 0
_lamp_movie_end: .quad 0
_lamp_movie_presented: .quad 0
_lamp_movie_dropped: .quad 0
movie_epoch: .quad 0
host_base: .quad 0
host_anchor: .quad 0
picture_time: .quad 0
passed_picture: .quad 0 // newest one before a seek's target, owned
seek_target: .quad 0
queued_target: .quad 0
picture_index: .quad 0
period: .quad 0, 0, 1 // whole ns, remainder, divisor
_lamp_movie_state: .long 0
_lamp_movie_error: .long 0
_lamp_movie_seeking: .long 0 // 0, SEEK_FIND or SEEK_FILL
target_queued: .long 0
movie_audio: .long 0
audio_done: .long 0
audio_moved: .long 0
video_ended: .long 0
.bss
.p2align 6
scheduler: .zero VS_BYTES
