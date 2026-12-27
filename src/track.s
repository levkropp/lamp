# Original packet track layer for container demuxers. MIT, see LICENSE.
# A demuxer (Matroska/WebM, MP4) lists one audio track's packets in file
# order, names the codec and its configuration, and sets start/end trimming.
# track_finish validates every packet's duration with the codec, then
# track_read decodes packets in order, trimming to the presented range, and
# track_seek restarts from an earlier packet with the codec's pre-roll.
# Packets are pointers into the mapped input; nothing is copied at open.
.include "lamp.inc"
.globl track_active, track_codec, track_count, track_final_packet
.globl track_start_trim, track_end_trim, track_end_trim_ns, track_config, track_config_bytes
.globl track_pcm_channels, track_pcm_bits, track_pcm_flags
.globl track_unit_scale, track_start_units, track_end_units, track_edit
.globl track_start_trim_ns, track_start_trim_ns_active
.globl track_seek_preroll_ns
.globl track_packets, track_raw_total, track_pcm_prepared

.equ TK_PCM, 1
.equ TK_FLAC, 2
.equ TK_MPA, 3
.equ TK_VORBIS, 4
.equ TK_OPUS, 5
.equ TK_ALAC, 6
.equ TK_AAC, 7
.equ TK_AC3, 8
.equ TK_WAVPACK, 9
.equ TK_ADPCM, 10
.equ TK_SPEEX, 11
.equ TK_ENTRY, 24                   # pointer, raw start sample, bytes, samples
.equ TK_POINTER, 0
.equ TK_START, 8
.equ TK_BYTES, 16
.equ TK_SAMPLES, 20
.equ TK_CAP, 1 << 24                # packets
.equ TK_BUFFER, 262144              # stereo frames decoded per packet at most
.equ TK_OPUS_PREROLL, 3840          # 80 ms
.equ TK_MPA_RESERVOIR, 2048         # bytes of earlier frames for main data

.data
track_active: .long 0
track_codec: .long 0
track_count: .quad 0
track_committed: .quad 0
track_packets: .quad 0
track_buffer: .quad 0
track_config: .quad 0                # codec private data, owned by the demuxer
track_config_bytes: .long 0
track_pcm_channels: .long 0
track_pcm_bits: .long 0
track_pcm_flags: .long 0
track_pcm_prepared: .long 0           # validated native WAVE PCM state, internal
track_start_trim: .quad 0            # raw samples before the presented start
track_start_trim_ns: .quad 0         # container delay, overriding codec default when active
track_start_trim_ns_active: .long 0
track_seek_preroll_ns: .quad 0       # container's minimum history after a seek
track_seek_preroll_frames: .quad 0
track_end_trim: .quad 0              # raw samples after the presented end
track_end_trim_ns: .quad 0           # or nanoseconds, rounded at the codec rate
track_raw_total: .quad 0
track_final_packet: .long 0
track_unit_scale: .long 0            # MP4 media timescale, 0 when unused
track_edit: .long 0                  # 1 when an edit places the start
track_start_units: .quad 0           # first presented media unit (edit)
track_end_units: .quad 0             # presentation end in media units, 0 = none
track_end_frames: .quad 0
track_next: .quad 0                  # next packet to decode
track_raw: .quad 0                   # raw sample position of buffer[0]
track_used: .long 0
track_available: .long 0
track_primer: .long 0                # packets still to decode without output

.text
FN track_close
    sub rsp, 40
    call track_time_close
    call track_cuts_close
    mov rcx, [rip + track_packets]
    test rcx, rcx
    jz .Ltk_close_buffer
    call mem_free
    mov qword ptr [rip + track_packets], 0
.Ltk_close_buffer:
    mov rcx, [rip + track_buffer]
    test rcx, rcx
    jz .Ltk_close_codec
    call mem_free
    mov qword ptr [rip + track_buffer], 0
.Ltk_close_codec:
    cmp dword ptr [rip + track_codec], TK_VORBIS
    jne .Ltk_close_opus
    call vorbis_close
.Ltk_close_opus:
    cmp dword ptr [rip + track_codec], TK_OPUS
    jne .Ltk_close_flac
    call opus_close
.Ltk_close_flac:
    cmp dword ptr [rip + track_codec], TK_FLAC
    jne .Ltk_close_mpa
    call flac_ogg_close
.Ltk_close_mpa:
    cmp dword ptr [rip + track_codec], TK_MPA
    jne .Ltk_close_alac
    call mp3_close
.Ltk_close_alac:
    cmp dword ptr [rip + track_codec], TK_ALAC
    jne .Ltk_close_aac
    call alac_track_close
    call flac_ogg_close
.Ltk_close_aac:
    cmp dword ptr [rip + track_codec], TK_AAC
    jne .Ltk_close_ac3
    call aac_track_close
.Ltk_close_ac3:
    cmp dword ptr [rip + track_codec], TK_AC3
    jne .Ltk_close_wavpack
    call ac3_track_close
.Ltk_close_wavpack:
    cmp dword ptr [rip + track_codec], TK_WAVPACK
    jne .Ltk_close_adpcm
    call wv_track_close
