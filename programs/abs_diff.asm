; if / else with a mask: C[i] = |A[i] - B[i]|
;     if (A[i] < B[i])  C[i] = B[i] - A[i];
;     else              C[i] = A[i] - B[i];
; Both branches are executed by the hardware. The mask decides which lanes
; keep which result. Memory layout (programs/absdiff_data.hex) as above.
LID  R0             ; R0 = i
LD   R1, [R0+0]     ; R1 = A[i]
LD   R2, [R0+4]     ; R2 = B[i]
MLT  R1, R2         ; "then" lanes: A[i] < B[i]
SUB  R3, R2, R1     ;   R3 = B - A
MINV                ; "else" lanes: every lane that was NOT active
SUB  R3, R1, R2     ;   R3 = A - B
MALL                ; end of the if/else
ST   R3, [R0+8]     ; C[i], all lanes
HALT