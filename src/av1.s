# Original AV1 configuration and temporal-unit checker. MIT. Not a decoder.
# Syntax: AV1 Bitstream & Decoding Process Specification 5.3-5.9 and the AV1 Codec
# ISO Media File Format Binding 2.3. It establishes what a system decoder is given:
# profile 0 with chroma at 8 or 10 bits, one fixed sequence header and frame size,
# references that exist, and exactly one shown frame per packet.
.include "lamp.inc"
.include "packet_check.inc"
.include "av1.inc"
.text
.include "packet_bits.inc"

.macro BITS count
    mov edx, \count
    call pk_bits
.endm

# RCX=ctx,RDX=unit,R8=end ->EAX=OBU type or -1 sticky error,RDX=payload,
# R8=payload end,R9D=temporal_id<<5|spatial_id<<3.
LOCALFN av_unit
    push rbx
    push rsi
    push rdi
    mov rdi, rcx
    cmp rdx, r8
    jae .Lav_unit_bad
    movzx esi, byte ptr [rdx]
    inc rdx
    test esi, 0x80                     # obu_forbidden_bit
    jnz .Lav_unit_bad
    xor r9d, r9d
    test esi, 4                        # obu_extension_flag
    jz .Lav_unit_size
    cmp rdx, r8
    jae .Lav_unit_bad
    movzx r9d, byte ptr [rdx]
    inc rdx
.Lav_unit_size:
    test esi, 2                        # without obu_size it is the last one
    jz .Lav_unit_done
    xor r10d, r10d
    xor r11d, r11d
.Lav_unit_leb128:
    cmp rdx, r8
    jae .Lav_unit_bad
    movzx ebx, byte ptr [rdx]
    inc rdx
    mov eax, ebx
    and eax, 0x7f
    mov ecx, r11d
    shl rax, cl
    or r10, rax
    add r11d, 7
    test ebx, 0x80
    jz .Lav_unit_sized
    cmp r11d, 56
    jb .Lav_unit_leb128
.Lav_unit_bad:
    mov rcx, rdi
    mov dword ptr [rcx+PK_ERROR], 1
    mov eax, -1
    jmp .Lav_unit_return
.Lav_unit_sized:
    mov rax, r8
    sub rax, rdx
    cmp r10, rax
    ja .Lav_unit_bad
    lea r8, [rdx+r10]
.Lav_unit_done:
    mov rcx, rdi
    mov eax, esi
    shr eax, 3
    and eax, 15
.Lav_unit_return:
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN av_unit

# RCX=ctx,RDX=payload,R8=end. Point the bit reader at one payload.
LOCALFN av_reader
    mov [rcx+PK_BR_PTR], rdx
    mov [rcx+PK_BR_END], r8
    mov dword ptr [rcx+PK_BR_BITS], 0
    ret
ENDFN av_reader

# RCX=ctx. Skip one uvlc().
LOCALFN av_uvlc
    push rsi
    sub rsp, 32
    xor esi, esi
.Lav_uvlc_zero:
    call pk_bit
    test eax, eax
    jnz .Lav_uvlc_value
    cmp dword ptr [rcx+PK_ERROR], 0
    jne .Lav_uvlc_return
    inc esi
    jmp .Lav_uvlc_zero
.Lav_uvlc_value:
    cmp esi, 32
    jae .Lav_uvlc_return
    mov edx, esi
    call pk_bits
.Lav_uvlc_return:
    add rsp, 32
    pop rsi
    ret
ENDFN av_uvlc

# RCX=ctx,RDX=sequence header payload,R8=end ->1/0. Encoders may write another
# one into the stream than into the configuration: the stream's counts. A changed
# header starts a new sequence, which needs a key frame, and may not change the
# picture format.
LOCALFN av_sequence
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov rbx, rcx
    mov r14, rdx
    mov r15, r8
    sub r15, rdx
    mov rsi, [rbx+AV_SEQUENCE]
    test rsi, rsi
    jz .Lav_sequence_first
    cmp r15d, [rbx+AV_SEQUENCE_BYTES]
    jne .Lav_sequence_changed
    xor ecx, ecx