.Ltk_close_adpcm:
    cmp dword ptr [rip + track_codec], TK_ADPCM
    jne .Ltk_close_speex
    call adpcm_track_close
.Ltk_close_speex:
    cmp dword ptr [rip + track_codec], TK_SPEEX
    jne .Ltk_close_done
    call speex_track_close
.Ltk_close_done:
    mov dword ptr [rip + track_pcm_prepared], 0
    mov dword ptr [rip + track_active], 0
    mov dword ptr [rip + track_codec], 0
    mov qword ptr [rip + track_count], 0
    mov qword ptr [rip + track_committed], 0
    mov qword ptr [rip + track_config], 0
    mov dword ptr [rip + track_config_bytes], 0
    mov qword ptr [rip + track_start_trim], 0
    mov qword ptr [rip + track_start_trim_ns], 0
    mov dword ptr [rip + track_start_trim_ns_active], 0
    mov qword ptr [rip + track_seek_preroll_ns], 0
    mov qword ptr [rip + track_seek_preroll_frames], 0
    mov qword ptr [rip + track_end_trim], 0
    mov qword ptr [rip + track_end_trim_ns], 0
    mov dword ptr [rip + track_unit_scale], 0
    mov qword ptr [rip + track_start_units], 0
    mov dword ptr [rip + track_edit], 0
    mov qword ptr [rip + track_end_units], 0
    mov qword ptr [rip + track_end_frames], 0
    add rsp, 40
    ret
ENDFN track_close

# ECX=codec -> EAX=1. Starts an empty packet list.
FN track_begin
    push rbx
    sub rsp, 32
    mov ebx, ecx
    call track_close
    mov [rip + track_codec], ebx
    mov ecx, TK_CAP*TK_ENTRY
    call mem_reserve
    mov [rip + track_packets], rax
    test rax, rax
    setnz al
    movzx eax, al
    add rsp, 32
    pop rbx
    ret
ENDFN track_begin

# RCX=packet in the mapping, EDX=bytes -> EAX=1. Empty packets are rejected.
FN track_add
    push rbx
    push rsi
    sub rsp, 40
    xor eax, eax
    test edx, edx
    jz .Ltk_add_return
    mov rbx, rcx
    mov esi, edx
    mov rax, [rip + track_count]
    cmp rax, TK_CAP
    jae .Ltk_add_full
    imul rax, rax, TK_ENTRY
    lea rcx, [rax + TK_ENTRY]
    cmp rcx, [rip + track_committed]
    jbe .Ltk_add_store
    mov rcx, [rip + track_packets]
    add rcx, [rip + track_committed]
    mov edx, 65536*TK_ENTRY/8
    call mem_commit
    test rax, rax
    jz .Ltk_add_full
    add qword ptr [rip + track_committed], 65536*TK_ENTRY/8
    mov rax, [rip + track_count]
    imul rax, rax, TK_ENTRY
.Ltk_add_store:
    add rax, [rip + track_packets]
    mov [rax + TK_POINTER], rbx
    mov [rax + TK_BYTES], esi
    mov qword ptr [rax + TK_START], 0
    mov dword ptr [rax + TK_SAMPLES], 0
    inc qword ptr [rip + track_count]
    mov eax, 1
    jmp .Ltk_add_return
.Ltk_add_full:
    xor eax, eax
.Ltk_add_return:
    add rsp, 40
    pop rsi
    pop rbx
    ret
ENDFN track_add

# RCX=first packet of a Block, RDX=unsigned Cluster Timestamp,
# R8D=signed 16-bit relative timestamp ->1/0. Reuses fields not scanned yet;
# no timestamp index is allocated while parsing a normally timed file.
FN track_time_mark
    cmp rcx, [rip + track_count]
    jae .Ltk_mark_bad
    cmp r8d, -32768
    jl .Ltk_mark_bad
    cmp r8d, 32767
    jg .Ltk_mark_bad
    imul rax, rcx, TK_ENTRY
    add rax, [rip + track_packets]
    mov [rax + TK_START], rdx
    movzx r8d, r8w
    or r8d, 0x80000000
    mov [rax + TK_SAMPLES], r8d
    mov eax, 1
    ret
.Ltk_mark_bad:
    xor eax, eax
    ret
ENDFN track_time_mark

# RCX=packet, EDX=signed 32-bit timestamp in the selected clock ticks.
# FLV uses a signed millisecond field, wider than Matroska's relative word.
FN track_time_mark_signed
    cmp rcx, [rip + track_count]
    jae .Ltk_mark_signed_bad
    imul rax, rcx, TK_ENTRY
    add rax, [rip + track_packets]
    movsxd rdx, edx
    mov [rax + TK_START], rdx
    mov dword ptr [rax + TK_SAMPLES], 0xc0000000
    mov eax, 1
    ret
.Ltk_mark_signed_bad:
    xor eax, eax
    ret
ENDFN track_time_mark_signed

