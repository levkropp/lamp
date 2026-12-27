# Original HEVC parameter-set and access-unit checker. MIT. Not a decoder.
# Syntax: ITU-T H.265 (V10) and ISO/IEC 14496-15 HEVCDecoderConfigurationRecord.
# It establishes what a system decoder is given: one single-layer 4:2:0 stream of
# 8 or 10 bits with one fixed SPS, and one complete picture per packet.
.include "lamp.inc"
.include "hevc.inc"
.text

# RCX=ctx ->EAX=next RBSP bit; past the end sets the sticky error.
LOCALFN hv_bit
    cmp dword ptr [rcx+HV_BR_BITS], 0
    jne .Lhv_bit_ready
    mov rdx, [rcx+HV_BR_PTR]
    cmp rdx, [rcx+HV_BR_END]
    jae .Lhv_bit_bad
    movzx eax, byte ptr [rdx]
    inc rdx
    cmp dword ptr [rcx+HV_BR_ZEROS], 2
    jb .Lhv_bit_byte
    cmp eax, 3                         # emulation prevention
    ja .Lhv_bit_byte
    jb .Lhv_bit_bad
    cmp rdx, [rcx+HV_BR_END]
    jae .Lhv_bit_bad
    movzx eax, byte ptr [rdx]
    inc rdx
    mov dword ptr [rcx+HV_BR_ZEROS], 0
.Lhv_bit_byte:
    inc dword ptr [rcx+HV_BR_ZEROS]
    test eax, eax
    jz .Lhv_bit_zero
    mov dword ptr [rcx+HV_BR_ZEROS], 0
.Lhv_bit_zero:
    mov [rcx+HV_BR_PTR], rdx
    mov [rcx+HV_BR_BYTE], eax
    mov dword ptr [rcx+HV_BR_BITS], 8
.Lhv_bit_ready:
    dec dword ptr [rcx+HV_BR_BITS]
    mov eax, [rcx+HV_BR_BYTE]
    lea edx, [rax+rax]
    mov [rcx+HV_BR_BYTE], edx
    shr eax, 7
    and eax, 1
    ret
.Lhv_bit_bad:
    mov dword ptr [rcx+HV_ERROR], 1
    xor eax, eax
    ret
ENDFN hv_bit

# RCX=ctx,EDX=0..32 ->EAX=unsigned bits.
LOCALFN hv_bits
    push rsi
    push rdi
    sub rsp, 40
    mov esi, edx
    xor edi, edi
.Lhv_bits_next:
    test esi, esi
    jz .Lhv_bits_done
    call hv_bit
    add edi, edi
    or edi, eax
    dec esi
    jmp .Lhv_bits_next
.Lhv_bits_done:
    mov eax, edi
    add rsp, 40
    pop rdi
    pop rsi
    ret
ENDFN hv_bits

# RCX=ctx ->EAX=ue(v) up to 2^31-2.
LOCALFN hv_ue
    push rsi
    push rdi
    sub rsp, 40
    xor esi, esi
.Lhv_ue_zeros:
    call hv_bit
    test eax, eax
    jnz .Lhv_ue_prefix
    cmp dword ptr [rcx+HV_ERROR], 0
    jne .Lhv_ue_return
    inc esi
    cmp esi, 30
    jbe .Lhv_ue_zeros
    mov dword ptr [rcx+HV_ERROR], 1
    xor eax, eax
    jmp .Lhv_ue_return
.Lhv_ue_prefix:
    mov edi, 1
.Lhv_ue_value:
    test esi, esi
    jz .Lhv_ue_done
    call hv_bit
    add edi, edi
    or edi, eax
    dec esi
    jmp .Lhv_ue_value
.Lhv_ue_done:
    lea eax, [rdi-1]
.Lhv_ue_return:
    add rsp, 40
    pop rdi
    pop rsi
    ret
ENDFN hv_ue

