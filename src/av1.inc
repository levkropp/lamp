# Original AV1 packet checker context, after the shared fields of packet_check.inc.
.equ AV_SEQUENCE, 96    # borrowed payload of the current sequence header
.equ AV_SEQUENCE_BYTES, 104
.equ AV_REDUCED, 108    # reduced_still_picture_header
.equ AV_MODEL, 112      # decoder_model_info_present_flag
.equ AV_EQUAL, 116      # equal_picture_interval
.equ AV_REMOVAL_BITS, 120
.equ AV_PRESENT_BITS, 124
.equ AV_POINTS, 128     # operating points
.equ AV_WIDTH_BITS, 132
.equ AV_HEIGHT_BITS, 136
.equ AV_ID_BITS, 140    # frame identifier length, 0 when absent
.equ AV_DELTA_BITS, 144
.equ AV_SCREEN, 148     # seq_force_screen_content_tools, 2 = per frame
.equ AV_INTEGER, 152    # seq_force_integer_mv, 2 = per frame
.equ AV_ORDER_BITS, 156 # 0 without order hints
.equ AV_FULL_RANGE, 160
.equ AV_PRIMARIES, 164  # CICP code points, 2 = unspecified
.equ AV_TRANSFER, 168
.equ AV_MATRIX, 172
.equ AV_SLOTS, 176      # bit per reference slot that holds a frame
.equ AV_KEY_SLOTS, 180  # and per slot that holds a key frame
.equ AV_REFRESH, 184    # reference slots the last frame replaced
.equ AV_TEMPORAL, 188   # temporal layer of the unit being read
.equ AV_POINT, 192      # 32 u32: operating_point_idc, bit 31 = has a decoder model
.equ AV_REPLACED, 320   # a packet's header has replaced the configuration's
.equ AV_SUPERRES, 324   # enable_superres
# PK_TYPE: the shown frame's frame_type, or AV_REPEAT
.equ AV_KEY, 0
.equ AV_INTER, 1
.equ AV_INTRA, 2
.equ AV_SWITCH, 3
.equ AV_REPEAT, 4
