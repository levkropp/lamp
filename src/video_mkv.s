# Original reentrant Matroska/WebM video index. MIT.
# References: RFC 9559 (Matroska), RFC 8794 (EBML). No external demuxer.
# Fills the MP4 index's context and records, so video_mp4_next, _rewind and
# _close and the H.264 source serve both containers. See docs/mkv-video.md.
.include "lamp.inc"
.include "video_mp4.inc"

# Parsing state inside the context, where MP4 keeps its fragment defaults.
.equ VK_TRACK, 1536
.equ VK_SCALE, 1544             # nanoseconds per Segment Tick
.equ VK_DELAY, 1552
.equ VK_PERIOD, 1560            # DefaultDuration, 0 when absent
.equ VK_CLUSTER, 1568
.equ VK_BLOCK_SPAN, 1576        # BlockDuration in ticks, -1 when absent
.equ VK_SEEN, 1584
.equ VK_CHOSEN_DEFAULT, 1588
.equ VK_NUMBER, 1592            # one TrackEntry, while it is read
.equ VK_PRIVATE, 1600
.equ VK_PRIVATE_END, 1608
.equ VK_ENTRY_DELAY, 1616
.equ VK_ENTRY_PERIOD, 1624
.equ VK_TYPE, 1632
.equ VK_CODEC, 1636
.equ VK_UNSUPPORTED, 1640
.equ VK_ENABLED, 1644
.equ VK_DEFAULT, 1648
.equ VK_TURN, 1652
.equ VK_FLAT, 1656              # 0 while the projection is a plain rectangle
.equ VK_LEAST, 1660             # least CodecPrivate bytes, or 255 to ignore it
.equ VK_PRIMARIES, 1664
.equ VK_TRANSFER, 1668
.equ VK_MATRIX, 1672
.equ VK_SEEN_INFO, 1
.equ VK_SEEN_SCALE, 2
.equ VK_SEEN_TRACKS, 4
.equ VK_HIDDEN, 0x100           # an invisible Block, until display times exist
.equ VK_MAX_CONFIG, 8207

.equ VK_ID_EBML, 0x1a45dfa3
.equ VK_ID_DOCTYPE, 0x4282
.equ VK_ID_SEGMENT, 0x18538067
.equ VK_ID_INFO, 0x1549a966
.equ VK_ID_TIMESTAMP_SCALE, 0x2ad7b1
.equ VK_ID_TRACKS, 0x1654ae6b
.equ VK_ID_TRACK_ENTRY, 0xae
.equ VK_ID_NUMBER, 0xd7
.equ VK_ID_TYPE, 0x83
.equ VK_ID_ENABLED, 0xb9
.equ VK_ID_DEFAULT, 0x88
.equ VK_ID_CODEC, 0x86
.equ VK_ID_PRIVATE, 0x63a2
.equ VK_ID_DELAY, 0x56aa
.equ VK_ID_PERIOD, 0x23e383
.equ VK_ID_TRACK_SCALE, 0x23314f
.equ VK_ID_ENCODINGS, 0x6d80
.equ VK_ID_VIDEO, 0xe0
.equ VK_ID_COLOUR, 0x55b0
.equ VK_ID_MATRIX, 0x55b1
.equ VK_ID_TRANSFER, 0x55ba
.equ VK_ID_PRIMARIES, 0x55bb
.equ VK_ID_PROJECTION, 0x7670
.equ VK_ID_PROJECTION_TYPE, 0x7671
.equ VK_ID_YAW, 0x7673
.equ VK_ID_PITCH, 0x7674
.equ VK_ID_ROLL, 0x7675
.equ VK_ID_CLUSTER, 0x1f43b675
.equ VK_ID_TIMESTAMP, 0xe7
.equ VK_ID_SIMPLE_BLOCK, 0xa3
.equ VK_ID_BLOCK_GROUP, 0xa0
.equ VK_ID_BLOCK, 0xa1
.equ VK_ID_BLOCK_SPAN, 0x9b
.equ VK_ID_REFERENCE, 0xfb
.equ VK_ID_CUES, 0x1c53bb6b
.equ VK_ID_TAGS, 0x1254c367
.equ VK_ID_CHAPTERS, 0x1043a770
.equ VK_ID_ATTACHMENTS, 0x1941a469
.equ VK_ID_SEEK_HEAD, 0x114d9b74

RODATA
vk_matroska: .ascii "matroska"
# CodecIDs: length, codec, VM_ACCEPT bit, least CodecPrivate bytes (255: it is
# optional and has another form than the MP4 box, so leave it), text.
vk_codecs:
    .byte 15, VM_AVC, 0, 7
    .ascii "V_MPEG4/ISO/AVC"
    .byte 0
    .byte 16, VM_HEVC, VM_ACCEPT_HEVC, 7
    .ascii "V_MPEGH/ISO/HEVC"
    .byte 5, VM_VP9, VM_ACCEPT_VP9, 255
    .ascii "V_VP9"
    .zero 11
    .byte 5, VM_AV1, VM_ACCEPT_AV1, 4
    .ascii "V_AV1"
    .zero 11
.equ VK_CODEC_BYTES, 20
.equ VK_CODECS, 4
.p2align 3
vk_turns:                              # roll as big-endian float, clockwise turn
    .long 0x0000b442,270, 0x0000b4c2,90, 0x00003443,180, 0x000034c3,180, 0,0