# RCX=ctx,RDX=NAL,R8=bytes ->EAX=type,-1 sticky error, or -2 for another layer
# (alpha, a second view), which a single-layer decoder ignores: H.265 F.3.
LOCALFN hv_header
    cmp r8, 2
    jb .Lhv_header_bad
    movzx eax, byte ptr [rdx]
    movzx r9d, byte ptr [rdx+1]
    test eax, 0x80                     # forbidden_zero_bit
    jnz .Lhv_header_bad
    test r9d, 7                        # nuh_temporal_id_plus1
    jz .Lhv_header_bad
    test eax, 1                        # nuh_layer_id
    jnz .Lhv_header_layer
    test r9d, 0xf8
    jnz .Lhv_header_layer
    shr eax, 1
    ret
.Lhv_header_layer:
    mov eax, -2
    ret
.Lhv_header_bad:
    mov dword ptr [rcx+HV_ERROR], 1
    mov eax, -1
    ret
ENDFN hv_header

# RCX=ctx,RDX=SPS NAL,R8=bytes ->1/0. Reads up to the bit depths, which is all
# that must be known here; the system decoder reads the whole parameter set.
LOCALFN hv_sps
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 32
    mov rbx, rcx
    lea rax, [rdx+2]
    mov [rbx+HV_BR_PTR], rax
    lea rax, [rdx+r8]
    mov [rbx+HV_BR_END], rax
    mov dword ptr [rbx+HV_BR_BITS], 0
    mov dword ptr [rbx+HV_BR_ZEROS], 0
    mov edx, 4                         # sps_video_parameter_set_id
    call hv_bits
    mov edx, 3
    call hv_bits
    cmp eax, 6
    ja .Lhv_sps_bad
    mov r12d, eax                      # sps_max_sub_layers_minus1
    inc eax
    mov [rbx+HV_LAYERS], eax
    call hv_bit                        # temporal_id_nesting_flag
    mov edx, 2
    call hv_bits                       # general_profile_space
    test eax, eax
    jnz .Lhv_sps_unsupported
    call hv_bit                        # tier
    mov edx, 5
    call hv_bits
    mov esi, eax                       # general_profile_idc
    mov edx, 32
    call hv_bits                       # compatibility flags, profile 0 first
    dec esi
    cmp esi, 3
    jbe .Lhv_sps_profile               # Main, Main 10, Main Still Picture, and
    test eax, 0x78000000               # range extensions such as Main Intra
    jz .Lhv_sps_unsupported
.Lhv_sps_profile:
    mov edx, 32
    call hv_bits
    mov edx, 24                        # rest of the constraints, then the level
    call hv_bits
    # Presence flags of the lower sub-layers, padded to eight pairs.
    xor r13d, r13d
    test r12d, r12d
    jz .Lhv_sps_sublayers_done
    mov edx, 16
    call hv_bits
    mov r13d, eax
    mov esi, r12d
.Lhv_sps_sublayer:
    test r13d, 0x8000
    jz .Lhv_sps_sublevel
    mov edx, 32
    call hv_bits
    mov edx, 32
    call hv_bits
    mov edx, 24
    call hv_bits
.Lhv_sps_sublevel:
    test r13d, 0x4000
    jz .Lhv_sps_sublayer_next
    mov edx, 8
    call hv_bits
.Lhv_sps_sublayer_next:
    shl r13d, 2
    dec esi
    jnz .Lhv_sps_sublayer
