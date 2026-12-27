// One movie window for synchronized playback: AppKit and AVFoundation driven
// through the Objective-C runtime. The frameworks load only when a window is
// wanted, so audio commands keep their startup cost. AVSampleBufferDisplayLayer
// shows each picture at once and handles color, aspect ratio and scaling; the
// shared scheduler alone decides when that is.
.include "mac.inc"

.macro GET reg, name
    ADR x16, \name
    ldr \reg, [x16]
.endm
.macro PUT reg, name
    ADR x16, \name
    str \reg, [x16]
.endm
// Messages by name: selectors register once per call site's string.
.macro SEND text
    stp x0, x2, [sp, #-64]!
    stp x3, x4, [sp, #16]
    stp x5, x6, [sp, #32]
    str x7, [sp, #48]
    stp d0, d1, [sp, #-32]!
    stp d2, d3, [sp, #16]
    LITERAL x0, "\text"
    bl _sel_registerName
    mov x1, x0
    ldp d2, d3, [sp, #16]
    ldp d0, d1, [sp], #32
    ldr x7, [sp, #48]
    ldp x5, x6, [sp, #32]
    ldp x3, x4, [sp, #16]
    ldp x0, x2, [sp], #64
    bl _objc_msgSend
.endm
.macro LITERAL reg, text
    .section __TEXT,__cstring,cstring_literals
Lliteral\@: .asciz "\text"
    .text
    ADR \reg, Lliteral\@
.endm
.macro CLASS text
    LITERAL x0, "\text"
    bl _objc_getClass
.endm
.macro IMPLEMENT text, function, types
    mov x0, x19
    stp x0, xzr, [sp, #-16]!
    LITERAL x0, "\text"
    bl _sel_registerName
    mov x1, x0
    ldp x0, xzr, [sp], #16
    ADR x2, \function
    LITERAL x3, "\types"
    bl _class_addMethod
.endm

// path, close by itself after this many seconds (0 never; tests) -> 0 played,
// 1 input error, 2 decoder error, 3 no window system
FN _lamp_movie_window
    ENTER 64
    mov x19, x0
    str d0, [sp, #56]
    bl _objc_autoreleasePoolPush
    mov x28, x0
    mov x0, x19
    bl _lamp_movie_open
    mov w27, w0
    cbnz w0, 9f
    mov w27, #3
    ADR x0, appkit_path
    mov w1, #2 // RTLD_NOW
    bl _dlopen
    cbz x0, 8f
    ADR x0, avfoundation_path
    mov w1, #2
    bl _dlopen
    cbz x0, 8f
    CLASS "NSApplication"
    SEND "sharedApplication"
    cbz x0, 8f
    PUT x0, application
    mov x2, #0
    SEND "setActivationPolicy:"
    bl make_menu
    bl make_window
    cbz x0, 8f
    bl display
    GET x0, application
    SEND "finishLaunching"
    GET x0, application
    mov x2, #1
    SEND "activateIgnoringOtherApps:"
    bl make_timer
    bl _CFAbsoluteTimeGetCurrent
    ldr d1, [sp, #56]
    fcmp d1, #0.0
    fadd d0, d0, d1
    fcsel d0, d0, d1, ne
    PUT d0, closes_at
    bl toggle
    GET x0, application
    SEND "run"
    GET x0, timer
    bl _CFRunLoopTimerInvalidate
    GET x0, timer
    bl _CFRelease
    PUT xzr, timer
    bl allow_sleep
    GET w9, _lamp_movie_state
    cmp w9, #4
    mov w27, #2
    csel w27, w27, wzr, eq
8:  bl _lamp_movie_close
    ADR x19, description
    ldr x0, [x19]
    cbz x0, 9f
    bl _CFRelease
    str xzr, [x19]
9:  mov x0, x28
    bl _objc_autoreleasePoolPop
    mov w0, w27
    LEAVE
    ret

make_timer:
    ENTER
    GET x0, timer
    cbnz x0, 1f
    fmov d0, xzr
    ADR x9, never
    ldr d1, [x9]
    mov x1, #0
    mov x2, #0
    ADR x3, on_timer
    mov x4, #0
    bl _CFRunLoopTimerCreate
    PUT x0, timer
    mov x20, x0
    bl _CFRunLoopGetMain
    mov x1, x20
    GOT x2, _kCFRunLoopCommonModes // also while menus and resizing track
    ldr x2, [x2]
    bl _CFRunLoopAddTimer
1:  LEAVE
    ret

// For a host application: a view (frame d0-d3) that shows the current movie
// and keeps presenting it while it plays. -> NSView, or 0
FN _lamp_movie_view
    ENTER 32
    stp d0, d1, [sp]
    stp d2, d3, [sp, #16]
    ADR x0, avfoundation_path
    mov w1, #2
    bl _dlopen
    cbz x0, 9f
    CLASS "NSView"
    SEND "alloc"
    ldp d0, d1, [sp]
    ldp d2, d3, [sp, #16]
    SEND "initWithFrame:"
    mov x19, x0
    cbz x0, 9f
    bl host_layer
    bl make_timer
    mov x0, x19
9:  LEAVE
    ret

// Give view x0 a black layer that hosts the display layer, which on_layout turns
// and fits whenever the view changes size.
host_layer:
    ENTER
    mov x21, x0
    LITERAL x0, "LAMPMovieLayout"
    bl _objc_getClass
    cbnz x0, 1f
    CLASS "NSObject"
    LITERAL x1, "LAMPMovieLayout"
    mov x2, #0
    bl _objc_allocateClassPair
    mov x19, x0
    IMPLEMENT "layoutSublayersOfLayer:", on_layout, "v@:@"
    mov x0, x19
    bl _objc_registerClassPair
    mov x0, x19
1:  SEND "new"
    mov x22, x0 // lives as long as the application
    CLASS "AVSampleBufferDisplayLayer"
    SEND "new"
    PUT x0, layer
    CLASS "CALayer"
    SEND "new"
    PUT x0, backdrop
    mov x20, x0
    GET x2, layer
    SEND "addSublayer:"
    mov x0, x20
    mov x2, x22
    SEND "setLayoutManager:"
    mov x19, x21
    CLASS "NSColor"
    SEND "blackColor"
    SEND "CGColor"
    mov x2, x0
    mov x0, x20
    SEND "setBackgroundColor:"
    mov x0, x19
    mov x2, x20
    SEND "setLayer:" // before wantsLayer: the view hosts this layer
    mov x0, x19
    mov x2, #1
    SEND "setWantsLayer:"
    LEAVE
    ret

// CALayoutManager: self, selector, backdrop. The display layer covers the
// backdrop after its rotation, so a quarter turn exchanges its sides.
on_layout:
    ENTER 48
    mov x19, x2
    CLASS "CATransaction"
    SEND "begin"
    CLASS "CATransaction"
    mov x2, #1
    SEND "setDisableActions:"
    mov x0, x19
    SEND "bounds"
    fmov d4, #0.5
    fmul d5, d2, d4
    fmul d6, d3, d4
    fadd d0, d0, d5
    fadd d1, d1, d6
    stp d0, d1, [sp] // center
    stp d2, d3, [sp, #16]
    GET w20, _lamp_video_rotation
    PUT w20, laid_rotation
    mov w9, #90
    udiv w20, w20, w9
    tbz w20, #0, 1f
    stp d3, d2, [sp, #16]
1:  GET x0, layer
    fmov d0, xzr
    fmov d1, xzr
    ldp d2, d3, [sp, #16]
    SEND "setBounds:"
    GET x0, layer
    ldp d0, d1, [sp]
    SEND "setPosition:"
    GET x0, layer
    ADR x2, turns
    mov w9, #48
    umaddl x2, w20, w9, x2
    SEND "setAffineTransform:"
    CLASS "CATransaction"
    SEND "commit"
    LEAVE
    ret

// Remove the shown picture when a host closes its movie.
FN _lamp_movie_blank
    ENTER
    bl allow_sleep
    GET x0, layer
    cbz x0, 1f
    SEND "flushAndRemoveImage"
1:  LEAVE
    ret

// -> d0 width, d1 height: the picture as shown, with its sample aspect ratio and
// rotation
FN _lamp_movie_display_size
    ENTER 16
    mov x0, sp
    bl _lamp_video_size
    ldp w9, w10, [sp]
    ucvtf d2, w9
    ucvtf d3, w10
    stp d2, d3, [sp]
    GET x0, _lamp_movie_picture
    cbz x0, 1f
    bl _CVImageBufferGetDisplaySize
    fcmp d0, #0.0
    b.gt 2f
1:  ldp d0, d1, [sp]
2:  GET w9, _lamp_video_rotation
    cmp w9, #90
    mov w10, #270
    ccmp w9, w10, #4, ne
    b.ne 3f
    fmov d2, d0
    fmov d0, d1
    fmov d1, d2
3:  LEAVE
    ret

make_menu: // Cmd+Q only; other keys belong to the view
    ENTER
    CLASS "NSMenu"
    SEND "new"
    mov x19, x0
    CLASS "NSMenuItem"
    SEND "new"
    mov x20, x0
    mov x0, x19
    mov x2, x20
    SEND "addItem:"
    CLASS "NSMenu"
    SEND "new"
    mov x21, x0
    mov x0, x20
    mov x2, x21
    SEND "setSubmenu:"
    LITERAL x0, "q"
    bl string
    mov x22, x0
    LITERAL x0, "Close"
    bl string
    mov x23, x0
    LITERAL x0, "performClose:"
    bl _sel_registerName
    mov x3, x0
    mov x0, x21
    mov x2, x23
    mov x4, x22
    SEND "addItemWithTitle:action:keyEquivalent:"
    GET x0, application
    mov x2, x19
    SEND "setMainMenu:"
    LEAVE
    ret

string: // UTF-8 -> autoreleased NSString
    ENTER
    mov x19, x0
    CLASS "NSString"
    mov x2, x19
    SEND "stringWithUTF8String:"
    LEAVE
    ret

// path x19 of the caller -> window, or 0
make_window:
    ENTER 64
    stp d8, d9, [sp, #32]
    CLASS "NSView"
    LITERAL x1, "LAMPMovieView"
    mov x2, #0
    bl _objc_allocateClassPair
    cbz x0, 9f
    mov x19, x0
    IMPLEMENT "acceptsFirstResponder", yes, "B@:"
    IMPLEMENT "keyDown:", on_key, "v@:@"
    IMPLEMENT "mouseDown:", on_mouse, "v@:@"
    IMPLEMENT "windowWillClose:", on_close, "v@:@"
    mov x0, x19
    bl _objc_registerClassPair
    // Displayed size: the visible picture with its sample aspect ratio, at
    // most 4/5 of the screen.
    bl _lamp_movie_display_size
    fmov d8, d0
    fmov d9, d1
    CLASS "NSScreen"
    SEND "mainScreen"
    cbz x0, 2f
    SEND "visibleFrame"
    ADR x9, screen_share
    ldr d4, [x9]
    fmul d2, d2, d4
    fmul d3, d3, d4
    fdiv d2, d2, d8
    fdiv d3, d3, d9
    fmin d2, d2, d3
    fmov d3, #1.0
    fmin d2, d2, d3
    fmul d8, d8, d2
    fmul d9, d9, d2
2:  CLASS "NSWindow"
    SEND "alloc"
    fmov d0, xzr
    fmov d1, xzr
    fmov d2, d8
    fmov d3, d9
    mov x2, #15 // titled, closable, miniaturizable, resizable
    mov x3, #2
    mov x4, #0
    SEND "initWithContentRect:styleMask:backing:defer:"
    PUT x0, window
    mov x20, x0
    cbz x0, 9f
    mov x2, #0
    SEND "setReleasedWhenClosed:"
    mov x0, x20
    fmov d0, d8
    fmov d1, d9
    SEND "setContentAspectRatio:"
    CLASS "NSColor"
    SEND "blackColor"
    mov x2, x0
    mov x0, x20
    SEND "setBackgroundColor:"
    ldr x0, [x29, #16] // the caller's x19: the path
    bl string
    SEND "lastPathComponent"
    mov x2, x0
    mov x0, x20
    SEND "setTitle:"
    LITERAL x0, "LAMPMovieView"
    bl _objc_getClass
    SEND "alloc"
    fmov d0, xzr
    fmov d1, xzr
    fmov d2, d8
    fmov d3, d9
    SEND "initWithFrame:"
    mov x21, x0
    bl host_layer
    mov x0, x20
    mov x2, x21
    SEND "setContentView:"
    mov x0, x20
    mov x2, x21
    SEND "setDelegate:"
    mov x0, x20
    mov x2, x21
    SEND "makeFirstResponder:"
    mov x0, x20
    mov x2, #128 // fullscreen primary
    SEND "setCollectionBehavior:"
    mov x0, x20
    SEND "center"
    mov x0, x20
    mov x2, #0
    SEND "makeKeyAndOrderFront:"
    mov x0, x20
9:  ldp d8, d9, [sp, #32]
    LEAVE
    ret

// Hand the current picture to the display layer.
display:
    ENTER 112
    GET x19, _lamp_movie_picture
    cbz x19, 9f
    GET w9, _lamp_video_rotation
    GET w10, laid_rotation
    cmp w9, w10
    b.eq 1f
    GET x2, backdrop // another movie in the same view
    bl on_layout
1:  GET x0, layer
    SEND "status"
    cmp x0, #2 // failed, for example after the display session changed
    b.ne 1f
    GET x0, layer
    SEND "flush"
1:  ADR x20, description
    ldr x0, [x20]
    cbz x0, 2f
    mov x0, x19
    ldr x1, [x20]
    bl _CMVideoFormatDescriptionMatchesImageBuffer_swapped
    cbnz w0, 3f
    ldr x0, [x20]
    bl _CFRelease
    str xzr, [x20]
2:  mov x0, #0
    mov x1, x19
    mov x2, x20
    bl _CMVideoFormatDescriptionCreateForImageBuffer
    cbnz w0, 9f
3:  // CMSampleTimingInfo: invalid duration, this time, invalid decode time.
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    GET x9, _lamp_movie_time
    str x9, [sp, #24]
    mov w9, #0xca00
    movk w9, #0x3b9a, lsl #16
    mov w10, #1
    stp w9, w10, [sp, #32]
    mov x0, #0
    mov x1, x19
    ldr x2, [x20]
    mov x3, sp
    add x4, sp, #80
    str xzr, [sp, #80]
    bl _CMSampleBufferCreateReadyWithImageBuffer
    cbnz w0, 9f
    ldr x0, [sp, #80]
    mov w1, #1
    bl _CMSampleBufferGetSampleAttachmentsArray
    cbz x0, 4f
    mov x1, #0
    bl _CFArrayGetValueAtIndex
    GOT x1, _kCMSampleAttachmentKey_DisplayImmediately
    ldr x1, [x1]
    GOT x2, _kCFBooleanTrue
    ldr x2, [x2]
    bl _CFDictionarySetValue
    GET x0, layer
    ldr x2, [sp, #80]
    SEND "enqueueSampleBuffer:"
4:  ldr x0, [sp, #80]
    bl _CFRelease
9:  LEAVE
    ret

_CMVideoFormatDescriptionMatchesImageBuffer_swapped: // picture, description
    mov x2, x0
    mov x0, x1
    mov x1, x2
    b _CMVideoFormatDescriptionMatchesImageBuffer

// One wakeup per picture: present what is due, then sleep until the next.
on_timer:
    ENTER
    GET d0, closes_at
    fcmp d0, #0.0
    b.eq 1f
    str d8, [sp, #-16]!
    fmov d8, d0
    bl _CFAbsoluteTimeGetCurrent
    fcmp d0, d8
    ldr d8, [sp], #16
    b.lt 1f
    GET x0, window
    mov x2, #0
    SEND "performClose:"
    b 9f
1:  bl _lamp_movie_tick
    cbz w0, 2f
    bl display
2:  GET w9, _lamp_movie_seeking
    cbnz w9, 4f // paused or not
    GET w9, _lamp_movie_state
    cmp w9, #1
    b.ne 3f
4:  bl _lamp_movie_wait
    bl wake_in
    b 9f
3:  bl allow_sleep // paused or finished: nothing to do until a key
    GET d0, closes_at
    fcmp d0, #0.0
    b.eq 9f
    mov x0, #0xe100 // only a test's own deadline still needs checking
    movk x0, #0x5f5, lsl #16
    bl wake_in
9:  LEAVE
    ret

wake_in: // nanoseconds
    ENTER
    str d8, [sp, #-16]!
    ucvtf d8, x0
    ADR x9, second
    ldr d1, [x9]
    fdiv d8, d8, d1
    bl _CFAbsoluteTimeGetCurrent
    fadd d0, d0, d8
    ldr d8, [sp], #16
    GET x0, timer
    cbz x0, 1f
    bl _CFRunLoopTimerSetNextFireDate
1:  LEAVE
    ret

toggle:
    ENTER
    bl _lamp_movie_toggle
    bl _lamp_movie_changed
    LEAVE
    ret

// After any transport command: show its picture and restart the wakeups.
FN _lamp_movie_changed
    ENTER
    bl display
    GET w9, _lamp_movie_state
    cmp w9, #1
    b.ne 1f
    bl prevent_sleep
1:  mov x0, #0
    bl wake_in
    LEAVE
    ret

prevent_sleep:
    ENTER
    GET x9, activity
    cbnz x9, 1f
    LITERAL x0, "Playing video"
    bl string
    mov x19, x0
    CLASS "NSProcessInfo"
    SEND "processInfo"
    mov x3, x19
    mov x2, #0xffffff // user initiated, idle display sleep disabled
    movk x2, #0x100, lsl #32
    SEND "beginActivityWithOptions:reason:"
    bl _objc_retain
    PUT x0, activity
1:  LEAVE
    ret
allow_sleep:
    ENTER
    GET x19, activity
    cbz x19, 1f
    PUT xzr, activity
    CLASS "NSProcessInfo"
    SEND "processInfo"
    mov x2, x19
    SEND "endActivity:"
    mov x0, x19
    bl _objc_release
1:  LEAVE
    ret

yes:
    mov w0, #1
    ret

on_mouse: // a double click toggles fullscreen
    ENTER
    mov x0, x2
    SEND "clickCount"
    cmp x0, #2
    b.ne 1f
    bl fullscreen
1:  LEAVE
    ret

fullscreen:
    ENTER
    GET x0, window
    mov x2, #0
    SEND "toggleFullScreen:"
    LEAVE
    ret

on_close:
    ENTER 16
    GET x0, application
    mov x2, #0
    SEND "stop:"
    // stop: is noticed after an event, and a timer is not one.
    CLASS "NSEvent"
    mov x19, x0
    LITERAL x0, "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:"
    bl _sel_registerName
    mov x1, x0
    mov x0, x19
    mov x2, #15 // application defined
    fmov d0, xzr
    fmov d1, xzr
    mov x3, #0
    fmov d2, xzr
    mov x4, #0
    mov x5, #0
    mov x6, #0
    mov x7, #0
    str xzr, [sp]
    bl _objc_msgSend
    mov x2, x0
    GET x0, application
    mov x3, #1
    SEND "postEvent:atStart:"
    LEAVE
    ret

on_key:
    ENTER
    mov x0, x2
    SEND "keyCode"
    and w19, w0, #0xffff
    cmp w19, #49 // Space
    b.eq key_toggle
    cmp w19, #47 // period
    b.eq key_step
    cmp w19, #123
    b.eq key_left
    cmp w19, #124
    b.eq key_right
    cmp w19, #115
    b.eq key_home
    cmp w19, #126
    b.eq key_up
    cmp w19, #125
    b.eq key_down
    cmp w19, #46 // M
    b.eq key_mute
    cmp w19, #3 // F
    b.eq key_fullscreen
    cmp w19, #12 // Q
    b.eq key_close
    cmp w19, #53 // Escape
    b.ne 9f
    GET x0, window
    SEND "styleMask"
    tbnz x0, #14, key_fullscreen
key_close:
    GET x0, window
    mov x2, #0
    SEND "performClose:"
    b 9f
key_fullscreen:
    bl fullscreen
    b 9f
key_toggle:
    bl toggle
    b 9f
key_step:
    bl _lamp_movie_step
    bl _lamp_movie_changed
    b 9f
key_home:
    mov x0, #0
    b 1f
key_left:
    mov x9, #-5
    b 2f
key_right:
    mov x9, #5
2:  mov x10, #0xca00
    movk x10, #0x3b9a, lsl #16
    mul x9, x9, x10
    GET x0, _lamp_movie_time
    add x0, x0, x9
1:  bl _lamp_movie_seek_soon
    bl _lamp_movie_changed
    b 9f
key_up:
    ADR x9, volume_step
    ldr s1, [x9]
    b 3f
key_down:
    ADR x9, volume_step
    ldr s1, [x9]
    fneg s1, s1
3:  GET s0, _lamp_volume
    fadd s0, s0, s1
    bl _lamp_set_volume
    b 9f
key_mute:
    GET s0, _lamp_volume
    fcmp s0, #0.0
    fmov s0, #1.0
    fmov s1, wzr
    fcsel s0, s0, s1, eq
    bl _lamp_set_volume
9:  LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
appkit_path: .asciz "/System/Library/Frameworks/AppKit.framework/AppKit"
avfoundation_path: .asciz "/System/Library/Frameworks/AVFoundation.framework/AVFoundation"
.section __TEXT,__const
.p2align 3
never: .double 1.0e10
second: .double 1.0e9
screen_share: .double 0.8
turns: // CGAffineTransform for each clockwise quarter turn; y grows upwards
    .double 1, 0, 0, 1, 0, 0
    .double 0, -1, 1, 0, 0, 0
    .double -1, 0, 0, -1, 0, 0
    .double 0, 1, -1, 0, 0, 0
volume_step: .float 0.05
.data
.p2align 3
application: .quad 0
window: .quad 0
layer: .quad 0
backdrop: .quad 0
timer: .quad 0
description: .quad 0
activity: .quad 0
closes_at: .quad 0
laid_rotation: .long 0
