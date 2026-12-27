# Original HEVC configuration and access-unit checker; Microsoft x64 ABI.
.equ HV_BYTES, 1024
.equ HV_ERROR, 0        # 1 malformed, 2 unsupported, 3 limit; sticky.
.equ HV_READY, 4
.equ HV_LENGTH, 8       # bytes of each NAL unit length: 1, 2 or 4.
.equ HV_SET_COUNT, 12
.equ HV_WIDTH, 16
.equ HV_HEIGHT, 20
.equ HV_VISIBLE_W, 24
.equ HV_VISIBLE_H, 28
.equ HV_LEFT, 32
.equ HV_TOP, 36
.equ HV_DEPTH, 40       # 8 or 10, luma and chroma alike.
.equ HV_LAYERS, 44      # temporal sub-layers in the SPS.
.equ HV_TYPE, 48        # last picture's NAL unit type
.equ HV_FLAGS, 52
.equ HV_PICTURES, 56
.equ HV_BR_PTR, 64
.equ HV_BR_END, 72
.equ HV_BR_BYTE, 80
.equ HV_BR_BITS, 84
.equ HV_BR_ZEROS, 88
.equ HV_FOUND, 92       # VPS/SPS/PPS presence bits while opening
.equ HV_SETS, 128       # 32 borrowed {pointer:u64,bytes:u64}, configuration order,
                        # other layers included: a system decoder wants them all.
.equ HV_MAX_SETS, 32
# HV_FLAGS
.equ HV_IRAP, 1         # decoding can start here
.equ HV_IDR, 2
.equ HV_BLA, 4
.equ HV_RASL, 8         # undecodable after starting at the preceding CRA or BLA
.equ HV_DISPOSABLE, 16  # no other picture refers to it