# RCX=packet, RDX=signed absolute nanoseconds. A gathered tag can begin
# inside a sample/frame; this carries its precise next-frame adjustment.
FN track_time_mark_ns
    cmp rcx, [rip + track_count]
    jae .Ltk_mark_ns_bad
    imul rax, rcx, TK_ENTRY
    add rax, [rip + track_packets]
    mov [rax + TK_START], rdx
    mov dword ptr [rax + TK_SAMPLES], 0xa0000000
    mov eax, 1
    ret
.Ltk_mark_ns_bad:
    xor eax, eax
    ret
ENDFN track_time_mark_ns

# RCX=data, EDX=bytes, R8D=limit -> EAX=1. Extends the previous packet when
# the data follows it directly and the total stays within the limit (PCM).
FN track_append
    mov rax, [rip + track_count]
    test rax, rax
    jz track_add
    dec rax
    imul rax, rax, TK_ENTRY
    add rax, [rip + track_packets]
    mov r9d, [rax + TK_BYTES]
    mov r10, [rax + TK_POINTER]
    add r10, r9
    cmp r10, rcx
    jne track_add
    add r9d, edx
    cmp r9d, r8d
    ja track_add
    mov [rax + TK_BYTES], r9d
    mov eax, 1
    ret
ENDFN track_append

# RCX=packet entry -> EAX=samples or -1 (codec duration scan).
LOCALFN track_samples
    sub rsp, 40
    mov edx, [rcx + TK_BYTES]
    mov rcx, [rcx + TK_POINTER]
    mov eax, [rip + track_codec]
    cmp eax, TK_OPUS
    je .Ltk_samples_opus
    cmp eax, TK_VORBIS
    je .Ltk_samples_vorbis
    cmp eax, TK_FLAC
    je .Ltk_samples_flac
    cmp eax, TK_MPA
    je .Ltk_samples_mpa
    cmp eax, TK_ALAC
    je .Ltk_samples_alac
    cmp eax, TK_AAC
    je .Ltk_samples_aac
    cmp eax, TK_AC3
    je .Ltk_samples_ac3
    cmp eax, TK_WAVPACK
    je .Ltk_samples_wavpack
    cmp eax, TK_ADPCM
    je .Ltk_samples_adpcm
    cmp eax, TK_SPEEX
    je .Ltk_samples_speex
    call pcm_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_opus:
    call opus_track_samples
    test eax, eax
    jnz .Ltk_samples_return
    mov eax, -1
    jmp .Ltk_samples_return
.Ltk_samples_vorbis:
    call vorbis_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_flac:
    call flac_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_mpa:
    call mpa_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_alac:
    call alac_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_aac:
    call aac_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_ac3:
    call ac3_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_wavpack:
    call wv_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_adpcm:
    call adpcm_track_samples
    jmp .Ltk_samples_return
.Ltk_samples_speex:
    call speex_track_samples
.Ltk_samples_return:
    add rsp, 40
    ret
ENDFN track_samples

# RCX=packet entry -> EAX=frames decoded into track_buffer, or -1.
LOCALFN track_decode
    sub rsp, 40
    mov [rsp + 32], rcx
    mov edx, [rcx + TK_BYTES]
    mov rcx, [rcx + TK_POINTER]
    mov r8, [rip + track_buffer]
    mov r9d, TK_BUFFER
    mov eax, [rip + track_codec]
    cmp eax, TK_OPUS
    je .Ltk_decode_opus
    cmp eax, TK_VORBIS
    je .Ltk_decode_vorbis
    cmp eax, TK_FLAC
    je .Ltk_decode_flac
    cmp eax, TK_MPA
    je .Ltk_decode_mpa
    cmp eax, TK_ALAC
    je .Ltk_decode_alac
    cmp eax, TK_AAC
    je .Ltk_decode_aac
    cmp eax, TK_AC3
    je .Ltk_decode_ac3
    cmp eax, TK_WAVPACK
    je .Ltk_decode_wavpack
    cmp eax, TK_ADPCM
    je .Ltk_decode_adpcm
    cmp eax, TK_SPEEX
    je .Ltk_decode_speex
    call pcm_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_opus:
    call opus_track_decode
    test eax, eax
    jnz .Ltk_decode_return
    mov eax, -1
    jmp .Ltk_decode_return
.Ltk_decode_vorbis:
    call vorbis_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_flac:
    call flac_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_mpa:
    call mpa_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_alac:
    call alac_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_aac:
    call aac_track_decode
    test eax, eax
    jnz .Ltk_decode_return
    mov eax, -1
    jmp .Ltk_decode_return
.Ltk_decode_ac3:
    mov rax, [rip + track_count]
    imul rax, rax, TK_ENTRY
    add rax, [rip + track_packets]
    mov rdx, [rsp + 32]
    add rdx, TK_ENTRY
    xor ecx, ecx
    cmp rdx, rax
    jae .Ltk_decode_ac3_no_next
    mov rcx, [rdx + TK_POINTER]
    mov edx, [rdx + TK_BYTES]
    jmp .Ltk_decode_ac3_next_ready
.Ltk_decode_ac3_no_next:
    xor edx, edx