.Lav_sequence_compare:
    mov al, [rsi+rcx]
    cmp al, [r14+rcx]
    jne .Lav_sequence_changed
    inc ecx
    cmp ecx, r15d
    jb .Lav_sequence_compare
    mov eax, 1
    jmp .Lav_sequence_return
.Lav_sequence_changed:
    lea rdi, [rbx+AV_REDUCED]          # every field that is not always written
    mov ecx, (AV_REPLACED-AV_REDUCED)/4
    xor eax, eax
    rep stosd
    mov dword ptr [rbx+AV_REPLACED], 1
    mov rcx, rbx
    mov rdx, r14
    mov r8, r14
    add r8, r15
.Lav_sequence_first:
    cmp r15, 1024                      # all fields fit in far less
    ja .Lav_sequence_unsupported
    call av_reader
    BITS 3                             # seq_profile
    test eax, eax
    jnz .Lav_sequence_unsupported
    call pk_bit                        # still_picture
    call pk_bit
    mov [rbx+AV_REDUCED], eax
    test eax, eax
    jz .Lav_sequence_timing
    BITS 5
    mov dword ptr [rbx+AV_POINTS], 1
    jmp .Lav_sequence_size
.Lav_sequence_timing:
    call pk_bit
    test eax, eax
    jz .Lav_sequence_delay
    BITS 32
    BITS 32
    call pk_bit
    mov [rbx+AV_EQUAL], eax
    test eax, eax
    jz .Lav_sequence_model
    call av_uvlc
.Lav_sequence_model:
    call pk_bit
    mov [rbx+AV_MODEL], eax
    test eax, eax
    jz .Lav_sequence_delay
    BITS 5
    inc eax
    mov [rsp+32], eax                  # buffer delay bits
    BITS 32
    BITS 5
    inc eax
    mov [rbx+AV_REMOVAL_BITS], eax
    BITS 5
    inc eax
    mov [rbx+AV_PRESENT_BITS], eax
.Lav_sequence_delay:
    call pk_bit
    mov r12d, eax                      # initial_display_delay_present_flag
    BITS 5
    inc eax
    mov [rbx+AV_POINTS], eax
    mov r13d, eax
    xor edi, edi
.Lav_sequence_point:
    BITS 12
    mov esi, eax
    BITS 5                             # seq_level_idx
    cmp eax, 7
    jbe .Lav_sequence_point_model
    call pk_bit
.Lav_sequence_point_model:
    cmp dword ptr [rbx+AV_MODEL], 0
    je .Lav_sequence_point_delay
    call pk_bit
    test eax, eax
    jz .Lav_sequence_point_delay
    or esi, 0x80000000
    BITS [rsp+32]
    BITS [rsp+32]
    call pk_bit
.Lav_sequence_point_delay:
    test r12d, r12d
    jz .Lav_sequence_point_next
    call pk_bit
    test eax, eax
    jz .Lav_sequence_point_next
    BITS 4
.Lav_sequence_point_next:
    mov eax, edi
    mov [rbx+rax*4+AV_POINT], esi
    inc edi
    cmp edi, r13d
    jb .Lav_sequence_point
    test dword ptr [rbx+AV_POINT], 0xe00 # more than one spatial layer
    jnz .Lav_sequence_unsupported
