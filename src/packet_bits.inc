# Most-significant-bit-first reader over PK_BR_PTR..PK_BR_END, without emulation
# prevention. Both functions keep RCX, R9-R11 and the saved registers.
# RCX=ctx ->EAX=next bit; past the end sets the sticky error.
LOCALFN pk_bit
    cmp dword ptr [rcx+PK_BR_BITS], 0
    jne .Lpk_bit_ready
    mov rdx, [rcx+PK_BR_PTR]
    cmp rdx, [rcx+PK_BR_END]
    jae .Lpk_bit_bad
    movzx eax, byte ptr [rdx]
    inc rdx
    mov [rcx+PK_BR_PTR], rdx
    mov [rcx+PK_BR_BYTE], eax
    mov dword ptr [rcx+PK_BR_BITS], 8
.Lpk_bit_ready:
    dec dword ptr [rcx+PK_BR_BITS]
    mov eax, [rcx+PK_BR_BYTE]
    lea edx, [rax+rax]
    mov [rcx+PK_BR_BYTE], edx
    shr eax, 7
    and eax, 1
    ret
.Lpk_bit_bad:
    mov dword ptr [rcx+PK_ERROR], 1
    xor eax, eax
    ret
ENDFN pk_bit

# RCX=ctx,EDX=0..32 ->EAX=unsigned bits.
LOCALFN pk_bits
    push rsi
    push rdi
    sub rsp, 40
    mov esi, edx
    xor edi, edi
.Lpk_bits_next:
    test esi, esi
    jz .Lpk_bits_done
    call pk_bit
    add edi, edi
    or edi, eax
    dec esi
    jmp .Lpk_bits_next
.Lpk_bits_done:
    mov eax, edi
    add rsp, 40
    pop rdi
    pop rsi
    ret
ENDFN pk_bits
