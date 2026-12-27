# Original VP9 superframe and uncompressed-header checker. MIT. Not a decoder.
# Syntax: VP9 Bitstream & Decoding Process Specification v0.7, 6.1, 6.2, Annex B.
# It establishes what a system decoder is given: 4:2:0 at 8 or 10 bits, one fixed
# frame size, references that exist, and exactly one shown frame per packet.
.include "lamp.inc"
.include "packet_check.inc"
.include "vp9.inc"
.text
.include "packet_bits.inc"

# RCX=ctx,EDX=profile ->1/0. color_config; the first one is kept.
LOCALFN vp_color
    push rbx
    push rsi
    push rdi
    push r12
    sub rsp, 40
    mov rbx, rcx
    mov r12d, edx
    mov esi, 8                         # depth
    cmp r12d, 2
    jb .Lvp_color_space
    call pk_bit
    lea esi, [rax+rax+10]
.Lvp_color_space:
    mov edx, 3
    call pk_bits
    mov edi, eax
    cmp edi, 7                         # RGB is never 4:2:0
    je .Lvp_color_unsupported
    call pk_bit
    test r12d, 1                       # profiles 1 and 3 are never 4:2:0 either
    jnz .Lvp_color_unsupported
    cmp esi, 10
    ja .Lvp_color_unsupported
    cmp dword ptr [rbx+PK_DEPTH], 0
    jne .Lvp_color_same
    mov [rbx+PK_DEPTH], esi
    mov [rbx+VP_PROFILE], r12d
    mov [rbx+VP_MATRIX], edi
    mov [rbx+VP_FULL_RANGE], eax
    jmp .Lvp_color_ok
.Lvp_color_same:
    cmp esi, [rbx+PK_DEPTH]
    jne .Lvp_color_unsupported
    cmp r12d, [rbx+VP_PROFILE]
    jne .Lvp_color_unsupported
    cmp edi, [rbx+VP_MATRIX]
    jne .Lvp_color_unsupported
    cmp eax, [rbx+VP_FULL_RANGE]
    jne .Lvp_color_unsupported
.Lvp_color_ok:
    xor eax, eax
    cmp dword ptr [rbx+PK_ERROR], 0
    sete al
    jmp .Lvp_color_return
.Lvp_color_unsupported:
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_color_zero
    mov dword ptr [rbx+PK_ERROR], 2
.Lvp_color_zero:
    xor eax, eax
.Lvp_color_return:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vp_color

# RCX=ctx ->1/0. An explicit frame_size must equal the first one.
LOCALFN vp_size
    push rbx
    push rsi
    sub rsp, 40
    mov rbx, rcx
    mov edx, 16
    call pk_bits
    lea esi, [rax+1]
    mov edx, 16
    call pk_bits
    inc eax
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_size_zero
    cmp dword ptr [rbx+PK_WIDTH], 0
    jne .Lvp_size_same
    cmp esi, 16
    jb .Lvp_size_unsupported
    cmp eax, 16
    jb .Lvp_size_unsupported
    cmp esi, 8192
    ja .Lvp_size_unsupported
    cmp eax, 8192
    ja .Lvp_size_unsupported
    mov [rbx+PK_WIDTH], esi
    mov [rbx+PK_HEIGHT], eax
    mov [rbx+PK_VISIBLE_W], esi
    mov [rbx+PK_VISIBLE_H], eax
    jmp .Lvp_size_ok
.Lvp_size_same:
    cmp esi, [rbx+PK_WIDTH]
    jne .Lvp_size_unsupported
    cmp eax, [rbx+PK_HEIGHT]
    jne .Lvp_size_unsupported
.Lvp_size_ok:
    mov eax, 1
    jmp .Lvp_size_return
.Lvp_size_unsupported:
    mov dword ptr [rbx+PK_ERROR], 2
.Lvp_size_zero:
    xor eax, eax
.Lvp_size_return:
    add rsp, 40
    pop rsi
    pop rbx
    ret
ENDFN vp_size

# RCX=ctx ->1/0.
LOCALFN vp_sync
    sub rsp, 40
    mov edx, 24
    call pk_bits
    cmp eax, 0x498342
    je .Lvp_sync_ok
    mov dword ptr [rcx+PK_ERROR], 1
    xor eax, eax
    jmp .Lvp_sync_return
.Lvp_sync_ok:
    mov eax, 1
.Lvp_sync_return:
    add rsp, 40
    ret
