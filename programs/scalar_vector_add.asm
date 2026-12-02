; Baseline for the speedup number: the SAME vector add on ONE lane
; (pe_array with N_LANES=1). There are no branches yet, so the loop is
; written out four times. R0 is 0 after reset and is used as the base.
; 17 instructions, so this needs PC_WIDTH=5.
LD   R1, [R0+0]     ; element 0
LD   R2, [R0+4]
ADD  R3, R1, R2
ST   R3, [R0+8]
LD   R1, [R0+1]     ; element 1
LD   R2, [R0+5]
ADD  R3, R1, R2
ST   R3, [R0+9]
LD   R1, [R0+2]     ; element 2
LD   R2, [R0+6]
ADD  R3, R1, R2
ST   R3, [R0+10]
LD   R1, [R0+3]     ; element 3
LD   R2, [R0+7]
ADD  R3, R1, R2
ST   R3, [R0+11]
HALT