.Lav_sequence_size:
    BITS 4
    inc eax
    mov [rbx+AV_WIDTH_BITS], eax
    BITS 4
    inc eax
    mov [rbx+AV_HEIGHT_BITS], eax
    BITS [rbx+AV_WIDTH_BITS]
    lea r12d, [rax+1]
    BITS [rbx+AV_HEIGHT_BITS]
    lea r13d, [rax+1]
    mov dword ptr [rbx+AV_SCREEN], 2
    mov dword ptr [rbx+AV_INTEGER], 2
    cmp dword ptr [rbx+AV_REDUCED], 0
    jne .Lav_sequence_blocks
    call pk_bit                        # frame_id_numbers_present_flag
    test eax, eax
    jz .Lav_sequence_blocks
    BITS 4
    add eax, 2
    mov [rbx+AV_DELTA_BITS], eax
    BITS 3
    add eax, [rbx+AV_DELTA_BITS]
    inc eax
    mov [rbx+AV_ID_BITS], eax
.Lav_sequence_blocks:
    BITS 3                             # 128x128, filter intra, intra edge
    cmp dword ptr [rbx+AV_REDUCED], 0
    jne .Lav_sequence_filters
    BITS 4                             # interintra, masked, warped, dual filter
    call pk_bit
    mov esi, eax                       # enable_order_hint
    test eax, eax
    jz .Lav_sequence_screen
    BITS 2
.Lav_sequence_screen:
    call pk_bit                        # seq_choose_screen_content_tools
    test eax, eax
    jnz .Lav_sequence_integer
    call pk_bit
    mov [rbx+AV_SCREEN], eax
    test eax, eax
    jz .Lav_sequence_order
.Lav_sequence_integer:
    call pk_bit                        # seq_choose_integer_mv
    test eax, eax
    jnz .Lav_sequence_order
    call pk_bit
    mov [rbx+AV_INTEGER], eax
.Lav_sequence_order:
    test esi, esi
    jz .Lav_sequence_filters
    BITS 3
    inc eax
    mov [rbx+AV_ORDER_BITS], eax
.Lav_sequence_filters:
    call pk_bit
    mov [rbx+AV_SUPERRES], eax
    BITS 2                             # cdef, restoration
    call pk_bit                        # high_bitdepth
    lea esi, [rax+rax+8]
    call pk_bit                        # mono_chrome
    test eax, eax
    jnz .Lav_sequence_unsupported
    mov dword ptr [rbx+AV_PRIMARIES], 2
    mov dword ptr [rbx+AV_TRANSFER], 2
    mov dword ptr [rbx+AV_MATRIX], 2
    call pk_bit
    test eax, eax
    jz .Lav_sequence_range
    BITS 8
    mov [rbx+AV_PRIMARIES], eax
    BITS 8
    mov [rbx+AV_TRANSFER], eax
    BITS 8
    mov [rbx+AV_MATRIX], eax
    test eax, eax                      # identity needs 4:4:4
    jz .Lav_sequence_unsupported
.Lav_sequence_range:
    call pk_bit
    mov [rbx+AV_FULL_RANGE], eax
    BITS 4                             # chroma position, separate deltas, grain
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_sequence_zero
    cmp r12d, 16
    jb .Lav_sequence_unsupported
    cmp r13d, 16
    jb .Lav_sequence_unsupported
    cmp r12d, 8192
    ja .Lav_sequence_unsupported
    cmp r13d, 8192
    ja .Lav_sequence_unsupported
    cmp dword ptr [rbx+PK_WIDTH], 0
    je .Lav_sequence_store
    cmp r12d, [rbx+PK_WIDTH]
    jne .Lav_sequence_unsupported
    cmp r13d, [rbx+PK_HEIGHT]
    jne .Lav_sequence_unsupported
    cmp esi, [rbx+PK_DEPTH]
    jne .Lav_sequence_unsupported
.Lav_sequence_store:
    mov [rbx+PK_WIDTH], r12d
    mov [rbx+PK_HEIGHT], r13d
    mov [rbx+PK_VISIBLE_W], r12d
    mov [rbx+PK_VISIBLE_H], r13d
    mov [rbx+PK_DEPTH], esi
    mov [rbx+AV_SEQUENCE], r14
    mov [rbx+AV_SEQUENCE_BYTES], r15d
    mov eax, 1
    jmp .Lav_sequence_return
