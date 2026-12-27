// Owned UTF-8 path arrays for native callers. The count is stored 16 bytes
// before the returned array; every string is copied before replacing a list.
.include "mac.inc"

FN _lamp_copy_paths
    ENTER
    mov x19, x0
    mov w20, w1
    cbz w20, 4f
    mov w9, #65536
    cmp w20, w9
    b.hi 4f
    mov w0, #1
    lsl x1, x20, #3
    add x1, x1, #16
    bl _calloc
    cbz x0, 4f
    str w20, [x0]
    add x21, x0, #16
    mov x22, #0
1:  ldr x0, [x19, x22, lsl #3]
    cbz x0, 3f
    bl _strdup
    cbz x0, 3f
    str x0, [x21, x22, lsl #3]
    add x22, x22, #1
    cmp x22, x20
    b.lo 1b
    mov x0, x21
    b 5f
3:  mov x0, x21
    bl _lamp_free_paths
4:  mov x0, #0
5:  LEAVE
    ret

FN _lamp_free_paths
    ENTER
    cbz x0, 3f
    mov x19, x0
    ldr w20, [x19, #-16]
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    ldr x0, [x19, x21, lsl #3]
    bl _free
    add x21, x21, #1
    b 1b
2:  sub x0, x19, #16
    bl _free
3:  LEAVE
    ret

// Expands playlists and copies the result. Requires exclusive decoder-stack
// ownership; the returned native array outlives the shared playlist arena.
FN _lamp_prepare_paths
    ENTER 16
    mov x2, sp
    bl _lamp_playlist_expand
    ldr w1, [sp]
    bl _lamp_copy_paths
    mov x19, x0
    bl _playlist_clear
    mov x0, x19
    LEAVE
    ret

// Allocate a concatenation, used for owned paths and the resume-state location.
FN _lamp_join_text
    ENTER
    mov x19, x0
    mov x20, x1
    bl _strlen
    mov x21, x0
    mov x0, x20
    bl _strlen
    add x22, x0, #1
    adds x0, x21, x22
    b.cs 1f
    bl _malloc
    cbz x0, 1f
    mov x23, x0
    mov x1, x19
    mov x2, x21
    bl _memcpy
    add x0, x23, x21
    mov x1, x20
    mov x2, x22
    bl _memcpy
    mov x0, x23
    b 2f
1:  mov x0, #0
2:  LEAVE
    ret

// Canonicalize existing files; inaccessible paths still become absolute so
// saved keys cannot accidentally move when a caller changes its directory.
absolute_path:
    ENTER
    mov x19, x0
    mov x1, #0
    bl _realpath
    cbnz x0, 4f
    ldrb w9, [x19]
    cmp w9, #47
    b.ne 1f
    mov x0, x19
    bl _strdup
    b 4f
1:  mov x0, #0
    mov x1, #0
    bl _getcwd
    cbz x0, 4f
    mov x20, x0
    ADR x1, path_slash
    bl _lamp_join_text
    mov x21, x0
    mov x0, x20
    bl _free
    cbz x21, 3f
    mov x0, x21
    mov x1, x19
    bl _lamp_join_text
    mov x20, x0
    mov x0, x21
    bl _free
    mov x0, x20
    b 4f
3:  mov x0, #0
4:  LEAVE
    ret

FN _lamp_copy_absolute_paths
    ENTER
    bl _lamp_copy_paths
    mov x19, x0
    cbz x19, 4f
    ldr w20, [x19, #-16]
    mov x21, #0
1:  ldr x0, [x19, x21, lsl #3]
    bl absolute_path
    cbz x0, 3f
    mov x22, x0
    ldr x0, [x19, x21, lsl #3]
    bl _free
    str x22, [x19, x21, lsl #3]
    add x21, x21, #1
    cmp x21, x20
    b.lo 1b
    mov x0, x19
    b 4f
3:  mov x0, x19
    bl _lamp_free_paths
    mov x0, #0
4:  LEAVE
    ret

.section __TEXT,__cstring,cstring_literals
path_slash: .asciz "/"