# RCX=ctx,RDX=cursor,R8=parent end ->EAX=ID with its marker,RDX=payload,
# R8=payload end,R9D=0; an unknown size keeps the parent end and sets R9D=1.
# Zero is a sticky malformed/limit/cancel error.
LOCALFN vk_element
    mov rax, [rcx+VM_CANCEL]
    test rax, rax
    jz .Lvk_element_budget
    cmp dword ptr [rax], 0
    jne .Lvk_element_cancel
.Lvk_element_budget:
    inc dword ptr [rcx+VM_VISITS]
    cmp dword ptr [rcx+VM_VISITS], 16777216
    ja .Lvk_element_limit
    cmp rdx, r8
    jae .Lvk_element_bad
    push rbx
    push rcx
    movzx r9d, byte ptr [rdx]
    test r9d, r9d
    jz .Lvk_element_bad_pop
    bsr r10d, r9d
    mov r11d, 8
    sub r11d, r10d
    cmp r11d, 4
    ja .Lvk_element_bad_pop
    mov r9, r8
    sub r9, rdx
    cmp r9, r11
    jbe .Lvk_element_bad_pop           # the size needs at least one byte
    xor eax, eax
.Lvk_element_id:
    shl eax, 8
    movzx r9d, byte ptr [rdx]
    or eax, r9d
    inc rdx
    dec r11d
    jnz .Lvk_element_id
    movzx r9d, byte ptr [rdx]
    test r9d, r9d
    jz .Lvk_element_bad_pop
    bsr ecx, r9d
    mov r11d, 8
    sub r11d, ecx
    mov rbx, r8
    sub rbx, rdx
    cmp rbx, r11
    jb .Lvk_element_bad_pop
    mov ebx, 1
    shl ebx, cl
    dec ebx
    and r9d, ebx                       # value bits of the first byte
    imul ecx, r11d, 7
.Lvk_element_size:
    inc rdx
    dec r11d
    jz .Lvk_element_sized
    shl r9, 8
    movzx ebx, byte ptr [rdx]
    or r9, rbx
    jmp .Lvk_element_size
.Lvk_element_sized:
    mov rbx, 1
    shl rbx, cl
    dec rbx
    cmp r9, rbx
    je .Lvk_element_unknown
    mov rbx, r8
    sub rbx, rdx
    cmp r9, rbx
    ja .Lvk_element_bad_pop
    lea r8, [rdx+r9]
    xor r9d, r9d
    pop rcx
    pop rbx
    ret
.Lvk_element_unknown:
    mov r9d, 1
    pop rcx
    pop rbx
    ret
.Lvk_element_cancel:
    mov dword ptr [rcx+VM_ERROR], 61
    jmp .Lvk_element_zero
.Lvk_element_limit:
    mov dword ptr [rcx+VM_ERROR], 3
    jmp .Lvk_element_zero
.Lvk_element_bad_pop:
    pop rcx
    pop rbx
.Lvk_element_bad:
    mov dword ptr [rcx+VM_ERROR], 1
.Lvk_element_zero:
    xor eax, eax
    ret
ENDFN vk_element

# As vk_element, but an unknown size is malformed too.
LOCALFN vk_child
    call vk_element
    test eax, eax
    jz .Lvk_child_return
    test r9d, r9d
    jz .Lvk_child_return
    mov dword ptr [rcx+VM_ERROR], 1
    xor eax, eax
.Lvk_child_return:
    ret
ENDFN vk_child

# RCX=ctx,RDX=payload,R8=end ->RAX=unsigned value. Longer than eight bytes, or
# above the signed range that every use here needs, sets the sticky error.
LOCALFN vk_uint
    mov r9, r8
    sub r9, rdx
    xor eax, eax
    cmp r9, 8
    ja .Lvk_uint_bad
.Lvk_uint_next:
    cmp rdx, r8
    jae .Lvk_uint_done
    shl rax, 8
    movzx r9d, byte ptr [rdx]
    or rax, r9
    inc rdx
    jmp .Lvk_uint_next
.Lvk_uint_done:
    test rax, rax
    js .Lvk_uint_limit
    ret
.Lvk_uint_limit:
    mov dword ptr [rcx+VM_ERROR], 3
    xor eax, eax
    ret
.Lvk_uint_bad:
    mov dword ptr [rcx+VM_ERROR], 1
    ret
ENDFN vk_uint

# EAX=ID ->R10D=1 for a Segment child, which ends an unknown-size Cluster.
LOCALFN vk_level1
    mov r10d, 1
    cmp eax, VK_ID_CLUSTER
    je .Lvk_level1_return
    cmp eax, VK_ID_CUES
    je .Lvk_level1_return
    cmp eax, VK_ID_INFO
    je .Lvk_level1_return
    cmp eax, VK_ID_TRACKS
    je .Lvk_level1_return
    cmp eax, VK_ID_TAGS
    je .Lvk_level1_return
    cmp eax, VK_ID_CHAPTERS
    je .Lvk_level1_return
    cmp eax, VK_ID_ATTACHMENTS
    je .Lvk_level1_return
    cmp eax, VK_ID_SEEK_HEAD
    je .Lvk_level1_return
    xor r10d, r10d
.Lvk_level1_return:
    ret
ENDFN vk_level1

# RCX=ctx,RDX=EBML header payload,R8=end ->1 when DocType is matroska or webm.
LOCALFN vk_header
    push rbx
    push rsi
    push rdi
    push r12
    sub rsp, 40
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
    xor r12d, r12d
.Lvk_header_next:
    cmp rsi, rdi
    jae .Lvk_header_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_header_zero
    mov rsi, r8
    cmp eax, VK_ID_DOCTYPE
    jne .Lvk_header_next