.Lav_sequence_unsupported:
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_sequence_zero
    mov dword ptr [rbx+PK_ERROR], 2
.Lav_sequence_zero:
    xor eax, eax
.Lav_sequence_return:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN av_sequence

# RCX=ctx. An explicit frame size must equal the sequence's.
LOCALFN av_size
    push rsi
    sub rsp, 32
    BITS [rcx+AV_WIDTH_BITS]
    lea esi, [rax+1]
    BITS [rcx+AV_HEIGHT_BITS]
    inc eax
    cmp dword ptr [rcx+PK_ERROR], 0
    jne .Lav_size_return
    cmp esi, [rcx+PK_WIDTH]
    jne .Lav_size_unsupported
    cmp eax, [rcx+PK_HEIGHT]
    je .Lav_size_return
.Lav_size_unsupported:
    mov dword ptr [rcx+PK_ERROR], 2
.Lav_size_return:
    add rsp, 32
    pop rsi
    ret
ENDFN av_size

# RCX=ctx. A three-bit reference index must name a slot that holds a frame.
LOCALFN av_reference
    sub rsp, 40
    BITS 3
    mov edx, [rcx+AV_SLOTS]
    bt edx, eax
    jc .Lav_reference_return
    mov dword ptr [rcx+PK_ERROR], 1
.Lav_reference_return:
    add rsp, 40
    ret
ENDFN av_reference

# RCX=ctx,RDX=frame header,R8=end ->EAX=frame_type or AV_REPEAT,EDX=1 when shown;
# -1 sticky error. Updates the reference slots and AV_REFRESH. Reads up to the
# frame size and scaling, the last things that matter here.
LOCALFN av_frame
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov rbx, rcx
    call av_reader
    cmp qword ptr [rbx+AV_SEQUENCE], 0
    je .Lav_frame_bad
    xor esi, esi                       # frame_type
    mov r12d, 1                        # show_frame
    mov r13d, 1                        # error_resilient_mode
    cmp dword ptr [rbx+AV_REDUCED], 0
    jne .Lav_frame_common
    call pk_bit                        # show_existing_frame
    test eax, eax
    jz .Lav_frame_new
    BITS 3
    mov edi, eax
    call av_presentation
    BITS [rbx+AV_ID_BITS]
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_frame_error
    mov eax, [rbx+AV_SLOTS]
    bt eax, edi
    jnc .Lav_frame_bad
    xor edx, edx
    mov eax, [rbx+AV_KEY_SLOTS]
    bt eax, edi
    jnc .Lav_frame_existing            # a shown key frame restarts all slots
    mov edx, 0xff
    mov [rbx+AV_SLOTS], edx
    mov [rbx+AV_KEY_SLOTS], edx
.Lav_frame_existing:
    mov [rbx+AV_REFRESH], edx
    mov eax, AV_REPEAT
    mov edx, 1
    jmp .Lav_frame_return
.Lav_frame_new:
    BITS 2
    mov esi, eax
    call pk_bit
    mov r12d, eax
    test eax, eax
    jz .Lav_frame_showable
    call av_presentation
    cmp esi, AV_KEY
    je .Lav_frame_common
    jmp .Lav_frame_resilient
.Lav_frame_showable:
    call pk_bit
.Lav_frame_resilient:
    cmp esi, AV_SWITCH
    je .Lav_frame_common
    call pk_bit
    mov r13d, eax
.Lav_frame_common:
    # RDI becomes the refresh mask: all for a switch or a shown key frame.
    mov edi, 0xff
    cmp esi, AV_SWITCH
    je .Lav_frame_dependent
    cmp esi, AV_KEY
    jne .Lav_frame_partial
    test r12d, r12d
    jnz .Lav_frame_tools
.Lav_frame_partial:
    mov edi, -1                        # read below
