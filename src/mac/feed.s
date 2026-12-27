// The decoder thread. While it runs it alone uses video.s, whose translated code
// has a private stack for one thread. The window's thread asks for a position and
// takes finished pictures; it waits only when told to.
.include "mac.inc"

.equ RING, 3 // finished pictures waiting here, beside those already taken
.equ ITEM, 24 // buffer, show ns, duration ns

.macro GET reg, name
    ADR x16, \name
    ldr \reg, [x16]
.endm
.macro PUT reg, name
    ADR x16, \name
    str \reg, [x16]
.endm
.macro LOCK
    ADR x0, mutex
    bl _pthread_mutex_lock
.endm
.macro UNLOCK
    ADR x0, mutex
    bl _pthread_mutex_unlock
.endm

// After _lamp_video_open: start the thread, idle until the first seek. -> 1/0
FN _lamp_feed_start
    ENTER
    ADR x0, mutex
    mov x1, #0
    bl _pthread_mutex_init
    cbnz w0, 8f
    ADR x0, work
    mov x1, #0
    bl _pthread_cond_init
    ADR x0, ready
    mov x1, #0
    bl _pthread_cond_init
    PUT xzr, wanted
    PUT xzr, current
    PUT wzr, stopping
    PUT wzr, count
    mov w9, #1
    PUT w9, ended
    ADR x0, thread
    mov x1, #0
    ADR x2, decode
    mov x3, #0
    bl _pthread_create
    cbnz w0, 8f
    mov w0, #1
    PUT w0, running
    b 9f
8:  mov w0, #0
9:  LEAVE
    ret

// Before _lamp_video_close: end the thread and release what it had ready.
FN _lamp_feed_stop
    ENTER
    GET w9, running
    cbz w9, 9f
    LOCK
    mov w9, #1
    PUT w9, stopping
    PUT w9, _lamp_video_interrupt
    ADR x0, work
    bl _pthread_cond_signal
    UNLOCK
    GET x0, thread
    mov x1, #0
    bl _pthread_join
    PUT wzr, running
    PUT wzr, _lamp_video_interrupt
    bl discard
    ADR x0, work
    bl _pthread_cond_destroy
    ADR x0, ready
    bl _pthread_cond_destroy
    ADR x0, mutex
    bl _pthread_mutex_destroy
9:  LEAVE
    ret

// Continue at x0 ns. Whatever was being decoded for an earlier position is
// abandoned. Returns at once.
FN _lamp_feed_seek
    ENTER
    mov x19, x0
    LOCK
    PUT x19, target
    ADR x9, wanted
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    mov w9, #1
    PUT w9, _lamp_video_interrupt
    PUT wzr, ended
    bl discard
    ADR x0, work
    bl _pthread_cond_signal
    UNLOCK
    LEAVE
    ret

// *{buffer, show, duration}, wait for it (1/0) -> w0 1 a picture, now owned by the
// caller, 0 no more, 2 not ready yet. w1 is then _lamp_video_next's failure, or
// -3 when the position could not be reached, or 0.
FN _lamp_feed_take
    ENTER
    mov x19, x0
    mov w20, w1
    LOCK
1:  GET w9, count
    cbnz w9, 3f
    GET w9, ended
    cbnz w9, 4f
    mov w21, #2
    cbz w20, 5f
    ADR x0, ready
    ADR x1, mutex
    bl _pthread_cond_wait
    b 1b