.Ltk_decode_ac3_next_ready:
    call ac3_track_lookahead
    mov rax, [rsp + 32]
    mov rcx, [rax + TK_POINTER]
    mov edx, [rax + TK_BYTES]
    mov r8, [rip + track_buffer]
    mov r9d, TK_BUFFER
    call ac3_track_decode
    test eax, eax
    jnz .Ltk_decode_return
    mov eax, -1
    jmp .Ltk_decode_return
.Ltk_decode_wavpack:
    call wv_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_adpcm:
    call adpcm_track_decode
    jmp .Ltk_decode_return
.Ltk_decode_speex:
    call speex_track_decode
.Ltk_decode_return:
    add rsp, 40
    ret
ENDFN track_decode

# RCX=raw position of the packet decoded next. Clears codec history.
LOCALFN track_reset_codec
    sub rsp, 40
    mov eax, [rip + track_codec]
    cmp eax, TK_OPUS
    je .Ltk_reset_opus
    cmp eax, TK_VORBIS
    je .Ltk_reset_vorbis
    cmp eax, TK_FLAC
    je .Ltk_reset_flac
    cmp eax, TK_AAC
    je .Ltk_reset_aac
    cmp eax, TK_AC3
    je .Ltk_reset_ac3
    cmp eax, TK_ADPCM
    je .Ltk_reset_adpcm
    cmp eax, TK_SPEEX
    je .Ltk_reset_speex
    cmp eax, TK_MPA
    jne .Ltk_reset_return
    call mpa_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_aac:
    call aac_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_ac3:
    call ac3_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_adpcm:
    call adpcm_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_opus:
    call opus_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_vorbis:
    call vorbis_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_flac:
    call flac_track_reset
    jmp .Ltk_reset_return
.Ltk_reset_speex:
    call speex_track_reset
.Ltk_reset_return:
    add rsp, 40
    ret
ENDFN track_reset_codec

# Opens the codec from track_config (or the first packet), scans every
# packet's duration and publishes sample_rate, total_frames and the format.
# EAX=1 on success.
FN track_finish
    push rbx
    push rsi
    push rdi
    push r12
    sub rsp, 40
    cmp qword ptr [rip + track_count], 0
    jne .Ltk_finish_allocate
    cmp dword ptr [rip + track_codec], TK_PCM
    jne .Ltk_finish_bad
.Ltk_finish_allocate:
    mov ecx, TK_BUFFER*8
    call mem_alloc
    mov [rip + track_buffer], rax
    test rax, rax
    jz .Ltk_finish_bad
    mov rcx, [rip + track_config]
    mov edx, [rip + track_config_bytes]
    mov eax, [rip + track_codec]
    cmp eax, TK_OPUS
    je .Ltk_open_opus
    cmp eax, TK_VORBIS
    je .Ltk_open_vorbis
    cmp eax, TK_FLAC
    je .Ltk_open_flac
    cmp eax, TK_MPA
    je .Ltk_open_mpa
    cmp eax, TK_ALAC
    je .Ltk_open_alac
    cmp eax, TK_AAC
    je .Ltk_open_aac
    cmp eax, TK_AC3
    je .Ltk_open_ac3
    cmp eax, TK_WAVPACK
    je .Ltk_open_wavpack
    cmp eax, TK_ADPCM
    je .Ltk_open_adpcm
    cmp eax, TK_SPEEX
    je .Ltk_open_speex
    cmp dword ptr [rip + track_pcm_prepared], 0
    jne .Ltk_open_pcm_prepared
    mov ecx, [rip + track_pcm_channels]
    mov edx, [rip + track_pcm_bits]
    mov r8d, [rip + track_pcm_flags]
    call pcm_track_open
    jmp .Ltk_opened
.Ltk_open_pcm_prepared:
    # wav_track_packetize keeps the native reader's validated precision,
    # speaker mask and mixing state. Ordinary container PCM initializes it.
    mov eax, 1
    jmp .Ltk_opened
.Ltk_open_alac:
    call alac_track_open
    jmp .Ltk_opened
.Ltk_open_aac:
    mov rax, [rip + track_packets]       # the first packet is probed for SBR
    mov r8, [rax + TK_POINTER]
    mov r9d, [rax + TK_BYTES]
    call aac_track_open
    jmp .Ltk_opened
.Ltk_open_ac3:
    mov rax, [rip + track_packets]       # sync frames describe the stream
    mov r8, [rax + TK_POINTER]
    mov r9d, [rax + TK_BYTES]
    call ac3_track_open
    jmp .Ltk_opened
.Ltk_open_adpcm:
    call adpcm_track_open                # RCX/EDX: the WAVE fmt chunk
    jmp .Ltk_opened
.Ltk_open_wavpack:
    mov rax, [rip + track_packets]       # the first frame describes the stream
    mov r8, [rax + TK_POINTER]
    mov r9d, [rax + TK_BYTES]
    call wv_track_open
    jmp .Ltk_opened
