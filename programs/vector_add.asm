; Segment 3 demo: C[i] = A[i] + B[i] for 4 elements, ONE element per lane.
; The same six instructions run on every lane. Only the lane ID differs.
; Memory layout (programs/vec_data.hex):  A at 0..3,  B at 4..7,  C at 8..11
LID  R0             ; R0 = i            (0, 1, 2, 3 in lanes 0..3)
LD   R1, [R0+0]     ; R1 = A[i]         addresses 0..3  -> banks 0,1,2,3
LD   R2, [R0+4]     ; R2 = B[i]         addresses 4..7  -> banks 0,1,2,3
ADD  R3, R1, R2     ; four additions in the SAME clock cycle
ST   R3, [R0+8]     ; C[i] = R3         addresses 8..11 -> banks 0,1,2,3
HALT