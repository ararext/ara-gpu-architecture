; Segment 4 demo: C[i] = A[i] + B[i], but ONLY in lanes where A[i] > 0.
; The other lanes must leave C[i] alone. C starts as 0xEE so that is visible.
; Memory layout (programs/masked_data.hex):  A at 0..3,  B at 4..7,  C at 8..11
LID  R0             ; R0 = i
LD   R1, [R0+0]     ; R1 = A[i]
LD   R2, [R0+4]     ; R2 = B[i]
MOVI R3, 0
MLT  R3, R1         ; lane active where 0 < A[i]
ADD  R3, R1, R2     ; runs in every lane, but only active lanes write R3
ST   R3, [R0+8]     ; only active lanes store
MALL                ; every lane active again
HALT