3:  ADR x10, items // oldest first; three at most
    ldp x11, x12, [x10]
    stp x11, x12, [x19]
    ldr x11, [x10, #16]
    str x11, [x19, #16]
    ldp x11, x12, [x10, #ITEM]
    stp x11, x12, [x10]
    ldp x11, x12, [x10, #(ITEM + 16)]
    stp x11, x12, [x10, #16]
    ldp x11, x12, [x10, #(ITEM + 32)]
    stp x11, x12, [x10, #32]
    sub w9, w9, #1
    PUT w9, count
    ADR x0, work
    bl _pthread_cond_signal
    mov w21, #1
    b 5f
4:  mov w21, #0
5:  GET w22, failure
    UNLOCK
    mov w0, w21
    cmp w21, #0
    csel w1, w22, wzr, eq
    LEAVE
    ret

discard: // the ring; the caller holds the lock or has ended the thread
    ENTER
    GET w19, count
    PUT wzr, count
    ADR x20, items
1:  cbz w19, 2f
    sub w19, w19, #1
    ldr x0, [x20], #ITEM
    bl _CVPixelBufferRelease
    b 1b
2:  LEAVE
    ret

// The thread. Decoding and seeking run unlocked.
decode:
    ENTER
    ADR x0, thread_name
    bl _pthread_setname_np
    mov w0, #0x21 // user interactive: a late picture is a visible fault
    mov w1, #0
    bl _pthread_set_qos_class_self_np
    LOCK
decode_next:
    GET w9, stopping
    cbnz w9, decode_end
    GET x19, wanted
    GET x9, current
    cmp x9, x19
    b.ne decode_seek
    GET w9, ended
    GET w10, count
    cmp w10, #RING
    cset w10, hs
    orr w9, w9, w10
    cbz w9, decode_picture
    ADR x0, work
    ADR x1, mutex
    bl _pthread_cond_wait
    b decode_next
decode_seek:
    PUT x19, current
    PUT wzr, _lamp_video_interrupt
    PUT wzr, failure
    GET x20, target
    UNLOCK
    bl _objc_autoreleasePoolPush
    mov x21, x0
    mov x0, x20
    bl _lamp_video_seek
    mov w22, w0
    mov x0, x21
    bl _objc_autoreleasePoolPop
    LOCK
    cbnz w22, decode_next
    mov w22, #-3
    b decode_ended
decode_picture:
    UNLOCK
    bl _objc_autoreleasePoolPush
    mov x21, x0
    bl _lamp_video_next
    mov w22, w0
    mov x23, #0
    cmp w22, #1
    b.ne 1f
    GET x0, _lamp_video_picture
    bl _CVPixelBufferRetain
    mov x23, x0
1:  mov x0, x21
    bl _objc_autoreleasePoolPop
    LOCK
    cmp w22, #2 // interrupted: see what for
    b.eq decode_next
    cmp w22, #1
    b.ne decode_ended
    GET x9, wanted
    cmp x9, x19
    b.ne 2f // for a position no longer wanted
    ADR x10, items
    ADR x11, count
    ldr w12, [x11]
    mov w13, #ITEM
    umaddl x10, w12, w13, x10
    add w12, w12, #1
    str w12, [x11]
    GET x13, _lamp_video_show
    GET x14, _lamp_video_show_duration
    stp x23, x13, [x10]
    str x14, [x10, #16]
    ADR x0, ready
    bl _pthread_cond_signal
    b decode_next
2:  mov x0, x23
    bl _CVPixelBufferRelease
    b decode_next
decode_ended: // w22 = 0 at the end, or why
    GET x9, wanted
    cmp x9, x19
    b.ne decode_next
    PUT w22, failure
    mov w9, #1
    PUT w9, ended
    ADR x0, ready
    bl _pthread_cond_signal
    b decode_next
decode_end:
    UNLOCK
    mov x0, #0
    LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
thread_name: .asciz "LAMP video decoder"
.data
.p2align 3
thread: .quad 0
target: .quad 0
wanted: .quad 0 // the newest request
current: .quad 0 // the one being worked on
running: .long 0
stopping: .long 0
ended: .long 0
failure: .long 0
count: .long 0
.bss
.p2align 4
mutex: .zero 64
work: .zero 48 // for the thread: a request, room or the end
ready: .zero 48 // for the taker
items: .zero (RING + 1) * ITEM // the last one only ever moves down