.Lvk_header_trim:                      # trailing NULs are padding
    cmp r8, rdx
    je .Lvk_header_next
    cmp byte ptr [r8-1], 0
    jne .Lvk_header_compare
    dec r8
    jmp .Lvk_header_trim
.Lvk_header_compare:
    sub r8, rdx
    cmp r8, 4
    je .Lvk_header_webm
    cmp r8, 8
    jne .Lvk_header_next
    mov rax, [rdx]
    cmp rax, [rip+vk_matroska]
    jne .Lvk_header_next
    mov r12d, 1
    jmp .Lvk_header_next
.Lvk_header_webm:
    cmp dword ptr [rdx], 0x6d626577    # webm
    jne .Lvk_header_next
    mov r12d, 1
    jmp .Lvk_header_next
.Lvk_header_done:
    mov eax, r12d
    test eax, eax
    jnz .Lvk_header_return
    mov dword ptr [rbx+VM_ERROR], 2
.Lvk_header_zero:
    xor eax, eax
.Lvk_header_return:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_header

# RCX=ctx,RDX=Info payload,R8=end ->1/0.
LOCALFN vk_info
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
.Lvk_info_next:
    cmp rsi, rdi
    jae .Lvk_info_ok
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_info_return
    mov rsi, r8
    cmp eax, VK_ID_TIMESTAMP_SCALE
    jne .Lvk_info_next
    test dword ptr [rbx+VK_SEEN], VK_SEEN_SCALE
    jnz .Lvk_info_bad
    or dword ptr [rbx+VK_SEEN], VK_SEEN_SCALE
    call vk_uint
    test rax, rax
    jz .Lvk_info_bad
    mov [rbx+VK_SCALE], rax
    jmp .Lvk_info_next
.Lvk_info_ok:
    mov eax, 1
    jmp .Lvk_info_return
.Lvk_info_bad:
    cmp dword ptr [rbx+VM_ERROR], 0
    jne .Lvk_info_zero
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_info_zero:
    xor eax, eax
.Lvk_info_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_info

# RCX=ctx,RDX=Projection payload,R8=end ->1/0. A plain rectangle rolled by a
# right angle sets VK_TURN; anything else displays unrotated.
LOCALFN vk_projection
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
.Lvk_projection_next:
    cmp rsi, rdi
    jae .Lvk_projection_ok
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_projection_return
    mov rsi, r8
    cmp eax, VK_ID_ROLL
    je .Lvk_projection_roll
    cmp eax, VK_ID_PROJECTION_TYPE
    je .Lvk_projection_plain
    cmp eax, VK_ID_YAW
    je .Lvk_projection_plain
    cmp eax, VK_ID_PITCH
    jne .Lvk_projection_next
.Lvk_projection_plain:                 # these must be zero, integer or float
    cmp rdx, r8
    jae .Lvk_projection_next
    movzx eax, byte ptr [rdx]
    inc rdx
    and eax, 0x7f                      # -0.0 is zero as well
    or [rbx+VK_FLAT], eax
    jmp .Lvk_projection_plain
.Lvk_projection_roll:
    sub r8, rdx
    cmp r8, 4
    je .Lvk_projection_single
    cmp r8, 8
    jne .Lvk_projection_next
    movq xmm0, [rdx]
    movq rax, xmm0
    bswap rax
    movq xmm0, rax
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    bswap eax
    jmp .Lvk_projection_match
.Lvk_projection_single:
    mov eax, [rdx]
.Lvk_projection_match:
    lea r9, [rip+vk_turns]
.Lvk_projection_turn:
    cmp dword ptr [r9], 0
    je .Lvk_projection_next
    cmp eax, [r9]
    je .Lvk_projection_found
    add r9, 8
    jmp .Lvk_projection_turn
.Lvk_projection_found:
    mov eax, [r9+4]
    mov [rbx+VK_TURN], eax
    jmp .Lvk_projection_next
.Lvk_projection_ok:
    mov eax, 1
.Lvk_projection_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_projection

# RCX=ctx,RDX=Colour payload,R8=end ->1/0. Keeps three CICP code points.
LOCALFN vk_colour
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
.Lvk_colour_next:
    cmp rsi, rdi
    jae .Lvk_colour_ok
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_colour_return
    mov rsi, r8
    mov r11d, VK_PRIMARIES
    cmp eax, VK_ID_PRIMARIES
    je .Lvk_colour_value
    mov r11d, VK_TRANSFER
    cmp eax, VK_ID_TRANSFER
    je .Lvk_colour_value
    mov r11d, VK_MATRIX
    cmp eax, VK_ID_MATRIX
    jne .Lvk_colour_next
.Lvk_colour_value:
    call vk_uint
    cmp dword ptr [rbx+VM_ERROR], 0
    jne .Lvk_colour_zero
    cmp rax, 255                       # no such code point
    ja .Lvk_colour_next
    mov [rbx+r11], eax
    jmp .Lvk_colour_next
.Lvk_colour_ok:
    mov eax, 1
    jmp .Lvk_colour_return
.Lvk_colour_zero:
    xor eax, eax
.Lvk_colour_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_colour

# RCX=ctx,RDX=Video payload,R8=end ->1/0. Projection and Colour matter here.
LOCALFN vk_video
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
.Lvk_video_next:
    cmp rsi, rdi
    jae .Lvk_video_ok
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_video_return
    mov rsi, r8
    cmp eax, VK_ID_COLOUR
    je .Lvk_video_colour
    cmp eax, VK_ID_PROJECTION
    jne .Lvk_video_next
    call vk_projection
    test eax, eax
    jnz .Lvk_video_next
    jmp .Lvk_video_return
