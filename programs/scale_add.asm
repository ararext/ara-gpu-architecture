; C[i] = 3*A[i] + B[i]. Same layout as vector_add. Shows that the Segment 1
; ALU instructions (MOVI, MUL, ADD) run unchanged inside every lane.
LID  R0             ; R0 = i
LD   R1, [R0+0]     ; R1 = A[i]
MOVI R2, 3          ; the same constant in every lane
MUL  R1, R1, R2     ; R1 = 3*A[i]
LD   R2, [R0+4]     ; R2 = B[i]
ADD  R3, R1, R2
ST   R3, [R0+8]     ; C[i]
HALT