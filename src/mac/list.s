// One list of audio and video files for the app. A video entry opens as a movie;
// the audio entries around it form a block that the engine plays gaplessly. Lists
// that contain video resume where they were left. AppKit-free, one thread.
.include "mac.inc"

.equ MOVIE_PLAYING, 1
.equ MOVIE_FINISHED, 3
.equ RESTART_NS, 3000000000 // "previous" first returns to the start
.equ KEEP_MS, 5000 // positions nearer to either end are not worth keeping

.macro GET reg, name
    ADR x16, \name
    ldr \reg, [x16]
.endm
.macro PUT reg, name
    ADR x16, \name
    str \reg, [x16]
.endm

// UTF-8 paths, count -> 1 playing, 0 nothing in it could be played. Replaces the
// current list, keeping its position first. Playlists are expanded. The paths may
// belong to the current list.
FN _lamp_list_open
    ENTER 16
    bl _lamp_copy_paths
    mov x19, x0
    bl _lamp_list_close
    cbz x19, 8f
    mov x0, x19
    ldr w1, [x19, #-16]
    bl _lamp_prepare_paths
    mov x20, x0
    mov x0, x19
    bl _lamp_free_paths
    cbz x20, 8f
    PUT x20, list
    ldr w21, [x20, #-16]
    PUT w21, _lamp_list_count
    mov x0, x20
    mov w1, w21
    bl _lamp_copy_absolute_paths // without them, play normally and keep nothing
    PUT x0, keys
    str xzr, [sp]
    mov w22, #0
    cbz x0, 1f
    mov w1, w21
    mov x2, sp
    bl _lamp_resume_lookup
    tbnz w0, #31, 1f
    mov w23, w0
    bl is_video // an audio position belongs to the command line's --resume
    cbz w0, 1f
    mov w22, w23
    b 2f
1:  str xzr, [sp]
2:  mov w0, w22
    ldr x1, [sp]
    bl play_from
    cbnz w0, 9f
    cbz w22, 9f // the saved entry is gone: start over
    mov w0, #0
    mov x1, #0
    bl play_from
    b 9f
8:  mov w9, #4
    PUT w9, _lamp_state
    mov w0, #0
9:  LEAVE
    ret

// Stop, keep the position, and forget the list.
FN _lamp_list_close
    ENTER
    bl _lamp_list_stop
    ADR x9, list
    ldr x0, [x9]
    str xzr, [x9]
    bl _lamp_free_paths
    ADR x9, keys
    ldr x0, [x9]
    str xzr, [x9]
    bl _lamp_free_paths
    PUT wzr, _lamp_list_count
    PUT wzr, _lamp_list_index
    PUT wzr, has_video
    LEAVE
    ret

// Stop playback and keep the position; the list stays for _lamp_list_restart.
FN _lamp_list_stop
    ENTER 16
    bl _lamp_list_current
    mov w19, w0
    str xzr, [sp]
    GET w20, _lamp_movie_state
    cbz w20, 1f
    GET x9, _lamp_movie_time
    GET x10, _lamp_movie_end
    bl to_ms
    str x9, [sp]
    mov x21, x10
    b 2f
1:  mov x0, sp
    bl _lamp_snapshot
    mov x21, #-1 // the engine moves on by itself near an entry's end
    tbz w0, #31, 2f
    mov w20, #-1 // nothing was playing
    GET w9, _lamp_state
    cmp w9, #MOVIE_FINISHED
    b.ne 2f
    bl after_current // or the block had just ended
    sub w19, w0, #1
    mov w20, #0
    mov x21, #0
2:  bl _lamp_movie_close
    bl _lamp_stop
    cmn w20, #1
    b.eq 9f
    PUT w19, _lamp_list_index
    GET w9, has_video
    cbz w9, 9f
    GET x0, keys
    cbz x0, 9f
    GET w1, _lamp_list_count
    mov w2, w19
    ldr x3, [sp]
    // Nearly over counts as over: the next entry follows, or the list is done.
    mov x10, #KEEP_MS
    add x9, x3, x10
    cmp x9, x21
    b.ls 3f
    add w2, w2, #1
    mov x3, #0
    cmp w2, w1
    b.lo 4f
    mov w2, #-1
    b 4f
3:  cmp x3, x10
    b.hs 4f
    mov x3, #0
    cbnz w2, 4f
    mov w2, #-1 // hardly begun
4:  bl _lamp_resume_save
9:  LEAVE
    ret

to_ms: // x9 and x10 ns -> ms
    mov x11, #16960
    movk x11, #15, lsl #16 // 1e6
    udiv x9, x9, x11
    udiv x10, x10, x11
    ret

// Play the entry that was stopped again, from its start, or the whole list when it
// has finished. -> 1/0
FN _lamp_list_restart
    ENTER
    GET w9, _lamp_list_count
    mov w0, #0
    cbz w9, 9f
    GET w19, _lamp_list_index
    GET w9, _lamp_movie_state
    GET w10, _lamp_state
    cmp w9, #MOVIE_FINISHED
    ccmp w10, #MOVIE_FINISHED, #4, ne
    csel w19, w19, wzr, ne
    bl _lamp_movie_close
    bl _lamp_stop
    mov w0, w19
    mov x1, #0
    bl play_from
9:  LEAVE
    ret

// -> its path, or NULL without a list
FN _lamp_list_path
    ENTER
    mov x0, #0
    GET x19, list
    cbz x19, 1f
    bl _lamp_list_current
    ldr x0, [x19, w0, uxtw #3]
1:  LEAVE
    ret

// -> the entry being heard or seen
FN _lamp_list_current
    GET w0, _lamp_list_index
    GET w9, _lamp_movie_state
    cbnz w9, 1f
    GET w9, block_count
    cbz w9, 1f
    GET w9, _lamp_index
    tbnz w9, #31, 1f
    GET w10, block_start
    add w0, w9, w10
1:  ret

// After playback has advanced: go on to the next entry once a movie or a block of
// audio is over. -> 1 when another entry plays
FN _lamp_list_tick
    ENTER
    mov w19, #0
    GET w9, _lamp_list_count
    cmp w9, #2
    b.lo 9f
    GET w9, _lamp_movie_state
    cbnz w9, 1f
    GET w9, block_count
    cbz w9, 9f
    GET w9, _lamp_state
1:  cmp w9, #MOVIE_FINISHED // or 4, failed; the engine uses the same numbers
    b.lo 9f
    bl after_current
    GET w9, _lamp_list_count
    cmp w0, w9
    b.hs 9f
    mov x1, #0
    bl play_from
    mov w19, w0
9:  mov w0, w19
    LEAVE
    ret

after_current: // -> first index beyond the movie or the block
    GET w0, _lamp_list_index
    add w0, w0, #1
    GET w9, _lamp_movie_state
    cbnz w9, 1f
    GET w9, block_count
    cbz w9, 1f
    GET w0, block_start
    add w0, w0, w9
1:  ret

// w0 = 1 next, -1 previous. Previous first returns to the start of an entry that
// has played for a while. -> 2 another entry was opened, 1 moved within the open
// movie or block, 0 nothing to move to
FN _lamp_list_move
    ENTER 16
    mov w19, w0
    GET w9, _lamp_list_count
    cbz w9, 8f
    bl _lamp_list_current
    mov w20, w0
    GET w21, _lamp_movie_state
    cbnz w21, 2f
    // Within a block the engine navigates, by its own three-second rule.
    GET w10, block_count
    cbz w10, 3f
    GET w9, _lamp_state
    sub w9, w9, #1
    cmp w9, #1
    b.hi 3f
    GET w9, block_start
    sub w9, w20, w9
    tbnz w19, #31, 1f
    add w9, w9, #1
    cmp w9, w10
    b.hs 3f
    mov w0, #1 // next
    b 7f
1:  cbnz w9, 6f
    mov x0, sp
    bl _lamp_snapshot
    ldr x9, [sp]
    cmp x9, #3000
    b.hi 6f
    cbz w20, 6f
    b 3f
6:  mov w0, #2 // previous
7:  mov w1, #0
    bl _lamp_navigate
    mov w0, #1
    b 9f
2:  tbz w19, #31, 3f
    GET x9, _lamp_movie_time
    mov x10, #(RESTART_NS & 0xffff)
    movk x10, #((RESTART_NS >> 16) & 0xffff), lsl #16
    cmp x9, x10
    b.hi 4f
    cbnz w20, 3f
4:  mov x0, #0
    bl _lamp_movie_seek_soon
    mov w0, #1
    b 9f
3:  add w0, w20, w19
    tbnz w0, #31, 8f
    GET w9, _lamp_list_count
    cmp w0, w9
    b.hs 8f
    mov w22, w0
    bl _lamp_movie_close
    bl _lamp_stop
    mov w0, w22
    mov w1, w19
    bl play_toward
    lsl w0, w0, #1
    b 9f
8:  mov w0, #0
9:  LEAVE
    ret

// index, milliseconds -> 1 when it or a later entry plays
play_from:
    mov w2, w1
    mov x3, x1
    mov w1, #1
    b play_entry
play_toward: // index, direction
    mov x3, #0
play_entry:
    ENTER
    mov w19, w0
    mov w20, w1
    mov x21, x3
    bl _lamp_movie_close
1:  GET w9, _lamp_list_count
    cmp w19, w9
    b.hs 7f // also below zero
    PUT w19, _lamp_list_index
    PUT wzr, block_count
    mov w0, w19
    bl is_video
    cbz w0, 3f
    GET x9, list
    ldr x0, [x9, w19, uxtw #3]
    bl _lamp_movie_open
    cbnz w0, 3f // for example an MP4 with audio only
    mov w9, #1
    PUT w9, has_video
    cbz x21, 2f
    mov x9, #16960
    movk x9, #15, lsl #16
    mul x0, x21, x9
    bl _lamp_movie_seek_soon
2:  bl _lamp_movie_toggle // during a seek this only chooses what follows it
    mov w0, #1
    b 9f
3:  mov w0, w19
    mov x1, x21
    bl play_block
    cbnz w0, 9f
    mov x21, #0
    add w19, w19, w20
    b 1b
7:  mov w0, #0
9:  LEAVE
    ret

// The unbroken stretch of audio around index w0, starting there at x1 ms. -> 1/0
play_block:
    ENTER
    mov w19, w0
    mov x20, x1
    mov w21, w0 // first
1:  cbz w21, 2f
    sub w0, w21, #1
    bl is_video
    cbnz w0, 2f
    sub w21, w21, #1
    b 1b
2:  add w22, w19, #1 // end
3:  GET w9, _lamp_list_count
    cmp w22, w9
    b.hs 4f
    mov w0, w22
    bl is_video
    cbnz w0, 4f
    add w22, w22, #1
    b 3b
4:  GET x9, list
    add x0, x9, w21, uxtw #3
    sub w1, w22, w21
    mov x2, x20
    sub w3, w19, w21
    cbnz w3, 5f
    mov w3, #-1
5:  bl _lamp_play_prepared
    cbz w0, 9f
    PUT w21, block_start
    sub w9, w22, w21
    PUT w9, block_count
9:  LEAVE
    ret

// index -> 1 when the entry's name or first bytes call for the video reader.
// Names decide for audio in containers that could also hold video, so that such
// files stay in one gapless block.
is_video:
    ENTER
    GET x9, list
    ldr x19, [x9, w0, uxtw #3]
    mov x0, x19
    mov w1, #46 // '.'
    bl _strrchr
    cbz x0, 2f
    mov x20, x0
    ADR x21, audio_names
1:  mov x0, x20
    mov x1, x21
    bl _strcasecmp
    cbz w0, 3f
    mov x0, x21
    bl _strlen
    add x21, x21, x0
    add x21, x21, #1
    ldrb w9, [x21]
    cbnz w9, 1b
2:  mov x0, x19
    bl _lamp_video_probe
    b 4f
3:  mov w0, #0
4:  LEAVE
    ret

.section __TEXT,__const
audio_names: .ascii ".m4a\0.m4b\0.mka\0.mp3\0.flac\0.wav\0.ogg\0.opus\0\0"
.data
.p2align 3
.globl _lamp_list_count, _lamp_list_index
list: .quad 0 // expanded paths
keys: .quad 0 // the same as absolute paths, for the saved position
_lamp_list_count: .long 0
_lamp_list_index: .long 0 // the open or stopped entry; a block's current one is live
block_start: .long 0
block_count: .long 0 // 0 while no audio block is open
has_video: .long 0