.Lhv_sps_sublayers_done:
    call hv_ue
    cmp eax, 15                        # sps_seq_parameter_set_id
    ja .Lhv_sps_bad
    call hv_ue
    cmp eax, 3
    ja .Lhv_sps_bad
    cmp eax, 1                         # chroma_format_idc 4:2:0
    jne .Lhv_sps_unsupported
    call hv_ue
    mov r12d, eax
    call hv_ue
    mov r13d, eax
    cmp dword ptr [rbx+HV_ERROR], 0
    jne .Lhv_sps_zero
    cmp r12d, 16
    jb .Lhv_sps_unsupported
    cmp r13d, 16
    jb .Lhv_sps_unsupported
    cmp r12d, 8192
    ja .Lhv_sps_limit
    cmp r13d, 8192
    ja .Lhv_sps_limit
    mov eax, r12d
    or eax, r13d
    test eax, 7                        # the smallest coding block is 8x8
    jnz .Lhv_sps_bad
    mov [rbx+HV_WIDTH], r12d
    mov [rbx+HV_HEIGHT], r13d
    mov dword ptr [rbx+HV_LEFT], 0
    mov dword ptr [rbx+HV_TOP], 0
    call hv_bit                        # conformance window, in chroma samples
    test eax, eax
    jz .Lhv_sps_window
    call hv_ue
    cmp eax, 4096
    ja .Lhv_sps_bad
    add eax, eax
    mov [rbx+HV_LEFT], eax
    sub r12d, eax
    call hv_ue
    cmp eax, 4096
    ja .Lhv_sps_bad
    add eax, eax
    sub r12d, eax
    call hv_ue
    cmp eax, 4096
    ja .Lhv_sps_bad
    add eax, eax
    mov [rbx+HV_TOP], eax
    sub r13d, eax
    call hv_ue
    cmp eax, 4096
    ja .Lhv_sps_bad
    add eax, eax
    sub r13d, eax
    cmp r12d, 0
    jle .Lhv_sps_bad
    cmp r13d, 0
    jle .Lhv_sps_bad
.Lhv_sps_window:
    mov [rbx+HV_VISIBLE_W], r12d
    mov [rbx+HV_VISIBLE_H], r13d
    call hv_ue
    mov esi, eax
    call hv_ue
    cmp dword ptr [rbx+HV_ERROR], 0
    jne .Lhv_sps_zero
    cmp eax, 8
    ja .Lhv_sps_bad
    cmp esi, 8
    ja .Lhv_sps_bad
    cmp eax, esi
    jne .Lhv_sps_unsupported
    test eax, ~2                       # 8 or 10 bits
    jnz .Lhv_sps_unsupported
    add eax, 8
    mov [rbx+HV_DEPTH], eax
    mov eax, 1
    jmp .Lhv_sps_return
.Lhv_sps_unsupported:
    mov eax, 2
    jmp .Lhv_sps_error
.Lhv_sps_limit:
    mov eax, 3
    jmp .Lhv_sps_error
.Lhv_sps_bad:
    mov eax, 1
.Lhv_sps_error:
    cmp dword ptr [rbx+HV_ERROR], 0
    jne .Lhv_sps_zero
    mov [rbx+HV_ERROR], eax
.Lhv_sps_zero:
    xor eax, eax
.Lhv_sps_return:
    add rsp, 32
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN hv_sps

# RCX=1024B ctx,RDX=hvcC payload,R8=bytes ->1/0. Clears and owns nothing: keep the
# configuration mapped while the context is used. One VPS, one SPS and at least one
# PPS of the base layer; other arrays, such as SEI, are ignored.
FN hevc_open
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov r12, r8
    mov rdi, rcx
    mov ecx, HV_BYTES/8
    xor eax, eax
    rep stosq
    cmp r12, 23
    jb .Lhv_open_bad
    cmp r12, 65536
    ja .Lhv_open_limit
    cmp byte ptr [rsi], 1
    jne .Lhv_open_unsupported
    movzx eax, byte ptr [rsi+21]
    and eax, 3
    inc eax
    cmp eax, 3
    je .Lhv_open_bad
    mov [rbx+HV_LENGTH], eax
    movzx r13d, byte ptr [rsi+22]      # arrays
    lea rdi, [rsi+r12]
    add rsi, 23
.Lhv_open_array:
    test r13d, r13d
    jz .Lhv_open_arrays_done
    dec r13d
    mov rax, rdi
    sub rax, rsi
    cmp rax, 3
    jb .Lhv_open_bad
    movzx r14d, byte ptr [rsi]
    and r14d, 63
    movzx r15d, word ptr [rsi+1]
    rol r15w, 8
    add rsi, 3