.Ltk_open_opus:
    call opus_track_open
    test eax, eax
    jz .Ltk_finish_bad
    cmp dword ptr [rip + track_edit], 0
    jne .Ltk_open_opus_edit               # an MP4 edit already places the start
    mov eax, [rip + op_preskip]          # OpusHead pre-skip trims the start
    mov [rip + track_start_trim], rax
.Ltk_open_opus_edit:
    mov eax, 1
    jmp .Ltk_opened
.Ltk_open_vorbis:
    call vorbis_track_open
    jmp .Ltk_opened
.Ltk_open_flac:
    call flac_track_open
    jmp .Ltk_opened
.Ltk_open_speex:
    call speex_track_open
    jmp .Ltk_opened
.Ltk_open_mpa:
    mov rax, [rip + track_packets]
    mov rcx, [rax + TK_POINTER]
    mov edx, [rax + TK_BYTES]
    call mpa_track_open
.Ltk_opened:
    test eax, eax
    jz .Ltk_finish_bad
    # MP4 timing: media units -> samples at the codec rate, rounded.
    mov ecx, [rip + track_unit_scale]
    test ecx, ecx
    jz .Ltk_units_ready
    mov r8d, [rip + sample_rate]
    mov r9, rcx
    shr r9, 1
    cmp dword ptr [rip + track_edit], 0
    je .Ltk_units_end
    mov rax, [rip + track_start_units]
    mul r8
    add rax, r9
    adc rdx, 0
    cmp rdx, rcx
    jae .Ltk_finish_bad
    div rcx
    mov [rip + track_start_trim], rax
.Ltk_units_end:
    mov rax, [rip + track_end_units]
    mul r8
    add rax, r9
    adc rdx, 0
    cmp rdx, rcx
    jae .Ltk_finish_bad
    div rcx
    mov [rip + track_end_frames], rax
.Ltk_units_ready:
    cmp dword ptr [rip + track_start_trim_ns_active], 0
    je .Ltk_delay_ready
    mov rax, [rip + track_start_trim_ns]
    mov ecx, [rip + sample_rate]
    mul rcx
    add rax, 500000000
    adc rdx, 0
    mov ecx, 1000000000
    cmp rdx, rcx
    jae .Ltk_finish_bad
    div rcx
    mov [rip + track_start_trim], rax   # do not add OpusHead pre-skip twice
    cmp dword ptr [rip + track_codec], TK_VORBIS
    jne .Ltk_delay_ready
    # The delay counts from the first packet, which decodes to no samples but
    # occupies coded time. Trim only the part of the delay that follows it.
    # The block clocks confirm this below, or restore the whole trim.
    mov rax, [rip + track_packets]
    mov rcx, [rax + TK_POINTER]
    mov edx, [rax + TK_BYTES]
    call vorbis_track_lead
    cmp eax, -1
    je .Ltk_finish_bad
    mov [rip + track_time_lead], rax
    mov dword ptr [rip + track_time_lead_state], 2
    mov rcx, [rip + track_start_trim]
    mov [rip + track_time_delay], rcx
    sub rcx, rax
    jae .Ltk_delay_lead
    neg rcx
    mov [rip + track_time_rest], rcx
    xor ecx, ecx
.Ltk_delay_lead:
    mov [rip + track_start_trim], rcx
.Ltk_delay_ready:
    mov rax, [rip + track_end_trim_ns]
    test rax, rax
    jz .Ltk_trim_ready
    mov ecx, [rip + sample_rate]         # round(ns * rate / 1e9)
    mul rcx
    add rax, 500000000
    adc rdx, 0
    mov ecx, 1000000000
    cmp rdx, rcx
    jae .Ltk_finish_bad
    div rcx
    mov [rip + track_end_trim], rax
.Ltk_trim_ready:
    # A minimum decode duration rounds upward, unlike presentation trimming.
    mov rax, [rip + track_seek_preroll_ns]
    mov ecx, [rip + sample_rate]
    mul rcx
    add rax, 999999999
    adc rdx, 0
    mov ecx, 1000000000
    cmp rdx, rcx
    jae .Ltk_finish_bad
    div rcx
    mov [rip + track_seek_preroll_frames], rax
    # Every packet's duration, from the codec; raw starts accumulate.
    mov rsi, [rip + track_packets]
    xor ebx, ebx                         # packet
    xor edi, edi                         # raw position
.Ltk_scan:
    cmp rbx, [rip + track_count]
    jae .Ltk_scan_done
    mov rax, [rip + ogg_cancel_ptr]
    test rax, rax
    jz .Ltk_scan_continue
    cmp dword ptr [rax], 0
    jne .Ltk_finish_bad
.Ltk_scan_continue:
    cmp dword ptr [rip + track_time_enabled], 0
    je .Ltk_scan_clock_ready
    mov eax, [rsi + TK_SAMPLES]
    test eax, 0x80000000
    jz .Ltk_scan_clock_ready
    test eax, 0x20000000
    jnz .Ltk_scan_ns_clock
    test eax, 0x40000000
    jnz .Ltk_scan_signed_clock
    movsx r8d, ax
    mov rdx, [rsi + TK_START]
    jmp .Ltk_scan_anchor