.Lav_frame_dependent:
    cmp dword ptr [rbx+AV_SLOTS], 0    # nothing else can come first
    je .Lav_frame_bad
.Lav_frame_tools:
    call pk_bit                        # disable_cdf_update
    mov eax, [rbx+AV_SCREEN]
    cmp eax, 2
    jne .Lav_frame_screen
    call pk_bit
.Lav_frame_screen:
    test eax, eax
    jz .Lav_frame_id
    cmp dword ptr [rbx+AV_INTEGER], 2
    jne .Lav_frame_id
    call pk_bit
.Lav_frame_id:
    BITS [rbx+AV_ID_BITS]
    mov r14d, 1                        # frame_size_override_flag
    cmp esi, AV_SWITCH
    je .Lav_frame_order
    xor r14d, r14d
    cmp dword ptr [rbx+AV_REDUCED], 0
    jne .Lav_frame_order
    call pk_bit
    mov r14d, eax
.Lav_frame_order:
    BITS [rbx+AV_ORDER_BITS]
    test esi, 1                        # key and intra-only frames are even
    jz .Lav_frame_removal
    test r13d, r13d
    jnz .Lav_frame_removal
    BITS 3                             # primary_ref_frame
.Lav_frame_removal:
    cmp dword ptr [rbx+AV_MODEL], 0
    je .Lav_frame_refresh
    call pk_bit
    test eax, eax
    jz .Lav_frame_refresh
    xor r15d, r15d
.Lav_frame_point:
    mov eax, r15d
    mov eax, [rbx+rax*4+AV_POINT]
    test eax, eax
    jns .Lav_frame_point_next          # no decoder model for this one
    and eax, 0xfff
    jz .Lav_frame_point_read
    mov ecx, [rbx+AV_TEMPORAL]
    mov edx, eax
    shr edx, cl
    mov rcx, rbx
    test edx, 1
    jz .Lav_frame_point_next
    test eax, 0x100                    # spatial layer 0
    jz .Lav_frame_point_next
.Lav_frame_point_read:
    BITS [rbx+AV_REMOVAL_BITS]
.Lav_frame_point_next:
    inc r15d
    cmp r15d, [rbx+AV_POINTS]
    jb .Lav_frame_point
.Lav_frame_refresh:
    cmp edi, -1
    jne .Lav_frame_hints
    BITS 8
    mov edi, eax
    cmp esi, AV_INTRA
    jne .Lav_frame_hints
    cmp edi, 0xff                      # reserved for key frames
    je .Lav_frame_bad
.Lav_frame_hints:
    test esi, 1
    jnz .Lav_frame_hints_wanted
    cmp edi, 0xff
    je .Lav_frame_size
.Lav_frame_hints_wanted:
    test r13d, r13d
    jz .Lav_frame_size
    mov r15d, 8
.Lav_frame_hint:                       # ref_order_hint; no bits without hints
    BITS [rbx+AV_ORDER_BITS]
    dec r15d
    jnz .Lav_frame_hint
.Lav_frame_size:
    test esi, 1
    jnz .Lav_frame_inter
    test r14d, r14d
    jz .Lav_frame_scaling
    call av_size
    jmp .Lav_frame_scaling
.Lav_frame_inter:
    xor r15d, r15d                     # frame_refs_short_signaling
    cmp dword ptr [rbx+AV_ORDER_BITS], 0
    je .Lav_frame_references
    call pk_bit
    mov r15d, eax
    test eax, eax
    jz .Lav_frame_references
    call av_reference
    call av_reference
.Lav_frame_references:
    mov dword ptr [rsp+32], 7
.Lav_frame_reference:
    test r15d, r15d
    jnz .Lav_frame_delta
    call av_reference
.Lav_frame_delta:
    cmp dword ptr [rbx+AV_ID_BITS], 0
    je .Lav_frame_reference_next
    BITS [rbx+AV_DELTA_BITS]