.Lvk_video_colour:
    call vk_colour
    test eax, eax
    jnz .Lvk_video_next
    jmp .Lvk_video_return
.Lvk_video_ok:
    mov eax, 1
.Lvk_video_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_video

# RCX=ctx,RDX=TrackEntry payload,R8=end ->1/0. Counts video tracks and selects
# the numbered one, or the first supported enabled one, preferring FlagDefault.
LOCALFN vk_track
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
    xor eax, eax
    mov [rbx+VK_NUMBER], rax
    mov [rbx+VK_PRIVATE], rax
    mov [rbx+VK_PRIVATE_END], rax
    mov [rbx+VK_ENTRY_DELAY], rax
    mov [rbx+VK_ENTRY_PERIOD], rax
    mov [rbx+VK_TYPE], eax
    mov [rbx+VK_CODEC], eax
    mov [rbx+VK_TURN], eax
    mov [rbx+VK_FLAT], eax
    mov [rbx+VK_PRIMARIES], eax
    mov [rbx+VK_TRANSFER], eax
    mov [rbx+VK_MATRIX], eax
    mov [rbx+VK_UNSUPPORTED], eax
    mov dword ptr [rbx+VK_ENABLED], 1
    mov dword ptr [rbx+VK_DEFAULT], 1
.Lvk_track_next:
    cmp rsi, rdi
    jae .Lvk_track_choose
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_track_return
    mov rsi, r8
    cmp eax, VK_ID_CODEC
    je .Lvk_track_codec
    cmp eax, VK_ID_PRIVATE
    je .Lvk_track_private
    cmp eax, VK_ID_TRACK_SCALE
    je .Lvk_track_scale
    cmp eax, VK_ID_ENCODINGS
    je .Lvk_track_unsupported
    cmp eax, VK_ID_VIDEO
    je .Lvk_track_video
    mov r11d, VK_NUMBER
    cmp eax, VK_ID_NUMBER
    je .Lvk_track_long
    mov r11d, VK_ENTRY_DELAY
    cmp eax, VK_ID_DELAY
    je .Lvk_track_long
    mov r11d, VK_ENTRY_PERIOD
    cmp eax, VK_ID_PERIOD
    je .Lvk_track_long
    mov r11d, VK_TYPE
    cmp eax, VK_ID_TYPE
    je .Lvk_track_flag
    mov r11d, VK_ENABLED
    cmp eax, VK_ID_ENABLED
    je .Lvk_track_flag
    mov r11d, VK_DEFAULT
    cmp eax, VK_ID_DEFAULT
    je .Lvk_track_flag
    jmp .Lvk_track_next
.Lvk_track_video:
    call vk_video
    test eax, eax
    jnz .Lvk_track_next
    jmp .Lvk_track_return
.Lvk_track_long:
    call vk_uint
    mov [rbx+r11], rax
    jmp .Lvk_track_checked
.Lvk_track_flag:
    call vk_uint
    cmp rax, 0x7fffffff                # any larger type is not video either
    jbe .Lvk_track_flag_store
    mov eax, 0x7fffffff
.Lvk_track_flag_store:
    mov [rbx+r11], eax
.Lvk_track_checked:
    cmp dword ptr [rbx+VM_ERROR], 0
    jne .Lvk_track_zero
    jmp .Lvk_track_next
.Lvk_track_private:
    mov [rbx+VK_PRIVATE], rdx
    mov [rbx+VK_PRIVATE_END], r8
    jmp .Lvk_track_next
.Lvk_track_codec:
    cmp r8, rdx
    je .Lvk_track_next
    cmp byte ptr [r8-1], 0
    jne .Lvk_track_codec_compare
    dec r8
    jmp .Lvk_track_codec
.Lvk_track_codec_compare:
    sub r8, rdx
    lea r9, [rip+vk_codecs]
    mov r10d, VK_CODECS
.Lvk_track_codec_entry:
    movzx eax, byte ptr [r9]
    cmp r8, rax
    jne .Lvk_track_codec_next
    movzx eax, byte ptr [r9+2]
    test eax, eax
    jz .Lvk_track_codec_text
    test eax, [rbx+VM_ACCEPT]
    jz .Lvk_track_codec_next
.Lvk_track_codec_text:
    xor ecx, ecx
.Lvk_track_codec_byte:
    mov al, [rdx+rcx]
    cmp al, [r9+rcx+4]
    jne .Lvk_track_codec_next
    inc ecx
    cmp rcx, r8
    jb .Lvk_track_codec_byte
    movzx eax, byte ptr [r9+1]
    mov [rbx+VK_CODEC], eax
    movzx eax, byte ptr [r9+3]
    mov [rbx+VK_LEAST], eax
    jmp .Lvk_track_next
.Lvk_track_codec_next:
    add r9, VK_CODEC_BYTES
    dec r10d
    jnz .Lvk_track_codec_entry
    jmp .Lvk_track_next
.Lvk_track_scale:                      # only the ordinary 1.0 clock
    sub r8, rdx
    cmp r8, 4
    je .Lvk_track_scale_float
    cmp r8, 8
    jne .Lvk_track_bad
    mov rax, 0xf03f                    # big-endian 1.0
    cmp [rdx], rax
    je .Lvk_track_next
    jmp .Lvk_track_unsupported
.Lvk_track_scale_float:
    cmp dword ptr [rdx], 0x803f
    je .Lvk_track_next
