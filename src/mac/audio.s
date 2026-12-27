// Native ARM64 Core Audio playback. AudioQueue owns the buffer callback thread;
// AppKit never decodes during playback. Three bounded float PCM buffers.
.include "mac.inc"
.include "abi.inc"
.include "layouts.inc"
.equ FRAMES, 2048
.equ BYTES, FRAMES * 8

FN _lamp_audio_init
    ENTER
    ADR x0, mutex
    mov x1, #0
    bl _pthread_mutex_init
    LEAVE
    ret

FN _lamp_stop
    ENTER
    bl suspend_callbacks
    ADR x19, queue
    ldr x0, [x19]
    cbz x0, 1f
    mov w1, #1
    bl _AudioQueueStop
    ldr x0, [x19]
    mov w1, #1
    bl _AudioQueueDispose
    str xzr, [x19]
1:  ADR x9, clock_epoch
    ldr x9, [x9]
    cbz x9, 5f
    ADR x0, clock
    mov w1, #AC_STOPPED // refused after an ended or failed generation
    bl _audio_clock_status
5:  bl _decoder_close
    ADR x9, _queue_announce
    str xzr, [x9]
    ADR x19, _lamp_paths
    ldr x0, [x19]
    bl _lamp_free_paths
    str xzr, [x19]
    ADR x19, entry_frames
    ldr x0, [x19]
    bl _free
    str xzr, [x19]
    ADR x9, _lamp_count
    str wzr, [x9]
    ADR x9, _lamp_rate
    str wzr, [x9]
    ADR x9, _lamp_index
    mov w10, #-1
    str w10, [x9]
    ADR x9, _lamp_frames
    str xzr, [x9]
    ADR x9, heard_output
    str xzr, [x9]
    ADR x9, _lamp_state
    str wzr, [x9]
    ADR x9, _lamp_eof
    str wzr, [x9]
    ADR x9, _lamp_position
    str xzr, [x9]
    LEAVE
    ret

// Single-path compatibility entry used by AppKit and existing lifecycle tests.
FN _lamp_play
    ENTER 16
    str x0, [sp]
    mov x0, sp
    mov w1, #1
    mov x2, #0
    bl _lamp_play_list
    LEAVE
    ret

// paths, count, start milliseconds. The native copy happens before stopping,
// so callers may safely pass paths borrowed from the current session.
FN _lamp_play_list
    ENTER
    mov w23, #-1
    mov w24, #0
    b play_list

// Already expanded paths, count, start milliseconds, initial index (-1 first).
// The caller retains its list; this session still owns a separate copy. The
// first playable file sets the rate before a saved later entry is opened.
FN _lamp_play_prepared
    ENTER
    mov w23, w3
    mov w24, #1
