; Kernel 4 (address 32): E[i] = C[i]   (a snapshot of C into 16..19)
; The offset field only reaches +15, so the base register is 8 + i.
LID  R0
MOVI R2, 8
ADD  R2, R2, R0     ; R2 = 8 + i
LD   R1, [R2+0]     ; C[i]
ST   R1, [R2+8]     ; E[i] at 16 + i
HALT