.Lvk_track_unsupported:
    mov dword ptr [rbx+VK_UNSUPPORTED], 1
    jmp .Lvk_track_next
.Lvk_track_choose:
    cmp dword ptr [rbx+VK_TYPE], 1
    jne .Lvk_track_ok
    inc dword ptr [rbx+VM_VIDEO_COUNT]
    xor eax, eax                       # supported
    cmp dword ptr [rbx+VK_CODEC], 0
    je .Lvk_track_supported
    cmp dword ptr [rbx+VK_UNSUPPORTED], 0
    jne .Lvk_track_supported
    cmp qword ptr [rbx+VK_NUMBER], 0
    je .Lvk_track_supported
    cmp dword ptr [rbx+VK_LEAST], 255
    jne .Lvk_track_private_size
    xor edx, edx
    mov [rbx+VK_PRIVATE], rdx
    mov eax, 1
    jmp .Lvk_track_supported
.Lvk_track_private_size:
    mov rdx, [rbx+VK_PRIVATE_END]
    sub rdx, [rbx+VK_PRIVATE]
    mov ecx, [rbx+VK_LEAST]
    cmp rdx, rcx
    jb .Lvk_track_supported
    cmp rdx, VK_MAX_CONFIG
    ja .Lvk_track_supported
    mov eax, 1
.Lvk_track_supported:
    mov ecx, [rbx+VM_CHOICE]
    test ecx, ecx
    jz .Lvk_track_first
    cmp ecx, [rbx+VM_VIDEO_COUNT]
    jne .Lvk_track_ok
    test eax, eax
    jnz .Lvk_track_select
    mov dword ptr [rbx+VM_ERROR], 2
    jmp .Lvk_track_zero
.Lvk_track_first:
    test eax, eax
    jz .Lvk_track_ok
    cmp dword ptr [rbx+VK_ENABLED], 0
    je .Lvk_track_ok
    cmp dword ptr [rbx+VM_SELECTED], 0
    je .Lvk_track_select
    cmp dword ptr [rbx+VK_CHOSEN_DEFAULT], 0
    jne .Lvk_track_ok
    cmp dword ptr [rbx+VK_DEFAULT], 0
    je .Lvk_track_ok
.Lvk_track_select:
    mov dword ptr [rbx+VM_SELECTED], 1
    mov eax, [rbx+VK_CODEC]
    mov [rbx+VM_CODEC], eax
    xor eax, eax
    cmp dword ptr [rbx+VK_FLAT], 0
    jne .Lvk_track_turned
    mov eax, [rbx+VK_TURN]
.Lvk_track_turned:
    mov [rbx+VM_ROTATION], eax
    mov eax, [rbx+VK_PRIMARIES]
    mov [rbx+VM_PRIMARIES], eax
    mov eax, [rbx+VK_TRANSFER]
    mov [rbx+VM_TRANSFER], eax
    mov eax, [rbx+VK_MATRIX]
    mov [rbx+VM_MATRIX], eax
    mov eax, [rbx+VK_DEFAULT]
    mov [rbx+VK_CHOSEN_DEFAULT], eax
    mov rax, [rbx+VK_NUMBER]
    mov [rbx+VK_TRACK], rax
    mov [rbx+VM_TRACK_ID], eax
    mov rax, [rbx+VK_PRIVATE]
    mov [rbx+VM_CONFIG], rax
    mov [rbx+VM_CONFIG_BYTES], edx
    mov rax, [rbx+VK_ENTRY_DELAY]
    mov [rbx+VK_DELAY], rax
    mov rax, [rbx+VK_ENTRY_PERIOD]
    mov [rbx+VK_PERIOD], rax
.Lvk_track_ok:
    mov eax, 1
    jmp .Lvk_track_return
.Lvk_track_bad:
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_track_zero:
    xor eax, eax
.Lvk_track_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_track

# RCX=ctx,RDX=Tracks payload,R8=end ->1 with a selected track, else 0.
LOCALFN vk_tracks
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
.Lvk_tracks_next:
    cmp rsi, rdi
    jae .Lvk_tracks_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_tracks_return
    mov rsi, r8
    cmp eax, VK_ID_TRACK_ENTRY
    jne .Lvk_tracks_next
    call vk_track
    test eax, eax
    jnz .Lvk_tracks_next
    jmp .Lvk_tracks_return
.Lvk_tracks_done:
    mov eax, [rbx+VM_SELECTED]
    test eax, eax
    jnz .Lvk_tracks_return
    mov dword ptr [rbx+VM_ERROR], 2
.Lvk_tracks_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_tracks

# RCX=ctx,RDX=Block payload,R8=end,R9D=0 SimpleBlock,1 group with references,
# 2 group without ->1/0. Adds the selected track's picture; ticks stay raw.
LOCALFN vk_block
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 32
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
    mov r12d, r9d
    cmp rsi, rdi
    jae .Lvk_block_bad
    movzx eax, byte ptr [rsi]
    test eax, eax
    jz .Lvk_block_bad
    bsr ecx, eax
    mov r8d, 8
    sub r8d, ecx
    mov rdx, rdi
    sub rdx, rsi
    cmp rdx, r8
    jb .Lvk_block_bad
    mov edx, 1
    shl edx, cl
    dec edx
    and eax, edx
.Lvk_block_number:
    inc rsi
    dec r8d
    jz .Lvk_block_number_done
    shl rax, 8
    movzx edx, byte ptr [rsi]
    or rax, rdx
    jmp .Lvk_block_number