play_list:
    mov x22, x2
    ADR x9, _lamp_resumed
    str wzr, [x9]
    ADR x9, _lamp_error
    str wzr, [x9]
    ADR x9, _lamp_decode_error
    str wzr, [x9]
    bl _lamp_copy_paths
    mov x21, x0
    cbz x21, audio_fail
    bl _lamp_stop
    mov x19, x21
    cbnz w24, play_paths_ready
    mov x0, x21
    ldr w1, [x21, #-16]
    bl _lamp_prepare_paths
    mov x19, x0
    mov x0, x21
    bl _lamp_free_paths
    cbz x19, audio_fail
play_paths_ready:
    ADR x9, _lamp_paths
    str x19, [x9]
    ldr w20, [x19, #-16]
    ADR x9, _lamp_count
    str w20, [x9]
    mov x0, x20
    mov w1, #8
    bl _calloc
    cbz x0, audio_fail
    ADR x9, entry_frames
    str x0, [x9]
    ADR x9, _queue_announce
    ADR x10, mac_queue_note
    str x10, [x9]
    mov x0, x19
    mov w1, w20
    bl _queue_begin
    cbz w0, play_decode_fail
    tbnz w23, #31, 3f
    ADR x9, _queue_index
    ldr w9, [x9]
    cmp w23, w9
    b.eq 1f
    mov w0, w23
    bl _queue_goto
    cbz w0, play_decode_fail
    ADR x9, _queue_index
    ldr w9, [x9]
    cmp w23, w9
    csel x22, x22, xzr, eq // a skipped saved file cannot offset its successor
1:  cset w10, eq
    ADR x9, _lamp_resumed
    str w10, [x9]
    ADR x9, _lamp_resumed_ms
    str x22, [x9]
    b 3f
play_decode_fail:
    ADR x9, decode_error
    ldr w10, [x9]
    cmp w10, #0
    mov w11, #1
    csel w10, w10, w11, ne
    ADR x9, _lamp_decode_error
    str w10, [x9]
    b audio_fail
3:
    ADR x9, _queue_rate
    ldr w10, [x9]
    ADR x9, _lamp_rate
    str w10, [x9]
    bl note_first_entry
    mov x0, x22
    bl _queue_start
    ADR x9, _queue_output
    ldr x10, [x9]
    ADR x9, heard_output
    str x10, [x9]
    bl begin_clock
    ADR x19, format
    ADR x9, _lamp_rate
    ldr w9, [x9]
    ucvtf d0, w9
    str d0, [x19]
    mov x0, x19
    ADR x1, audio_callback
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov w5, #0
    ADR x6, queue
    bl _AudioQueueNewOutput
    cbnz w0, audio_fail
    ADR x20, buffers
    mov x21, #0
1:  ADR x9, queue
    ldr x0, [x9]
    mov w1, #BYTES
    add x2, x20, x21, lsl #3
    bl _AudioQueueAllocateBuffer
    cbnz w0, audio_fail
    ldr x0, [x20, x21, lsl #3]
    bl fill_buffer
    cbnz w0, audio_fail
    add x21, x21, #1
    cmp x21, #3
    b.lo 1b
    bl update_heard
    ADR x9, queue
    ldr x0, [x9]
    mov w1, #1 // kAudioQueueParam_Volume
    ADR x9, _lamp_volume
    ldr s0, [x9]
    bl _AudioQueueSetParameter
    cbnz w0, audio_fail
    ldr x9, [x20]
    ldr w10, [x9, #16]
    cbz w10, audio_empty
    ADR x9, transport_reset
    str wzr, [x9]
    mov w10, #2 // a movie prepares both streams before either starts
    ADR x9, _lamp_start_paused
    ldr w9, [x9]
    cbnz w9, 4f
    ADR x9, queue
    ldr x0, [x9]
    mov x1, #0
    bl _AudioQueueStart
    cbnz w0, audio_fail
    mov w10, #1
4:  ADR x9, _lamp_state
    str w10, [x9]
    mov w0, #1
    b 2f
audio_empty:
    bl publish_finished
    mov w0, #1
    b 2f
audio_fail:
    ADR x9, _lamp_error
    cmp w0, #0
    mov w10, #-1
    csel w0, w0, w10, ne
    str w0, [x9]
    bl _lamp_stop
    ADR x9, _lamp_state
    mov w10, #4
    str w10, [x9]
    mov w0, #0
2:  LEAVE
    ret

// fill_buffer(buffer) -> OSStatus. Decode errors are reported after the queued
// PCM drains, so a bad later file cannot discard an earlier file's tail.
fill_buffer:
    ENTER
    mov x19, x0
    ldr x0, [x19, #8] // mAudioData
    mov w1, #FRAMES
    bl _queue_read
    cbz w0, 1f
    lsl w9, w0, #3
    str w9, [x19, #16] // mAudioDataByteSize
    ADR x9, queue
    ldr x0, [x9]
    mov x1, x19
    mov w2, #0
    mov x3, #0
    bl _AudioQueueEnqueueBuffer
    cbnz w0, 3f
    ldr w1, [x19, #16]
    lsr x1, x1, #3
    ADR x9, clock_submitted
    ldr x10, [x9]
    add x10, x10, x1
    str x10, [x9]
    ADR x0, clock
    mov x2, x1
    bl _audio_clock_submit
    b 2f
1:  str wzr, [x19, #16]
    ADR x9, _lamp_eof
    mov w10, #1
    str w10, [x9]
    ADR x9, decode_error
    ldr w10, [x9]
    ADR x9, _lamp_decode_error
    str w10, [x9]
2:  mov w0, #0
3:  LEAVE
    ret

audio_callback:
    ENTER
    mov x19, x2
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, transport_reset
    ldr w9, [x9]
    cbnz w9, 3f
    ldr w9, [x19, #16]
    lsr x9, x9, #3
    ADR x10, heard_output
    ldr x11, [x10]
    add x11, x11, x9
    str x11, [x10]
    mov x0, x19
    bl fill_buffer
    cbz w0, 1f
    ADR x9, _lamp_error
    str w0, [x9]
    ADR x9, _lamp_state
    mov w10, #4
    str w10, [x9]
1:  bl update_heard
    ADR x9, _lamp_eof
    ldr w20, [x9]
    ADR x0, mutex
    bl _pthread_mutex_unlock
    cbz w20, 2f
    ADR x9, queue
    ldr x0, [x9]
    mov w1, #0 // drain queued buffers; never dispose from the callback
    bl _AudioQueueStop
    b 2f
3:  ADR x0, mutex
    bl _pthread_mutex_unlock
2:  LEAVE
    ret

// Stop/reset returns discarded buffers through the callback. They must not
// advance the cursor or enqueue new PCM during a transport transition.
suspend_callbacks:
    ENTER
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, transport_reset
    mov w10, #1
    str w10, [x9]
    ADR x0, mutex
    bl _pthread_mutex_unlock
    LEAVE
    ret

FN _lamp_pause
    ENTER
    ADR x19, _lamp_state
    ldr w20, [x19]
    ADR x9, queue
    ldr x0, [x9]
    cbz x0, 3f
    cmp w20, #1
    b.ne 1f
    // A paused queue reports a rounded-up time, so keep the last running one.
    bl observe_clock
    ADR x9, queue
    ldr x0, [x9]
    bl _AudioQueuePause
    cbnz w0, 3f
    mov w0, #AC_PAUSED
    bl set_clock_state
    mov w20, #2
    b 2f
1:  cmp w20, #2
    b.ne 3f
    mov x1, #0
    bl _AudioQueueStart
    cbnz w0, 3f
    mov w20, #1
2:  str w20, [x19]
3:  LEAVE
    ret

FN _lamp_set_volume
    ENTER
    fmov s1, wzr
    fmov s2, #1.0
    fmax s0, s0, s1
    fmin s0, s0, s2
    ADR x9, _lamp_volume
    str s0, [x9]
    ADR x9, queue
    ldr x0, [x9]
    cbz x0, 1f
    mov w1, #1
    bl _AudioQueueSetParameter
1:  LEAVE
    ret

FN _lamp_seek
    ENTER 16
    mov w25, #0
    mov x19, x0
    b reposition

// Shared navigation commands: next, previous, relative seek, replay, chapters.
// Sample the heard entry and position together after callback refills stop.
FN _lamp_navigate
    ENTER 16
    mov w25, w0
    mov w26, w1
    mov x19, #0
reposition:
    ADR x9, _lamp_error
    str wzr, [x9]
    ADR x9, queue
    ldr x0, [x9]
    cbz x0, 4f
    ADR x9, _lamp_state
    ldr w20, [x9]
    bl suspend_callbacks
    ADR x9, queue
    ldr x0, [x9]
    mov w1, #1
    bl _AudioQueueStop
    cbnz w0, 11f
    ADR x9, queue
    ldr x0, [x9]
    bl _AudioQueueReset
    cbnz w0, 11f
    ADR x0, mutex
    bl _pthread_mutex_lock
    bl update_heard
    cbnz w25, navigate
    ADR x9, _lamp_index
    ldr w0, [x9]
    tbnz w0, #31, 9f
    bl _queue_goto
    cbz w0, 9f
    bl note_first_entry
    bl _queue_frames
    cbz x0, 7f
    cmp x19, x0
    csel x19, x19, x0, lo
7:  mov x0, x19
    bl _queue_seek
    mov x23, x0
5:  subs x24, x19, x23
    b.ls 6f
    mov x1, #FRAMES
    cmp x24, x1
    csel x1, x24, x1, lo
    ADR x0, seek_pcm
    bl _queue_read
    cbz w0, 6f
    add x23, x23, x0
    b 5b
6:
    b prime_position
navigate:
    mov w0, w25
    ADR x9, _lamp_index
    ldr w1, [x9]
    ADR x9, _lamp_position
    ldr x2, [x9]
    mov x9, #1000
    mul x2, x2, x9
    ADR x9, _lamp_rate
    ldr w9, [x9]
    udiv x2, x2, x9
    mov w3, w26
    mov x4, sp
    bl _lamp_queue_navigate
    cbz w0, navigation_end
    bl note_first_entry
    ldr x0, [sp]
    bl _queue_start
prime_position:
    ADR x9, _queue_output
    ldr x10, [x9]
    ADR x9, heard_output
    str x10, [x9]
    ADR x9, _lamp_eof
    str wzr, [x9]
    ADR x9, _lamp_decode_error
    str wzr, [x9]
    bl begin_clock
    ADR x21, buffers
    mov x22, #0
1:  ldr x0, [x21, x22, lsl #3]
    bl fill_buffer
    cbnz w0, 10f
    add x22, x22, #1
    cmp x22, #3
    b.lo 1b
    bl update_heard
    ADR x9, transport_reset
    str wzr, [x9]
    ADR x0, mutex
    bl _pthread_mutex_unlock
    ldr x9, [x21]
    ldr w9, [x9, #16]
    cbz w9, 12f
    b 8f
12:
    bl publish_finished
    b 4f
8:
    cmp w20, #2
    b.eq 4f
    ADR x9, queue
    ldr x0, [x9]
    mov x1, #0
    bl _AudioQueueStart
    cbnz w0, 11f
    ADR x9, _lamp_state
    mov w10, #1
    str w10, [x9]
    b 4f
navigation_end:
    ADR x9, decode_error
    ldr w10, [x9]
    ADR x9, _lamp_decode_error
    str w10, [x9]
    ADR x9, _lamp_eof
    mov w10, #1
    str w10, [x9]
    bl publish_finished
    ADR x0, mutex
    bl _pthread_mutex_unlock
    b 4f
9:  mov w0, #-1
10: ADR x9, _lamp_error
    str w0, [x9]
3:  ADR x0, mutex
    bl _pthread_mutex_unlock
    bl _lamp_stop
    ADR x9, _lamp_state
    mov w10, #4
    str w10, [x9]
    b 4f
11: ADR x9, _lamp_error
    str w0, [x9]
    bl _lamp_stop
    ADR x9, _lamp_state
    mov w10, #4
    str w10, [x9]
4:  LEAVE
    ret

// Change the policy under the callback lock. If decoding already reached EOF,
// tick restarts the list after submitted audio drains, like the other engines.
FN _lamp_toggle_repeat
    ENTER
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, _queue_repeat
    ldr w19, [x9]
    eor w19, w19, #1
    str w19, [x9]
    ADR x0, mutex
    bl _pthread_mutex_unlock
    mov w0, w19
    LEAVE
    ret

// Atomic heard-file/time snapshot for opt-in resume. Paths remain owned by the
// session until stop; callers retain their own path list across that stop.
FN _lamp_snapshot
    ENTER
    mov x19, x0
    mov w20, #-1
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, _lamp_state
    ldr w9, [x9]
    sub w9, w9, #1
    cmp w9, #1
    b.hi 1f
    bl update_heard
    ADR x9, _lamp_index
    ldr w20, [x9]
    tbnz w20, #31, 1f
    ADR x9, _lamp_position
    ldr x0, [x9]
    ADR x9, _lamp_rate
    ldr w1, [x9]
    bl _lamp_frames_to_ms
    str x0, [x19]
1:  ADR x0, mutex
    bl _pthread_mutex_unlock
    mov w0, w20
    LEAVE
    ret

// floor(frames * 1000 / rate), saturating without an overflowing product.
FN _lamp_frames_to_ms
    cbz w1, 2f
    mov w1, w1
    udiv x2, x0, x1
    msub x3, x2, x1, x0
    mov x4, #1000
    mul x3, x3, x4
    udiv x3, x3, x1
    umulh x5, x2, x4
    cbnz x5, 1f
    mul x0, x2, x4
    adds x0, x0, x3
    b.cs 1f
    ret
1:  mov x0, #-1
    ret
2:  mov x0, #0
    ret

FN _lamp_tick
    ENTER 32
    ADR x9, _lamp_state
    ldr w9, [x9]
    cmp w9, #1
    b.ne 2f // A paused queue is also not running; it has not finished.
    ADR x9, queue
    ldr x0, [x9]
    cbz x0, 2f
    ADR x9, _lamp_eof
    ldr w9, [x9]
    cbz w9, 2f
    mov w1, #0x726e
    movk w1, #0x6171, lsl #16 // kAudioQueueProperty_IsRunning = 'aqrn'
    mov x2, sp
    add x3, sp, #8
    mov w9, #4
    str w9, [x3]
    bl _AudioQueueGetProperty
    cbnz w0, 2f
    ldr w9, [sp]
    cbnz w9, 2f
    ADR x9, _lamp_state
    ldr w10, [x9]
    cmp w10, #4
    b.eq 2f
    ADR x9, _lamp_decode_error
    ldr w10, [x9]
    cbnz w10, 1f
    ADR x9, _queue_repeat
    ldr w10, [x9]
    cbz w10, 1f
    ADR x9, heard_output
    ldr x10, [x9]
    cbz x10, 1f // an empty list cannot create a restart loop
    mov w0, #4
    mov w1, #0
    bl _lamp_navigate
    b 2f
1:
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, clock_submitted // everything submitted has been played
    ldr x1, [x9]
    ADR x0, clock
    mov w2, #AC_ENDED
    bl _audio_clock_observe
    ADR x0, mutex
    bl _pthread_mutex_unlock
    bl publish_finished
2:  ADR x9, _lamp_state
    ldr w0, [x9]
    LEAVE
    ret

// A new clock generation at the heard position, before its first submission.
// Called with exclusive ownership; positions count from the heard entry.
begin_clock:
    ENTER 32
    bl update_heard
    ADR x9, clock_submitted
    stp xzr, xzr, [x9] // submitted, consumed
    ADR x9, clock_epoch
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    ADR x11, _lamp_position
    ldr x11, [x11]
    stp x10, x11, [sp]
    ADR x9, _lamp_rate
    ldr w9, [x9]
    stp x9, xzr, [sp, #16] // rate, mode 0, reserved
    ADR x0, clock
    mov x1, sp
    bl _audio_clock_begin
    LEAVE
    ret

// Map Core Audio's playback time onto submitted frames. Only the transport
// owner calls this; the device query stays outside the callback lock.
observe_clock:
    ENTER 80
    ADR x9, _lamp_state
    ldr w9, [x9]
    cmp w9, #1
    b.ne 2f
    ADR x9, queue
    ldr x0, [x9]
    cbz x0, 2f
    mov x1, #0
    mov x2, sp
    mov x3, #0
    bl _AudioQueueGetCurrentTime
    cbnz w0, 2f // not started yet
    ldr d0, [sp]
    fcvtzs x19, d0 // negative until the first sample is due; NaN gives zero
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x9, clock_submitted
    ldp x10, x11, [x9]
    cmp x19, x10
    csel x19, x19, x10, lt
    cmp x19, x11
    csel x19, x19, x11, gt
    str x19, [x9, #8]
    ADR x0, clock
    mov x1, x19
    mov w2, #0
    bl _audio_clock_observe
    ADR x0, mutex
    bl _pthread_mutex_unlock
2:  LEAVE
    ret

set_clock_state:
    ENTER
    mov w19, w0
    ADR x0, mutex
    bl _pthread_mutex_lock
    ADR x0, clock
    mov w1, w19
    bl _audio_clock_status
    ADR x0, mutex
    bl _pthread_mutex_unlock
    LEAVE
    ret

// *40-byte snapshot {generation, ns, state, 0, frames, rate, 0} -> 1/0. See
// docs/audio-clock.md; positions are heard media time of the current entry.
FN _lamp_clock
    ENTER
    mov x19, x0
    bl observe_clock
    ADR x0, clock
    mov x1, x19
    bl _audio_clock_read
    LEAVE
    ret

publish_finished:
    mov w0, #3
    ADR x9, _lamp_decode_error
    ldr w10, [x9]
    cbz w10, 1f
    mov w0, #4
    ADR x9, _lamp_error
    str w10, [x9]
1:  ADR x9, _lamp_state
    str w0, [x9]
    ret

// First opens suppress queue_announce. Called with exclusive stack ownership.
note_first_entry:
    ENTER
    bl _queue_frames
    ADR x9, _queue_index
    ldr w9, [x9]
    ADR x10, entry_frames
    ldr x10, [x10]
    str x0, [x10, x9, lsl #3]
    LEAVE
    ret

FN mac_queue_note
    WIN_ENTER
    XCALL queue_frames
    ADR x9, _queue_index
    ldr w9, [x9]
    ADR x10, entry_frames
    ldr x10, [x10]
    str x8, [x10, x9, lsl #3]
    mov w0, #0
    WIN_LEAVE

// Derive the visible file-relative cursor from consumed queue frames. Called
// under the mutex, or while callbacks are suspended during open/seek.
update_heard:
    ENTER 16
    ADR x9, heard_output
    ldr x19, [x9]
    mov x0, x19
    mov x1, sp
    bl _lamp_queue_heard
    tbnz w0, #31, 1f
    ADR x9, _lamp_index
    str w0, [x9]
    ADR x9, entry_frames
    ldr x9, [x9]
    ldr x10, [x9, x0, lsl #3]
    ADR x9, _lamp_frames
    str x10, [x9]
    ldr x10, [sp]
    sub x19, x19, x10
    ADR x9, _lamp_position
    str x19, [x9]
1:  LEAVE
    ret

.data
.p2align 3
format:
    .double 48000
    .long 0x6c70636d, 9, 8, 1, 8, 2, 32, 0
queue: .quad 0
buffers: .quad 0, 0, 0
entry_frames: .quad 0
clock_epoch: .quad 0
clock_submitted: .quad 0 // frames in this generation, then the consumed ones
    .quad 0
heard_output: .quad 0
.globl _lamp_paths, _lamp_count, _lamp_index, _lamp_frames, _lamp_rate, _lamp_decode_error
.globl _lamp_resumed, _lamp_resumed_ms // requested initial entry opened, and its start
_lamp_paths: .quad 0
_lamp_frames: .quad 0
_lamp_resumed_ms: .quad 0
_lamp_count: .long 0
_lamp_index: .long -1
_lamp_rate: .long 0
_lamp_decode_error: .long 0
_lamp_resumed: .long 0
.globl _lamp_start_paused
_lamp_start_paused: .long 0
.p2align 3
.globl _lamp_position, _lamp_state, _lamp_eof, _lamp_volume, _lamp_error
_lamp_position: .quad 0
_lamp_state: .long 0
_lamp_eof: .long 0
_lamp_volume: .float 0.7
_lamp_error: .long 0
transport_reset: .long 1
.bss
.p2align 3
mutex: .zero 64
.p2align 6
clock: .zero AC_BYTES
.p2align 4
seek_pcm: .zero BYTES