.Lhv_open_unit:
    test r15d, r15d
    jz .Lhv_open_array
    dec r15d
    mov rax, rdi
    sub rax, rsi
    cmp rax, 2
    jb .Lhv_open_bad
    movzx r12d, word ptr [rsi]
    rol r12w, 8
    add rsi, 2
    sub rax, 2
    cmp r12, rax
    ja .Lhv_open_bad
    mov rdx, rsi
    add rsi, r12
    lea eax, [r14-32]
    cmp eax, 2
    ja .Lhv_open_unit
    mov rcx, rbx
    mov r8, r12
    call hv_header
    cmp eax, -2
    je .Lhv_open_store
    test eax, eax
    js .Lhv_open_zero
    cmp eax, r14d
    jne .Lhv_open_bad
    mov ecx, 1
    cmp eax, 32
    je .Lhv_open_single
    mov ecx, 2
    cmp eax, 33
    je .Lhv_open_single
    or dword ptr [rbx+HV_FOUND], 4
    jmp .Lhv_open_store
.Lhv_open_single:
    test [rbx+HV_FOUND], ecx
    jnz .Lhv_open_unsupported
    or [rbx+HV_FOUND], ecx
.Lhv_open_store:
    mov ecx, [rbx+HV_SET_COUNT]
    cmp ecx, HV_MAX_SETS
    jae .Lhv_open_limit
    mov r9d, ecx
    shl r9d, 4
    mov [rbx+r9+HV_SETS], rdx
    mov [rbx+r9+HV_SETS+8], r12
    inc dword ptr [rbx+HV_SET_COUNT]
    cmp eax, 33
    jne .Lhv_open_unit
    mov rcx, rbx
    mov r8, r12
    call hv_sps
    test eax, eax
    jnz .Lhv_open_unit
    jmp .Lhv_open_zero
.Lhv_open_arrays_done:
    cmp dword ptr [rbx+HV_FOUND], 7
    jne .Lhv_open_unsupported
    mov dword ptr [rbx+HV_READY], 1
    mov eax, 1
    jmp .Lhv_open_return
.Lhv_open_unsupported:
    mov dword ptr [rbx+HV_ERROR], 2
    jmp .Lhv_open_zero
.Lhv_open_limit:
    mov dword ptr [rbx+HV_ERROR], 3
    jmp .Lhv_open_zero
.Lhv_open_bad:
    mov dword ptr [rbx+HV_ERROR], 1
.Lhv_open_zero:
    xor eax, eax
.Lhv_open_return:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN hevc_open

# RCX=ready ctx,RDX=one length-prefixed access unit,R8=bytes ->1,-1 sticky error.
# Sets HV_TYPE and HV_FLAGS. Parameter sets inside must repeat the configuration.
FN hevc_packet
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    mov rbx, rcx
    cmp dword ptr [rbx+HV_ERROR], 0
    jne .Lhv_packet_error
    cmp dword ptr [rbx+HV_READY], 1
    jne .Lhv_packet_bad
    mov rsi, rdx
    lea rdi, [rdx+r8]
    cmp r8, 16777216
    ja .Lhv_packet_limit
    mov r14d, -1                       # this picture's unit type
    xor r15d, r15d                     # its nuh_temporal_id_plus1
.Lhv_packet_unit:
    cmp rsi, rdi
    jae .Lhv_packet_done
    mov ecx, [rbx+HV_LENGTH]
    mov rax, rdi
    sub rax, rsi
    cmp rax, rcx
    jbe .Lhv_packet_bad
    xor r12d, r12d