.Lvk_block_number_done:
    cmp rax, [rbx+VK_TRACK]
    jne .Lvk_block_ok                  # another track
    mov rax, rdi
    sub rax, rsi
    cmp rax, 3
    jb .Lvk_block_bad
    movzx eax, byte ptr [rsi+2]
    test eax, 6
    jnz .Lvk_block_unsupported         # laced pictures
    mov ecx, eax
    and ecx, 8
    shl ecx, 5                         # invisible -> VK_HIDDEN
    cmp r12d, 1
    je .Lvk_block_flags
    ja .Lvk_block_sync
    test eax, 0x80
    jz .Lvk_block_flags
.Lvk_block_sync:
    or ecx, VM_SYNC
.Lvk_block_flags:
    mov r12d, ecx
    movzx eax, word ptr [rsi]
    rol ax, 8
    movsx r13, ax
    add r13, [rbx+VK_CLUSTER]
    jo .Lvk_block_limit
    add rsi, 3
    sub rdi, rsi
    cmp rdi, 16777216
    ja .Lvk_block_limit
    cmp dword ptr [rbx+VM_COUNT], VM_MAX_SAMPLES
    jae .Lvk_block_limit
    mov rcx, rbx
    lea rdx, [rbx+VM_RECORDS]
    mov r8d, [rbx+VM_COUNT]
    inc r8d
    imul r8, r8, VM_RECORD_BYTES
    mov r9d, VM_MAX_RECORD_BYTES
    call vm_commit
    test rax, rax
    jz .Lvk_block_return
    mov ecx, [rbx+VM_COUNT]
    imul rcx, rcx, VM_RECORD_BYTES
    add rax, rcx
    sub rsi, [rbx+VM_BEGIN]
    mov [rax], rsi
    mov [rax+8], edi
    test edi, edi
    jnz .Lvk_block_store
    and r12d, VK_HIDDEN
    or r12d, VM_EMPTY
.Lvk_block_store:
    mov [rax+12], r12d
    mov [rax+16], r13
    mov qword ptr [rax+24], 0
    mov rcx, [rbx+VK_BLOCK_SPAN]
    mov [rax+32], rcx
    mov qword ptr [rax+40], 0
    inc dword ptr [rbx+VM_COUNT]
.Lvk_block_ok:
    mov eax, 1
    jmp .Lvk_block_return
.Lvk_block_unsupported:
    mov dword ptr [rbx+VM_ERROR], 2
    jmp .Lvk_block_zero
.Lvk_block_limit:
    mov dword ptr [rbx+VM_ERROR], 3
    jmp .Lvk_block_zero
.Lvk_block_bad:
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_block_zero:
    xor eax, eax
.Lvk_block_return:
    add rsp, 32
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_block

# RCX=ctx,RDX=BlockGroup payload,R8=end ->1/0. One Block, whose references and
# duration may follow it.
LOCALFN vk_group
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 40
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
    xor r12d, r12d                     # Block payload
    xor r13d, r13d
    mov r14d, 2
.Lvk_group_next:
    cmp rsi, rdi
    jae .Lvk_group_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_child
    test eax, eax
    jz .Lvk_group_return
    mov rsi, r8
    cmp eax, VK_ID_BLOCK
    je .Lvk_group_block
    cmp eax, VK_ID_BLOCK_SPAN
    je .Lvk_group_span
    cmp eax, VK_ID_REFERENCE
    jne .Lvk_group_next
    mov r14d, 1
    jmp .Lvk_group_next
.Lvk_group_block:
    test r12, r12
    jnz .Lvk_group_bad
    mov r12, rdx
    mov r13, r8
    jmp .Lvk_group_next
.Lvk_group_span:
    cmp qword ptr [rbx+VK_BLOCK_SPAN], 0
    jge .Lvk_group_bad
    call vk_uint
    cmp dword ptr [rbx+VM_ERROR], 0
    jne .Lvk_group_zero
    mov [rbx+VK_BLOCK_SPAN], rax
    jmp .Lvk_group_next
.Lvk_group_done:
    test r12, r12
    jz .Lvk_group_bad
    mov rcx, rbx
    mov rdx, r12
    mov r8, r13
    mov r9d, r14d
    call vk_block
    mov qword ptr [rbx+VK_BLOCK_SPAN], -1
    jmp .Lvk_group_return
.Lvk_group_bad:
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_group_zero:
    xor eax, eax
.Lvk_group_return:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_group

# RCX=ctx,RDX=Cluster payload,R8=end,R9D=unknown size ->RAX=the element after
# it, or 0. Its Timestamp may follow Blocks, so it is found first.
LOCALFN vk_cluster
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    sub rsp, 40
    mov rbx, rcx
    mov rsi, rdx
    mov rdi, r8
    mov r12d, r9d
    mov r13, rdx
.Lvk_cluster_clock:
    cmp rsi, rdi
    jae .Lvk_cluster_bad
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_element
    test eax, eax
    jz .Lvk_cluster_return
    test r12d, r12d
    jz .Lvk_cluster_clock_sized
    call vk_level1
    test r10d, r10d
    jnz .Lvk_cluster_bad
.Lvk_cluster_clock_sized:
    test r9d, r9d
    jnz .Lvk_cluster_bad
    mov rsi, r8
    cmp eax, VK_ID_TIMESTAMP
    jne .Lvk_cluster_clock
    call vk_uint
    cmp dword ptr [rbx+VM_ERROR], 0
    jne .Lvk_cluster_zero
    mov [rbx+VK_CLUSTER], rax
    xor r14d, r14d                     # timestamps met below
    mov rsi, r13