.Lav_frame_reference_next:
    dec dword ptr [rsp+32]
    jnz .Lav_frame_reference
    test r14d, r14d
    jz .Lav_frame_scaling
    test r13d, r13d
    jnz .Lav_frame_explicit
    mov r15d, 7
.Lav_frame_found:                      # found_ref: every slot has the one size
    call pk_bit
    test eax, eax
    jnz .Lav_frame_scaling
    dec r15d
    jnz .Lav_frame_found
.Lav_frame_explicit:
    call av_size
.Lav_frame_scaling:
    cmp dword ptr [rbx+AV_SUPERRES], 0
    je .Lav_frame_done
    call pk_bit                        # use_superres: Apple's decoder on the A18
    test eax, eax                      # Pro returns wrong pictures for it
    jz .Lav_frame_done
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_frame_error
    mov dword ptr [rbx+PK_ERROR], 2
.Lav_frame_done:
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_frame_error
    mov [rbx+AV_REFRESH], edi
    or [rbx+AV_SLOTS], edi
    cmp esi, AV_KEY
    jne .Lav_frame_not_key
    or [rbx+AV_KEY_SLOTS], edi
    jmp .Lav_frame_shown
.Lav_frame_not_key:
    not edi
    and [rbx+AV_KEY_SLOTS], edi
.Lav_frame_shown:
    mov eax, esi
    mov edx, r12d
    jmp .Lav_frame_return
.Lav_frame_bad:
    mov dword ptr [rbx+PK_ERROR], 1
.Lav_frame_error:
    mov eax, -1
.Lav_frame_return:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN av_frame

# RCX=ctx. temporal_point_info, when frames carry it.
LOCALFN av_presentation
    sub rsp, 40
    cmp dword ptr [rcx+AV_MODEL], 0
    je .Lav_presentation_return
    cmp dword ptr [rcx+AV_EQUAL], 0
    jne .Lav_presentation_return
    BITS [rcx+AV_PRESENT_BITS]
.Lav_presentation_return:
    add rsp, 40
    ret
ENDFN av_presentation

# RCX=1024B ctx,RDX=av1C payload,R8=bytes ->1/0. Clears and owns nothing: keep the
# configuration, or the first packet when that has no sequence header, mapped
# while the context is used.
FN av1_open
    push rbx
    push rsi
    push rdi
    push r12
    sub rsp, 40
    mov rbx, rcx
    mov rsi, rdx
    mov r12, r8
    mov rdi, rcx
    mov ecx, PK_BYTES/8
    xor eax, eax
    rep stosq
    mov rcx, rbx
    cmp r12, 4
    jb .Lav_open_bad
    cmp r12, 65536
    ja .Lav_open_unsupported
    cmp byte ptr [rsi], 0x81           # marker and version
    jne .Lav_open_unsupported
    lea rdi, [rsi+r12]
    add rsi, 4
.Lav_open_unit:
    cmp rsi, rdi
    jae .Lav_open_ready
    mov rdx, rsi
    mov r8, rdi
    call av_unit
    test eax, eax
    js .Lav_open_zero
    mov rsi, r8
    cmp eax, 1
    jne .Lav_open_unit
    call av_sequence
    mov rcx, rbx
    test eax, eax
    jnz .Lav_open_unit
    jmp .Lav_open_zero
.Lav_open_ready:
    mov dword ptr [rbx+PK_READY], 1
    mov eax, 1
    jmp .Lav_open_return
.Lav_open_unsupported:
    mov dword ptr [rbx+PK_ERROR], 2
    jmp .Lav_open_zero
.Lav_open_bad:
    mov dword ptr [rbx+PK_ERROR], 1
.Lav_open_zero:
    xor eax, eax
.Lav_open_return:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN av1_open