.Ltk_scan_signed_clock:
    mov r8d, [rsi + TK_START]
    xor edx, edx
.Ltk_scan_anchor:
    xor ecx, ecx                         # the first packet starts coded time
    test rbx, rbx
    jz .Ltk_scan_anchor_clock
    mov rcx, rdi
    add rcx, [rip + track_time_lead]
.Ltk_scan_anchor_clock:
    call track_time_anchor
    jmp .Ltk_scan_clock_checked
.Ltk_scan_ns_clock:
    mov rcx, rdi
    mov rdx, [rsi + TK_START]
    call track_time_anchor_ns
.Ltk_scan_clock_checked:
    test eax, eax
    jz .Ltk_finish_bad
.Ltk_scan_clock_ready:
    mov [rsi + TK_START], rdi
    mov rcx, rsi
    call track_samples
    cmp eax, -1
    je .Ltk_finish_bad
    cmp eax, TK_BUFFER
    ja .Ltk_finish_bad
    mov [rsi + TK_SAMPLES], eax
    add rdi, rax
    add rsi, TK_ENTRY
    inc rbx
    jmp .Ltk_scan
.Ltk_scan_done:
    mov [rip + track_raw_total], rdi
    # A presentation end trims whatever decodes after it.
    mov rax, [rip + track_end_frames]
    test rax, rax
    jz .Ltk_scan_total
    cmp rax, [rip + track_start_trim]
    jbe .Ltk_finish_bad                  # nothing presented
    mov rcx, rdi
    sub rcx, rax
    jbe .Ltk_scan_total
    mov [rip + track_end_trim], rcx
.Ltk_scan_total:
    mov rax, rdi
    sub rax, [rip + track_start_trim]
    jc .Ltk_finish_bad
    sub rax, [rip + track_end_trim]
    jc .Ltk_finish_bad
    mov [rip + total_frames], rax
    cmp dword ptr [rip + track_codec], TK_FLAC
    jne .Ltk_finish_declared
    mov rcx, [rip + flac_declared_frames]   # STREAMINFO total, when declared
    test rcx, rcx
    jz .Ltk_finish_declared
    cmp rcx, rdi
    jne .Ltk_finish_bad
.Ltk_finish_declared:
    mov rcx, [rip + track_packets]
    mov rdx, [rip + track_count]
    mov r8, [rip + track_raw_total]
    call track_cuts_finish
    test eax, eax
    jz .Ltk_finish_bad
    mov rcx, rdi
    call track_time_finish
    test eax, eax
    jz .Ltk_finish_bad
    xor ecx, ecx
    call track_restart
    mov dword ptr [rip + track_active], 1
    mov eax, 1
    jmp .Ltk_finish_return
.Ltk_finish_bad:
    cmp dword ptr [rip + decode_error], 0
    jne .Ltk_finish_failed
    mov dword ptr [rip + decode_error], 60
.Ltk_finish_failed:
    xor eax, eax
.Ltk_finish_return:
    add rsp, 40
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN track_finish

# RCX=packet to decode next, after a codec reset. Vorbis decodes one primer
# packet first, which yields no output.
LOCALFN track_restart
    push rbx
    sub rsp, 32
    mov rbx, rcx
    mov [rip + track_next], rbx
    mov dword ptr [rip + track_used], 0
    mov dword ptr [rip + track_available], 0
    mov dword ptr [rip + track_primer], 0
    cmp qword ptr [rip + track_count], 0
    je .Ltk_restart_empty
    imul rax, rbx, TK_ENTRY
    add rax, [rip + track_packets]
    mov rcx, [rax + TK_START]
    mov [rip + track_raw], rcx
    call track_reset_codec
    jmp .Ltk_restart_done
.Ltk_restart_empty:
    mov qword ptr [rip + track_raw], 0
.Ltk_restart_done:
    add rsp, 32
    pop rbx
    ret
ENDFN track_restart

# RCX=stereo float output, EDX=frame capacity -> EAX=frames; 0 at the end or
# on error (decode_error set).
FN track_read
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    sub rsp, 32
    mov rdi, rcx
    mov r12d, edx
    xor ebx, ebx
    cmp dword ptr [rip + track_active], 0
    je .Ltk_read_done
.Ltk_read_next:
    cmp ebx, r12d
    jae .Ltk_read_done
    cmp dword ptr [rip + decode_error], 0
    jne .Ltk_read_done
    # Cancellation also stops already decoded PCM, before copying it out.
    mov rax, [rip + ogg_cancel_ptr]
    test rax, rax
    jz .Ltk_read_not_cancelled
    cmp dword ptr [rax], 0
    je .Ltk_read_not_cancelled
    mov dword ptr [rip + decode_error], 61
    jmp .Ltk_read_done