.Lvk_cluster_child:
    cmp rsi, rdi
    jae .Lvk_cluster_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_element
    test eax, eax
    jz .Lvk_cluster_return
    test r12d, r12d
    jz .Lvk_cluster_sized
    call vk_level1
    test r10d, r10d
    jnz .Lvk_cluster_done              # RSI still names that element
.Lvk_cluster_sized:
    test r9d, r9d
    jnz .Lvk_cluster_bad
    mov rsi, r8
    cmp eax, VK_ID_SIMPLE_BLOCK
    je .Lvk_cluster_simple
    cmp eax, VK_ID_BLOCK_GROUP
    je .Lvk_cluster_group
    cmp eax, VK_ID_TIMESTAMP
    jne .Lvk_cluster_child
    inc r14d
    cmp r14d, 1
    ja .Lvk_cluster_bad
    jmp .Lvk_cluster_child
.Lvk_cluster_simple:
    xor r9d, r9d
    call vk_block
    test eax, eax
    jnz .Lvk_cluster_child
    jmp .Lvk_cluster_return
.Lvk_cluster_group:
    call vk_group
    test eax, eax
    jnz .Lvk_cluster_child
    jmp .Lvk_cluster_return
.Lvk_cluster_done:
    mov rax, rsi
    jmp .Lvk_cluster_return
.Lvk_cluster_bad:
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_cluster_zero:
    xor eax, eax
.Lvk_cluster_return:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_cluster

# RCX=ctx,RAX=signed ticks ->RAX=nanoseconds,EDX=1, or EDX=0 on overflow.
LOCALFN vk_scale
    mov r8, rax
    sar r8, 63
    xor rax, r8
    sub rax, r8
    mul qword ptr [rcx+VK_SCALE]
    test rdx, rdx
    jnz .Lvk_scale_overflow
    test rax, rax
    js .Lvk_scale_overflow
    xor rax, r8
    sub rax, r8
    mov edx, 1
    ret
.Lvk_scale_overflow:
    xor edx, edx
    ret
ENDFN vk_scale

# RCX=ctx ->1/0. Ticks become nanoseconds. Matroska stores no decode times: use
# the earliest presentation time still to come, which never decreases and never
# follows the picture's own. A duration comes from BlockDuration, then
# DefaultDuration, then the average interval; it matters for the last picture
# shown, since any other lasts until the next one.
LOCALFN vk_times
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    mov rbx, rcx
    mov dword ptr [rbx+VM_MEDIA_SCALE], 1000000000
    mov dword ptr [rbx+VM_MOVIE_SCALE], 1000
    mov rsi, [rbx+VM_RECORDS]
    mov edi, [rbx+VM_COUNT]
    test edi, edi
    jz .Lvk_times_map
    mov r12, 0x7fffffffffffffff        # earliest and latest presentation
    mov r13, 0x8000000000000000
.Lvk_times_scale:
    mov rcx, rbx
    mov rax, [rsi+16]
    call vk_scale
    test edx, edx
    jz .Lvk_times_limit
    sub rax, [rbx+VK_DELAY]
    jo .Lvk_times_limit
    mov [rsi+24], rax
    cmp rax, r12
    cmovl r12, rax
    cmp rax, r13
    cmovg r13, rax
    mov rax, [rsi+32]
    test rax, rax
    js .Lvk_times_default
    call vk_scale
    test edx, edx
    jz .Lvk_times_limit
    jmp .Lvk_times_span
.Lvk_times_default:
    mov rax, [rbx+VK_PERIOD]
    test rax, rax
    jnz .Lvk_times_span
    mov rax, -1
.Lvk_times_span:
    mov [rsi+32], rax
    add rsi, VM_RECORD_BYTES
    dec edi
    jnz .Lvk_times_scale
    mov r14d, 41666667                 # a lone picture: one of 24 per second
    mov ecx, [rbx+VM_COUNT]
    dec ecx
    jz .Lvk_times_origin
    mov rax, r13
    sub rax, r12
    jo .Lvk_times_limit
    xor edx, edx
    div rcx
    mov r14, rax
.Lvk_times_origin:
    xor r15d, r15d                     # bias that keeps decode units unsigned
    test r12, r12
    jns .Lvk_times_back
    mov r15, r12
    neg r15
.Lvk_times_back:
    mov [rbx+VM_MEDIA_START], r15
    mov edi, [rbx+VM_COUNT]
    mov r12, 0x7fffffffffffffff
.Lvk_times_decode:
    sub rsi, VM_RECORD_BYTES
    mov rax, [rsi+24]
    cmp rax, r12
    cmovl r12, rax
    sub rax, r12
    jo .Lvk_times_limit
    mov [rsi+24], rax
    lea rax, [r12+r15]
    mov [rsi+16], rax
    cmp qword ptr [rsi+32], 0
    jge .Lvk_times_decoded
    mov [rsi+32], r14
.Lvk_times_decoded:
    dec edi
    jnz .Lvk_times_decode
.Lvk_times_map:
    mov rcx, rbx
    call vm_times
    test eax, eax
    jz .Lvk_times_return
    mov rsi, [rbx+VM_RECORDS]
    mov edi, [rbx+VM_COUNT]
.Lvk_times_hidden:
    test edi, edi
    jz .Lvk_times_ok
    test dword ptr [rsi+12], VK_HIDDEN
    jz .Lvk_times_shown
    and dword ptr [rsi+12], ~VK_HIDDEN
    mov qword ptr [rsi+40], 0