ENDFN vp_sync

# RCX=ctx,RDX=frame,R8=bytes ->EAX=frame kind,EDX=1 when shown; -1 sticky error.
LOCALFN vp_frame
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 40
    mov rbx, rcx
    mov [rbx+PK_BR_PTR], rdx
    add rdx, r8
    mov [rbx+PK_BR_END], rdx
    mov dword ptr [rbx+PK_BR_BITS], 0
    mov edx, 2
    call pk_bits
    cmp eax, 2                         # frame_marker
    jne .Lvp_frame_bad
    call pk_bit
    mov r12d, eax                      # profile, low bit first
    call pk_bit
    lea r12d, [r12+rax*2]
    cmp r12d, 3
    je .Lvp_frame_unsupported
    call pk_bit                        # show_existing_frame
    test eax, eax
    jz .Lvp_frame_coded
    mov edx, 3
    call pk_bits
    mov r8d, [rbx+VP_SLOTS]
    bt r8d, eax
    jnc .Lvp_frame_bad
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_frame_error
    mov eax, VP_REPEAT
    mov edx, 1
    jmp .Lvp_frame_return
.Lvp_frame_coded:
    call pk_bit
    mov esi, eax                       # 0 key frame
    call pk_bit
    mov r14d, eax                      # show_frame
    call pk_bit
    mov r13d, eax                      # error_resilient_mode
    test esi, esi
    jnz .Lvp_frame_not_key
    call vp_sync
    test eax, eax
    jz .Lvp_frame_error
    mov edx, r12d
    call vp_color
    test eax, eax
    jz .Lvp_frame_error
    call vp_size
    test eax, eax
    jz .Lvp_frame_error
    call vp_render_size
    mov edi, 0xff
    mov esi, VP_KEY
    jmp .Lvp_frame_refresh
.Lvp_frame_not_key:
    cmp dword ptr [rbx+VP_SLOTS], 0    # nothing decodes before a key frame
    je .Lvp_frame_bad
    cmp r12d, [rbx+VP_PROFILE]
    jne .Lvp_frame_unsupported
    xor eax, eax
    test r14d, r14d
    jnz .Lvp_frame_intra
    call pk_bit
.Lvp_frame_intra:
    mov esi, eax                       # intra_only
    test r13d, r13d
    jnz .Lvp_frame_context
    mov edx, 2                         # reset_frame_context
    call pk_bits
.Lvp_frame_context:
    test esi, esi
    jz .Lvp_frame_inter
    call vp_sync
    test eax, eax
    jz .Lvp_frame_error
    test r12d, r12d
    jz .Lvp_frame_intra_refresh        # profile 0 means 8-bit 4:2:0 here
    mov edx, r12d
    call vp_color
    test eax, eax
    jz .Lvp_frame_error
.Lvp_frame_intra_refresh:
    mov edx, 8
    call pk_bits
    mov edi, eax
    call vp_size
    test eax, eax
    jz .Lvp_frame_error
    call vp_render_size
    mov esi, VP_INTRA
    jmp .Lvp_frame_refresh
.Lvp_frame_inter:
    mov edx, 8
    call pk_bits
    mov edi, eax
    mov esi, 3
.Lvp_frame_reference:
    mov edx, 4                         # ref_frame_idx, sign_bias
    call pk_bits
    shr eax, 1
    mov r8d, [rbx+VP_SLOTS]
    bt r8d, eax
    jnc .Lvp_frame_bad
    dec esi
    jnz .Lvp_frame_reference
    mov esi, 3
.Lvp_frame_found:
    call pk_bit                        # found_ref: every slot has the one size
    test eax, eax
    jnz .Lvp_frame_sized
    dec esi
    jnz .Lvp_frame_found
    call vp_size
    test eax, eax
    jz .Lvp_frame_error
.Lvp_frame_sized:
    call vp_render_size
    mov esi, VP_INTER
.Lvp_frame_refresh:
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_frame_error
    or [rbx+VP_SLOTS], edi
    mov eax, esi
    mov edx, r14d
    jmp .Lvp_frame_return
.Lvp_frame_unsupported:
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_frame_error
    mov dword ptr [rbx+PK_ERROR], 2
    jmp .Lvp_frame_error
.Lvp_frame_bad:
    mov dword ptr [rbx+PK_ERROR], 1
.Lvp_frame_error:
    mov eax, -1
.Lvp_frame_return:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vp_frame

