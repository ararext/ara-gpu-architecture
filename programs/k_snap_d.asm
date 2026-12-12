; Kernel 3 (address 24): D[i] = C[i]   (a snapshot of C into 12..15)
LID  R0
LD   R1, [R0+8]     ; C[i]
ST   R1, [R0+12]    ; D[i]
HALT