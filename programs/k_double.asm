; Kernel 1 (address 8): C[i] = 2 * C[i], in place.
; Works on whatever an earlier kernel left in C, so the ORDER of commands matters.
LID  R0
LD   R1, [R0+8]     ; C[i]
ADD  R1, R1, R1
ST   R1, [R0+8]
HALT