.Lhv_packet_length:
    shl r12d, 8
    movzx eax, byte ptr [rsi]
    or r12d, eax
    inc rsi
    dec ecx
    jnz .Lhv_packet_length
    mov rax, rdi
    sub rax, rsi
    cmp r12, rax
    ja .Lhv_packet_bad
    mov r13, rsi
    add rsi, r12
    mov rcx, rbx
    mov rdx, r13
    mov r8, r12
    call hv_header
    cmp eax, -2
    je .Lhv_packet_unit
    test eax, eax
    js .Lhv_packet_error
    cmp eax, 32
    jae .Lhv_packet_other
    cmp r12, 3
    jb .Lhv_packet_bad
    movzx ecx, byte ptr [r13+2]
    shr ecx, 7                         # first_slice_segment_in_pic_flag
    cmp r14d, -1
    jne .Lhv_packet_segment
    test ecx, ecx
    jz .Lhv_packet_bad
    cmp eax, 9                         # reserved pictures
    jbe .Lhv_packet_first
    cmp eax, 16
    jb .Lhv_packet_unsupported
    cmp eax, 21
    ja .Lhv_packet_unsupported
.Lhv_packet_first:
    mov r14d, eax
    movzx r15d, byte ptr [r13+1]
    and r15d, 7
    jmp .Lhv_packet_unit
.Lhv_packet_segment:
    test ecx, ecx                      # a second picture in one packet
    jnz .Lhv_packet_bad
    cmp eax, r14d
    jne .Lhv_packet_bad
    jmp .Lhv_packet_unit
.Lhv_packet_other:
    cmp eax, 34
    ja .Lhv_packet_unit                # SEI, delimiters and unspecified units
    xor r9d, r9d
.Lhv_packet_known:
    cmp r9d, [rbx+HV_SET_COUNT]
    jae .Lhv_packet_unsupported        # changed or new parameters
    mov r10d, r9d
    shl r10d, 4
    inc r9d
    cmp r12, [rbx+r10+HV_SETS+8]
    jne .Lhv_packet_known
    mov r11, [rbx+r10+HV_SETS]
    xor ecx, ecx
.Lhv_packet_compare:
    mov al, [r13+rcx]
    cmp al, [r11+rcx]
    jne .Lhv_packet_known
    inc ecx
    cmp rcx, r12
    jb .Lhv_packet_compare
    jmp .Lhv_packet_unit
.Lhv_packet_done:
    cmp r14d, -1
    je .Lhv_packet_bad
    xor eax, eax
    cmp r14d, 16
    jae .Lhv_packet_irap
    # Even types are not used for reference within their own sub-layer; only in
    # the highest one does that rule out every other picture.
    test r14d, 1
    jnz .Lhv_packet_leading
    cmp r15d, [rbx+HV_LAYERS]
    jb .Lhv_packet_leading
    or eax, HV_DISPOSABLE
.Lhv_packet_leading:
    cmp r14d, 8
    jb .Lhv_packet_flags
    or eax, HV_RASL
    jmp .Lhv_packet_flags
.Lhv_packet_irap:
    or eax, HV_IRAP
    cmp r14d, 18
    jae .Lhv_packet_idr
    or eax, HV_BLA
    jmp .Lhv_packet_flags
.Lhv_packet_idr:
    je .Lhv_packet_bla
    cmp r14d, 20
    ja .Lhv_packet_flags               # CRA
    or eax, HV_IDR
    jmp .Lhv_packet_flags
.Lhv_packet_bla:
    or eax, HV_BLA
.Lhv_packet_flags:
    mov [rbx+HV_FLAGS], eax
    mov [rbx+HV_TYPE], r14d
    inc qword ptr [rbx+HV_PICTURES]
    mov eax, 1
    jmp .Lhv_packet_return
.Lhv_packet_unsupported:
    mov dword ptr [rbx+HV_ERROR], 2
    jmp .Lhv_packet_error
.Lhv_packet_limit:
    mov dword ptr [rbx+HV_ERROR], 3
    jmp .Lhv_packet_error
.Lhv_packet_bad:
    mov dword ptr [rbx+HV_ERROR], 1
.Lhv_packet_error:
    mov eax, -1
.Lhv_packet_return:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN hevc_packet