.Lvk_times_shown:
    add rsi, VM_RECORD_BYTES
    dec edi
    jmp .Lvk_times_hidden
.Lvk_times_ok:
    mov eax, 1
    jmp .Lvk_times_return
.Lvk_times_limit:
    mov dword ptr [rbx+VM_ERROR], 3
    xor eax, eax
.Lvk_times_return:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN vk_times

# RCX=new/closed 8192B ctx,RDX=mapped bytes,R8=size,R9=optional 24B options, all
# as video_mp4_open. Borrow input until video_mp4_close. 1 success/0 failure.
FN video_mkv_open
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 32
    mov rbx, rcx
    cmp qword ptr [rbx+VM_BEGIN], 0
    jne .Lvk_open_zero
    cmp qword ptr [rbx+VM_RECORDS], 0
    jne .Lvk_open_zero
    cmp qword ptr [rbx+VM_MDATS], 0
    jne .Lvk_open_zero
    cmp qword ptr [rbx+VM_SORT], 0
    jne .Lvk_open_zero
    mov rsi, rdx
    mov r12, r8
    mov r13, r9
    mov rdi, rbx
    mov ecx, VM_BYTES/8
    xor eax, eax
    rep stosq
    mov qword ptr [rbx+VM_EPOCH], 1
    mov qword ptr [rbx+VK_SCALE], 1000000
    mov qword ptr [rbx+VK_BLOCK_SPAN], -1
    test r13, r13
    jz .Lvk_open_input
    mov eax, [r13+4]
    test eax, ~VM_ACCEPT_ALL
    jnz .Lvk_open_bad
    mov [rbx+VM_ACCEPT], eax
    mov eax, [r13]
    mov [rbx+VM_CHOICE], eax
    mov rax, [r13+8]
    mov [rbx+VM_CANCEL], rax
    mov rax, [r13+16]
    test rax, rax
    jz .Lvk_open_bad
    mov [rbx+VM_EPOCH], rax
.Lvk_open_input:
    test rsi, rsi
    jz .Lvk_open_bad
    cmp r12, 8
    jb .Lvk_open_bad
    test r12, r12
    js .Lvk_open_limit
    add r12, rsi
    jc .Lvk_open_bad
    mov [rbx+VM_BEGIN], rsi
    mov [rbx+VM_END], r12
    mov rcx, rbx
    mov rdx, rsi
    mov r8, r12
    call vk_child
    test eax, eax
    jz .Lvk_open_zero
    cmp eax, VK_ID_EBML
    jne .Lvk_open_bad
    mov rsi, r8
    call vk_header
    test eax, eax
    jz .Lvk_open_zero
    mov rcx, rbx
    mov rdx, rsi
    mov r8, r12
    call vk_element
    test eax, eax
    jz .Lvk_open_zero
    cmp eax, VK_ID_SEGMENT
    jne .Lvk_open_bad
    mov rsi, rdx
    mov rdi, r8                        # an unknown size reaches the file's end
.Lvk_open_top:
    cmp rsi, rdi
    jae .Lvk_open_done
    mov rcx, rbx
    mov rdx, rsi
    mov r8, rdi
    call vk_element
    test eax, eax
    jz .Lvk_open_zero
    cmp eax, VK_ID_CLUSTER
    je .Lvk_open_cluster
    test r9d, r9d
    jnz .Lvk_open_bad                  # only Segment and Cluster may be unsized
    mov rsi, r8
    cmp eax, VK_ID_TRACKS
    je .Lvk_open_tracks
    cmp eax, VK_ID_INFO
    jne .Lvk_open_top
    test dword ptr [rbx+VK_SEEN], VK_SEEN_INFO
    jnz .Lvk_open_bad
    or dword ptr [rbx+VK_SEEN], VK_SEEN_INFO
    call vk_info
    test eax, eax
    jnz .Lvk_open_top
    jmp .Lvk_open_zero
.Lvk_open_tracks:
    test dword ptr [rbx+VK_SEEN], VK_SEEN_TRACKS
    jnz .Lvk_open_bad
    or dword ptr [rbx+VK_SEEN], VK_SEEN_TRACKS
    call vk_tracks
    test eax, eax
    jnz .Lvk_open_top
    jmp .Lvk_open_zero
.Lvk_open_cluster:
    test dword ptr [rbx+VK_SEEN], VK_SEEN_TRACKS
    jz .Lvk_open_bad
    call vk_cluster
    test rax, rax
    jz .Lvk_open_zero
    mov rsi, rax
    jmp .Lvk_open_top
.Lvk_open_done:
    test dword ptr [rbx+VK_SEEN], VK_SEEN_TRACKS
    jz .Lvk_open_bad
    mov rcx, rbx
    call vk_times
    test eax, eax
    jz .Lvk_open_zero
    mov rax, [rbx+VM_CANCEL]
    test rax, rax
    jz .Lvk_open_ready
    cmp dword ptr [rax], 0
    jne .Lvk_open_cancel
.Lvk_open_ready:
    mov dword ptr [rbx+VM_READY], 1
    mov eax, 1
    jmp .Lvk_open_return
.Lvk_open_cancel:
    mov dword ptr [rbx+VM_ERROR], 61
    jmp .Lvk_open_zero
.Lvk_open_limit:
    mov dword ptr [rbx+VM_ERROR], 3
    jmp .Lvk_open_zero
.Lvk_open_bad:
    mov dword ptr [rbx+VM_ERROR], 1
.Lvk_open_zero:
    xor eax, eax
.Lvk_open_return:
    add rsp, 32
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN video_mkv_open