# RCX=ready ctx,RDX=one temporal unit,R8=bytes ->1,-1 sticky error. Exactly one
# frame, the last, is shown. Sets PK_TYPE and PK_FLAGS.
FN av1_packet
    push rbx
    push rbp
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    mov rbx, rcx
    cmp dword ptr [rbx+PK_ERROR], 0
    jne .Lav_packet_error
    cmp dword ptr [rbx+PK_READY], 1
    jne .Lav_packet_bad
    cmp r8, 16777216
    ja .Lav_packet_unsupported
    mov rsi, rdx
    lea rdi, [rdx+r8]
    mov r12d, -1                       # shown frame's type
    xor r13d, r13d                     # frames
    xor r14d, r14d                     # slots replaced
    xor ebp, ebp                       # flags
    xor r15d, r15d                     # 1 any unit, 2 tiles may follow, 4 sequence
.Lav_packet_unit:
    cmp rsi, rdi
    jae .Lav_packet_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call av_unit
    test eax, eax
    js .Lav_packet_error
    mov rsi, r8
    test r9d, 0x18                     # spatial enhancement layer
    jnz .Lav_packet_unsupported
    shr r9d, 5
    mov [rbx+AV_TEMPORAL], r9d
    cmp eax, 2
    je .Lav_packet_delimiter
    or r15d, 1
    cmp eax, 1
    je .Lav_packet_sequence
    cmp eax, 3
    je .Lav_packet_frame
    cmp eax, 6
    je .Lav_packet_frame
    cmp eax, 8                         # tile list
    je .Lav_packet_unsupported
    cmp eax, 4                         # tile group
    je .Lav_packet_tiles
    cmp eax, 7                         # repeated frame header
    jne .Lav_packet_unit               # metadata, padding and reserved units
.Lav_packet_tiles:
    test r15d, 2
    jz .Lav_packet_bad
    jmp .Lav_packet_unit
.Lav_packet_delimiter:
    test r15d, r15d                    # a second temporal unit
    jnz .Lav_packet_unsupported
    jmp .Lav_packet_unit
.Lav_packet_sequence:
    or r15d, 4
    call av_sequence
    test eax, eax
    jnz .Lav_packet_unit
    jmp .Lav_packet_error
.Lav_packet_frame:
    cmp r12d, -1                       # two pictures under one timestamp
    jne .Lav_packet_unsupported
    call av_frame
    test eax, eax
    js .Lav_packet_error
    or r14d, [rbx+AV_REFRESH]
    and r15d, ~2
    cmp eax, AV_REPEAT
    je .Lav_packet_counted
    or r15d, 2
.Lav_packet_counted:
    inc r13d
    test edx, edx
    jz .Lav_packet_unit
    mov r12d, eax
    cmp r13d, 1
    jne .Lav_packet_unit
    cmp eax, AV_KEY
    jne .Lav_packet_unit
    test r15d, 4                       # self-contained, or like the configuration
    jnz .Lav_packet_key
    cmp dword ptr [rbx+AV_REPLACED], 0
    jne .Lav_packet_unit
.Lav_packet_key:
    mov ebp, PK_IRAP|PK_IDR
    jmp .Lav_packet_unit
.Lav_packet_done:
    test r13d, r13d
    jz .Lav_packet_bad
    cmp r12d, -1
    je .Lav_packet_unsupported
    test r14d, r14d
    jnz .Lav_packet_flags
    or ebp, PK_DISPOSABLE              # all decoder state lives in the slots
.Lav_packet_flags:
    mov [rbx+PK_TYPE], r12d
    mov [rbx+PK_FLAGS], ebp
    inc qword ptr [rbx+PK_PICTURES]
    mov eax, 1
    jmp .Lav_packet_return
.Lav_packet_unsupported:
    mov dword ptr [rbx+PK_ERROR], 2
    jmp .Lav_packet_error
.Lav_packet_bad:
    mov dword ptr [rbx+PK_ERROR], 1
.Lav_packet_error:
    mov eax, -1
.Lav_packet_return:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbp
    pop rbx
    ret
ENDFN av1_packet
