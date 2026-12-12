; Kernel 2 (address 16): if (C[i] > 15) C[i] = 15
; Deliberately ends WITHOUT a MALL, leaving some lanes switched off.
; The controller must switch every lane back on when the next kernel starts.
LID  R0
LD   R1, [R0+8]     ; C[i]
MOVI R2, 15
MLT  R2, R1         ; lane active where 15 < C[i]
ST   R2, [R0+8]     ; only those lanes overwrite C[i] with 15
HALT