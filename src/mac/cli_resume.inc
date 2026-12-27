// --resume: start where Q stopped the same expanded list, and keep where it
// stops now. Saved keys are absolute; playback and messages keep the paths as
// typed. The state file is touched only while no session owns the decoder.
.text

// paths, count -> 1 when playback started. --start wins over a saved position.
cli_play_resumed:
    ENTER 16
    str xzr, [sp]
    bl _lamp_prepare_paths
    cbz x0, 3f
    ADR x9, cli_paths
    str x0, [x9]
    mov x19, x0
    ldr w20, [x19, #-16]
    mov w21, #-1
    mov w1, w20
    bl _lamp_copy_absolute_paths
    ADR x9, cli_keys
    str x0, [x9]
    ADR x9, cli_start_ms
    ldr x9, [x9]
    str x9, [sp]
    cbnz x9, 1f
    cbz x0, 1f // without absolute keys, play normally and save nothing
    mov w1, w20
    mov x2, sp
    bl _lamp_resume_lookup
    mov w21, w0
1:  mov x0, x19
    mov w1, w20
    ldr x2, [sp]
    mov w3, w21
    bl _lamp_play_prepared
    b 4f
3:  ADR x9, _lamp_decode_error // an unreadable list is an input failure
    mov w10, #1
    str w10, [x9]
    mov w0, #0
4:  LEAVE
    ret

// Only an entry that actually reopened prints its saved time.
cli_print_resumed:
    ENTER 48
    ADR x9, _lamp_resumed
    ldr w9, [x9]
    cbz w9, 1f
    ADR x9, _lamp_resumed_ms
    ldr x0, [x9]
    add x1, sp, #16
    bl _format_clock
    str x0, [sp]
    ADR x0, resuming_format
    bl _printf
1:  LEAVE
    ret

// 1 when the listener stopped it, 0 when it ended. Leaves the terminal, stops
// playback, then keeps the heard position or forgets a list that finished. An
// audio-device failure keeps the previous record.
cli_stop_resumed:
    ENTER 16
    mov w19, w0
    mov w20, #-1
    str xzr, [sp]
    cbz w19, 1f
    mov x0, sp
    bl _lamp_snapshot
    mov w20, w0
1:  ADR x9, _lamp_state
    ldr w21, [x9]
    ADR x9, _lamp_decode_error
    ldr w22, [x9]
    bl terminal_leave
    bl _lamp_stop
    ADR x9, cli_keys
    ldr x0, [x9]
    cbz x0, 3f
    cbz w19, 2f
    tbnz w20, #31, 3f // stopped, but no heard entry is known
    b 4f
2:  cmp w21, #3
    b.eq 4f
    cbz w22, 3f
4:  ldr w1, [x0, #-16]
    mov w2, w20
    ldr x3, [sp]
    bl _lamp_resume_save
3:  ADR x9, cli_keys
    ldr x0, [x9]
    str xzr, [x9]
    bl _lamp_free_paths
    ADR x9, cli_paths
    ldr x0, [x9]
    str xzr, [x9]
    bl _lamp_free_paths
    LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
resuming_format: .asciz "Resuming at %s\n"
.data
.p2align 3
cli_keys: .quad 0
cli_resume: .long 0
