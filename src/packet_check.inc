# What hevc.s, vp9.s and av1.s share: these fields sit at the same place in each
# checker's 1,024-byte context, so one player path reads any of them.
.equ PK_BYTES, 1024
.equ PK_ERROR, 0        # 1 malformed, 2 unsupported, 3 limit; sticky.
.equ PK_READY, 4
.equ PK_WIDTH, 16       # coded size; VP9, and AV1 without configuration OBUs,
.equ PK_HEIGHT, 20      # know it after the first packet.
.equ PK_VISIBLE_W, 24
.equ PK_VISIBLE_H, 28
.equ PK_LEFT, 32
.equ PK_TOP, 36
.equ PK_DEPTH, 40       # 8 or 10, always 4:2:0
.equ PK_TYPE, 48
.equ PK_FLAGS, 52       # of the last packet
.equ PK_PICTURES, 56
.equ PK_BR_PTR, 64
.equ PK_BR_END, 72
.equ PK_BR_BYTE, 80
.equ PK_BR_BITS, 84
# PK_FLAGS
.equ PK_IRAP, 1         # decoding can start here
.equ PK_IDR, 2
.equ PK_BLA, 4          # HEVC only, as PK_RASL
.equ PK_RASL, 8         # undecodable after starting at the preceding CRA or BLA
.equ PK_DISPOSABLE, 16  # no other picture refers to it