# RCX=ctx. render_size is only a hint for the display; skip it.
LOCALFN vp_render_size
    sub rsp, 40
    call pk_bit
    test eax, eax
    jz .Lvp_render_return
    mov edx, 16
    call pk_bits
    mov edx, 16
    call pk_bits
.Lvp_render_return:
    add rsp, 40
    ret
ENDFN vp_render_size

# RCX=1024B ctx ->1. Clears the context; VP9 needs no configuration, which its
# key frames repeat. Owns nothing.
FN vp9_open
    push rdi
    mov r8, rcx
    mov rdi, rcx
    mov ecx, PK_BYTES/8
    xor eax, eax
    rep stosq
    mov dword ptr [r8+PK_READY], 1
    mov eax, 1
    pop rdi
    ret
ENDFN vp9_open

# RCX=ready ctx,RDX=one frame or superframe,R8=bytes ->1,-1 sticky error. Exactly
# one frame, the last, is shown. Sets PK_TYPE and PK_FLAGS.
FN vp9_packet
    push rbx
    push rbp
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov rbx, rcx
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lvp_packet_error
    cmp dword ptr [rbx+PK_READY], 1
    jne .Lvp_packet_bad
    test r8, r8
    jz .Lvp_packet_bad
    cmp r8, 16777216
    ja .Lvp_packet_unsupported
    mov rsi, rdx                       # next frame
    lea rdi, [rdx+r8]                  # end of the frames
    mov r12d, 1                        # frames left
    xor r13d, r13d                     # bytes per size, 0 without an index
    xor ebp, ebp                       # flags
    mov dword ptr [rsp+32], 1          # still at the first frame
    movzx eax, byte ptr [rdi-1]
    mov ecx, eax
    and ecx, 0xe0
    cmp ecx, 0xc0
    jne .Lvp_packet_frame
    mov ecx, eax
    and ecx, 7
    inc ecx                            # frames
    mov edx, eax
    shr edx, 3
    and edx, 3
    inc edx                            # bytes per size
    mov r9d, ecx
    imul r9d, edx
    add r9d, 2
    cmp r8, r9
    jb .Lvp_packet_frame               # too short to hold that index
    mov r10, rdi
    sub r10, r9
    cmp al, [r10]
    jne .Lvp_packet_frame              # an ordinary frame's last byte
    mov r12d, ecx
    mov r13d, edx
    mov rdi, r10
    lea r14, [r10+1]                   # sizes
.Lvp_packet_frame:
    mov r15, rdi
    sub r15, rsi                       # bytes left
    test r13d, r13d
    jz .Lvp_packet_check
    xor eax, eax
    xor ecx, ecx
    mov edx, r13d
.Lvp_packet_size:                      # little endian
    movzx r8d, byte ptr [r14]
    shl r8, cl
    or rax, r8
    inc r14
    add ecx, 8
    dec edx
    jnz .Lvp_packet_size
    cmp rax, r15
    ja .Lvp_packet_bad
    mov r15, rax
.Lvp_packet_check:
    test r15, r15
    jz .Lvp_packet_bad
    mov rcx, rbx
    mov rdx, rsi
    mov r8, r15
    call vp_frame
    test eax, eax
    js .Lvp_packet_error
    add rsi, r15
    cmp dword ptr [rsp+32], 0
    je .Lvp_packet_shown
    mov dword ptr [rsp+32], 0
    cmp eax, VP_KEY
    jne .Lvp_packet_shown
    mov ebp, PK_IRAP|PK_IDR
.Lvp_packet_shown:
    dec r12d
    jz .Lvp_packet_last
    test edx, edx                      # two pictures under one timestamp
    jnz .Lvp_packet_unsupported
    jmp .Lvp_packet_frame
.Lvp_packet_last:
    test edx, edx                      # a hidden frame needs a superframe
    jz .Lvp_packet_unsupported
    mov [rbx+PK_TYPE], eax
    mov [rbx+PK_FLAGS], ebp
    inc qword ptr [rbx+PK_PICTURES]
    mov eax, 1
    jmp .Lvp_packet_return
.Lvp_packet_unsupported:
    mov dword ptr [rbx+PK_ERROR], 2
    jmp .Lvp_packet_error
.Lvp_packet_bad:
    mov dword ptr [rbx+PK_ERROR], 1
.Lvp_packet_error:
    mov eax, -1
.Lvp_packet_return:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbp
    pop rbx
    ret
ENDFN vp9_packet