.Ltk_read_not_cancelled:
    mov eax, [rip + track_used]
    cmp eax, [rip + track_available]
    jb .Ltk_read_copy
    # Decode the next packet.
    mov rax, [rip + track_next]
    cmp rax, [rip + track_count]
    jae .Ltk_read_done
    mov rcx, [rip + track_count]
    dec rcx
    cmp rax, rcx
    sete cl
    movzx ecx, cl
    mov [rip + track_final_packet], ecx
    imul rsi, rax, TK_ENTRY
    add rsi, [rip + track_packets]
    mov rcx, rsi
    call track_decode
    cmp eax, -1
    je .Ltk_read_bad
    inc qword ptr [rip + track_next]
    mov rcx, [rsi + TK_START]
    mov [rip + track_raw], rcx
    cmp dword ptr [rip + track_primer], 0
    je .Ltk_read_counted
    dec dword ptr [rip + track_primer]
    mov dword ptr [rip + track_used], 0
    mov dword ptr [rip + track_available], 0
    jmp .Ltk_read_next
.Ltk_read_counted:
    cmp eax, [rsi + TK_SAMPLES]
    jne .Ltk_read_bad                    # decoding must match the scan
    # Present only raw positions in [start trim, raw total - end trim).
    mov r13d, eax
    mov rax, [rip + track_start_trim]
    sub rax, rcx
    jbe .Ltk_read_head_done
    cmp rax, r13
    cmova rax, r13
    jmp .Ltk_read_head
.Ltk_read_head_done:
    xor eax, eax
.Ltk_read_head:
    mov [rip + track_used], eax
    mov rax, [rip + track_raw_total]
    sub rax, [rip + track_end_trim]
    sub rax, rcx
    jbe .Ltk_read_tail_empty
    cmp rax, r13
    cmova rax, r13
    jmp .Ltk_read_tail
.Ltk_read_tail_empty:
    xor eax, eax
.Ltk_read_tail:
    mov [rip + track_available], eax
    cmp dword ptr [rip + track_cut_count], 0
    je .Ltk_read_cut_ready
    mov r8d, eax
    mov edx, [rip + track_used]
    mov rcx, [rip + track_raw]
    call track_cut_buffer
    mov [rip + track_used], eax
    mov [rip + track_available], edx
    mov eax, edx
.Ltk_read_cut_ready:
    cmp [rip + track_used], eax
    jbe .Ltk_read_next
    mov [rip + track_used], eax
    jmp .Ltk_read_next
.Ltk_read_copy:
    mov ecx, [rip + track_available]
    sub ecx, eax
    mov edx, r12d
    sub edx, ebx
    cmp ecx, edx
    cmova ecx, edx
    mov rsi, [rip + track_buffer]
    lea rsi, [rsi + rax*8]
    add [rip + track_used], ecx
    add ebx, ecx
    rep movsq
    jmp .Ltk_read_next
.Ltk_read_bad:
    cmp dword ptr [rip + decode_error], 0
    jne .Ltk_read_done
    mov dword ptr [rip + decode_error], 62
.Ltk_read_done:
    mov eax, ebx
    add rsp, 32
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN track_read

# RCX=presented frame -> RAX=resume frame at or
# before it. Restarts at the packet holding the target, moved back by the
# codec's pre-roll: Opus 80 ms, MPEG audio two frames (Layer III also earlier
# frames holding up to 2 KiB of reservoir data), Vorbis, AAC and AC-3 one
# primer packet whose output is skipped, HE-AAC two, IMA4 one. FLAC, ALAC,
# WavPack, other ADPCM and PCM packets decode independently. Speex rebuilds
# its complete prediction/noise history from packet0 for exact seeking.
# A container minimum moves the search target back first; codec-specific
# history/primer rules can only move the actual decode start earlier.
FN track_seek
    push rbx
    push rsi
    push rdi
    sub rsp, 32
    xor eax, eax
    cmp dword ptr [rip + track_active], 0
    je .Ltk_seek_return
    mov rax, [rip + ogg_cancel_ptr]
    test rax, rax
    jz .Ltk_seek_not_cancelled
    cmp dword ptr [rax], 0
    mov eax, 0
    jne .Ltk_seek_return
.Ltk_seek_not_cancelled:
    cmp qword ptr [rip + track_count], 0
    jne .Ltk_seek_has_packets
    xor eax, eax
    jmp .Ltk_seek_return
.Ltk_seek_has_packets:
    test rcx, rcx
    jz .Ltk_seek_from_zero              # reset even after earlier reads/seeks
    mov rax, [rip + total_frames]
    cmp dword ptr [rip + track_time_active], 0
    je .Ltk_seek_bound_ready
    mov rax, [rip + track_time_source_frames]
.Ltk_seek_bound_ready:
    cmp rcx, rax
    cmova rcx, rax
    call track_cut_to_raw
    mov rdi, rax
    mov rsi, rax
    sub rsi, [rip + track_seek_preroll_frames]
    jae .Ltk_seek_history_ready
    xor esi, esi
.Ltk_seek_history_ready:
    # Last packet whose raw start is at or before the history cutoff.
    xor r8d, r8d
    mov r9, [rip + track_count]
.Ltk_seek_search:
    mov rdx, r9
    sub rdx, r8
    cmp rdx, 1
    jbe .Ltk_seek_found
    shr rdx, 1
    add rdx, r8
    imul rax, rdx, TK_ENTRY
    add rax, [rip + track_packets]
    cmp [rax + TK_START], rsi
    ja .Ltk_seek_upper
    mov r8, rdx
    jmp .Ltk_seek_search
