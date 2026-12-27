// Native state storage around the shared UTF-8 resume parser/writer. Called
// only while the caller owns the decoder stack (before play or after stop).
.include "mac.inc"
.equ STATE_LIMIT, 16 * 1024 * 1024

// -> allocated path, or NULL if HOME is unavailable/not absolute.
state_path:
    ENTER
    ADR x0, home_name
    bl _getenv
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #47
    b.ne 2f
    ADR x1, state_suffix
    bl _lamp_join_text
    b 1f
2:  mov x0, #0
1:  LEAVE
    ret

// path, *bytes -> owned text, or NULL/zero on missing/oversized/unreadable input.
// Nonblocking open prevents a state-file FIFO from hanging startup. Reading
// into owned storage also avoids faults if another process truncates the file.
state_read:
    ENTER
    mov x19, x1
    str xzr, [x19]
    mov w1, #0x104 // O_RDONLY | O_NONBLOCK | O_NOFOLLOW
    movk w1, #0x100, lsl #16 // O_CLOEXEC
    bl _open
    tbnz w0, #31, 6f
    mov w20, w0
    mov x1, #0
    mov w2, #2
    bl _lseek
    mov x21, x0
    cmp x21, #0
    b.le 5f
    mov x9, #STATE_LIMIT
    cmp x21, x9
    b.hi 5f
    mov w0, w20
    mov x1, #0
    mov w2, #0
    bl _lseek
    cbnz x0, 5f
    add x0, x21, #1
    bl _malloc
    cbz x0, 5f
    mov x22, x0
    mov x23, #0
1:  mov w0, w20
    add x1, x22, x23
    sub x2, x21, x23
    bl _read
    cmp x0, #0
    b.gt 2f
    b.eq 4f
    bl ___error
    ldr w9, [x0]
    cmp w9, #4 // EINTR
    b.eq 1b
    b 4f
2:  add x23, x23, x0
    cmp x23, x21
    b.lo 1b
    strb wzr, [x22, x21]
    mov w0, w20
    bl _close
    str x21, [x19]
    mov x0, x22
    b 7f
4:  mov x0, x22
    bl _free
5:  mov w0, w20
    bl _close
6:  mov x0, #0
7:  LEAVE
    ret

// Absolute expanded paths, count, *milliseconds -> index, or -1 when absent.
FN _lamp_resume_lookup
    ENTER 32
    mov x19, x0
    mov w20, w1
    mov x21, x2
    str xzr, [x21]
    mov w27, #-1
    cbz w20, 5f
    bl state_path
    cbz x0, 5f
    mov x22, x0
    mov x1, sp
    bl state_read
    mov x23, x0
    mov x0, x22
    bl _free
    cbz x23, 5f
    mov x0, x23
    ldr x1, [sp]
    add x1, x23, x1
    ldr x2, [x19]
    add x3, sp, #8
    add x4, sp, #16
    bl _lamp_resume_find
    cbz x0, 4f
    mov x24, x0
    ldr w25, [sp, #16]
    mov x26, #0
1:  cmp x26, x20
    b.hs 4f
    ldr x0, [x19, x26, lsl #3]
    bl _strlen
    cmp x0, x25
    b.ne 3f
    ldr x0, [x19, x26, lsl #3]
    mov x1, x24
    mov x2, x25
    bl _memcmp
    cbnz w0, 3f
    mov w27, w26
    ldr x9, [sp, #8]
    str x9, [x21]
    b 4f
3:  add x26, x26, #1
    b 1b
4:  mov x0, x23
    bl _free
5:  mov w0, w27
    LEAVE
    ret

// Create missing parent directories, keeping the caller's owned path intact.
state_directories:
    ENTER
    add x19, x0, #1
    mov x20, x0
1:  ldrb w9, [x19]
    cbz w9, 3f
    cmp w9, #47
    b.ne 2f
    strb wzr, [x19]
    mov x0, x20
    mov w1, #448 // 0700; existing directory modes stay unchanged
    bl _mkdir
    mov w9, #47
    strb w9, [x19]
2:  add x19, x19, #1
    b 1b
3:  LEAVE
    ret

// Absolute expanded paths, count, heard index (-1 forget), milliseconds.
// -> 1 when replaced, 0 on invalid input or any I/O/allocation failure.
FN _lamp_resume_save
    ENTER 32
    str wzr, [sp, #16] // result
    cbz w1, save_done
    mov x19, x0
    mov w21, w2
    mov x22, x3
    mov x20, #0
    cmn w21, #1
    b.eq 1f
    cmp w21, w1
    b.hs save_done
    ldr x20, [x19, x21, lsl #3]
1:  ldr x19, [x19]
    bl state_path
    cbz x0, save_done
    mov x23, x0
    mov x1, sp
    bl state_read
    mov x24, x0
    mov x0, x19
    bl _strlen
    mov x21, x0
    cbz x20, 2f
    mov x0, x20
    bl _strlen
    add x21, x21, x0
2:  ldr x9, [sp]
    add x0, x21, x9
    add x0, x0, #64
    bl _malloc
    str x0, [sp, #8]
    cbz x0, save_old_free
    mov x5, x0
    mov x0, x24
    ldr x1, [sp]
    add x1, x24, x1
    mov x2, x19
    mov x3, x20
    mov x4, x22
    bl _resume_write
    mov x26, x0
    mov x0, x24
    bl _free
    mov x24, #0
    mov x0, x23
    bl state_directories
    mov x0, x23
    ADR x1, temporary_suffix
    bl _lamp_join_text
    cbz x0, save_output_free
    mov x27, x0
    bl _mkstemp // unique file in the same directory, mode 0600
    tbnz w0, #31, save_temp_free
    mov w28, w0
    ldr x25, [sp, #8]
save_write:
    cbz x26, save_close
    mov w0, w28
    mov x1, x25
    mov x2, x26
    bl _write
    cmp x0, #0
    b.gt save_wrote
    b.eq save_close_bad
    bl ___error
    ldr w9, [x0]
    cmp w9, #4
    b.eq save_write
    b save_close_bad
save_wrote:
    add x25, x25, x0
    sub x26, x26, x0
    b save_write
save_close:
    mov w0, w28
    bl _close
    cbnz w0, save_remove_temp
    mov x0, x27
    mov x1, x23
    bl _rename
    cbnz w0, save_remove_temp
    mov w9, #1
    str w9, [sp, #16]
    b save_temp_free
save_close_bad:
    mov w0, w28
    bl _close
save_remove_temp:
    mov x0, x27
    bl _unlink
save_temp_free:
    mov x0, x27
    bl _free
save_output_free:
    ldr x0, [sp, #8]
    bl _free
save_old_free:
    mov x0, x24
    bl _free
    mov x0, x23
    bl _free
save_done:
    ldr w0, [sp, #16]
    LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
home_name: .asciz "HOME"
state_suffix: .asciz "/Library/Application Support/LAMP/resume"
temporary_suffix: .asciz ".tmp.XXXXXX"
