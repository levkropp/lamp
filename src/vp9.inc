# Original VP9 packet checker context, after the shared fields of packet_check.inc.
.equ VP_PROFILE, 96     # 0 or 2
.equ VP_MATRIX, 100     # color_space of the first key frame
.equ VP_FULL_RANGE, 104
.equ VP_SLOTS, 108      # bit per reference slot that holds a frame
# PK_TYPE: the shown frame
.equ VP_KEY, 0
.equ VP_INTER, 1
.equ VP_INTRA, 2
.equ VP_REPEAT, 3