.Ltk_seek_upper:
    mov r9, rdx
    jmp .Ltk_seek_search
.Ltk_seek_found:
    mov rbx, r8                          # packet holding the target
    mov eax, [rip + track_codec]
    cmp eax, TK_SPEEX
    je .Ltk_seek_from_zero
    cmp eax, TK_OPUS
    je .Ltk_seek_opus
    cmp eax, TK_MPA
    je .Ltk_seek_mpa
    cmp eax, TK_VORBIS
    je .Ltk_seek_primer
    cmp eax, TK_AAC
    je .Ltk_seek_primer
    cmp eax, TK_AC3
    jne .Ltk_seek_after_ac3
    # One extra packet covers the preceding ECPL carrier for a one-block
    # E-AC-3 frame. The usual primer below rebuilds the channel overlap.
    cmp dword ptr [rip + ac3_enhanced], 0
    je .Ltk_seek_primer
    test rbx, rbx
    jz .Ltk_seek_restart
    lea rax, [rbx - 1]
    imul rax, rax, TK_ENTRY
    add rax, [rip + track_packets]
    cmp dword ptr [rax + TK_SAMPLES], 256
    jne .Ltk_seek_primer
    dec rbx
    jmp .Ltk_seek_primer
.Ltk_seek_after_ac3:
    cmp eax, TK_ADPCM
    jne .Ltk_seek_restart
    cmp dword ptr [rip + adpcm_primer], 0  # IMA4 headers continue the state
    jne .Ltk_seek_primer
    jmp .Ltk_seek_restart
.Ltk_seek_opus:
    # Back up until at least 80 ms precede the target.
    mov rsi, rdi
    sub rsi, TK_OPUS_PREROLL
    jbe .Ltk_seek_from_zero
.Ltk_seek_opus_back:
    test rbx, rbx
    jz .Ltk_seek_restart
    imul rax, rbx, TK_ENTRY
    add rax, [rip + track_packets]
    cmp [rax + TK_START], rsi
    jbe .Ltk_seek_restart
    dec rbx
    jmp .Ltk_seek_opus_back
.Ltk_seek_mpa:
    # Two whole frames rebuild synthesis/overlap history; frames before
    # them refill the bit reservoir.
    sub rbx, 2
    jbe .Ltk_seek_from_zero
    cmp dword ptr [rip + mp_layer], 3
    jne .Ltk_seek_restart                # Layers I/II have no reservoir
    xor esi, esi
.Ltk_seek_mpa_back:
    mov rax, [rip + ogg_cancel_ptr]
    test rax, rax
    jz .Ltk_seek_mpa_not_cancelled
    cmp dword ptr [rax], 0
    je .Ltk_seek_mpa_not_cancelled
    xor eax, eax
    jmp .Ltk_seek_return
.Ltk_seek_mpa_not_cancelled:
    test rbx, rbx
    jz .Ltk_seek_restart
    cmp esi, TK_MPA_RESERVOIR
    jae .Ltk_seek_restart
    dec rbx
    imul rax, rbx, TK_ENTRY
    add rax, [rip + track_packets]
    mov edx, [rax + TK_BYTES]
    mov rcx, [rax + TK_POINTER]
    call mpa_reservoir_bytes
    add esi, eax
    jmp .Ltk_seek_mpa_back
.Ltk_seek_primer:
    # Primer packets rebuild the overlap; their output is skipped. HE-AAC
    # needs two: SBR filters the previous frame's core output as well.
    # ADPCM names its count (IMA4 one, G.726 and G.722 more).
    mov esi, 1
    cmp dword ptr [rip + track_codec], TK_ADPCM
    jne .Ltk_seek_primer_aac
    mov esi, [rip + adpcm_primer]
    jmp .Ltk_seek_primer_count
.Ltk_seek_primer_aac:
    cmp dword ptr [rip + track_codec], TK_AAC
    jne .Ltk_seek_primer_count
    add esi, [rip + sbr_active]
.Ltk_seek_primer_count:
    cmp rsi, rbx
    cmova esi, ebx
    test esi, esi
    jz .Ltk_seek_restart
    mov rcx, rbx
    sub rcx, rsi
    call track_restart                   # resets the codec
    mov [rip + track_primer], esi
    imul rax, rbx, TK_ENTRY
    add rax, [rip + track_packets]
    mov rax, [rax + TK_START]
    jmp .Ltk_seek_position
.Ltk_seek_from_zero:
    xor ebx, ebx
.Ltk_seek_restart:
    mov rcx, rbx
    call track_restart
    imul rax, rbx, TK_ENTRY
    add rax, [rip + track_packets]
    mov rax, [rax + TK_START]
.Ltk_seek_position:
    mov rcx, rax
    call track_cut_to_presented
.Ltk_seek_return:
    add rsp, 32
    pop rdi
    pop rsi
    pop rbx
    ret
ENDFN track_seek
