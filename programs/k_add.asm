; Kernel 0 (address 0): C[i] = A[i] + B[i]
; Layout (programs/kernel_data.hex): A 0..3, B 4..7, C 8..11, D 12..15, E 16..19
; Every kernel starts with LID because lane registers are NOT cleared
; between kernels: never assume what the previous kernel left behind.
LID  R0
LD   R1, [R0+0]     ; A[i]
LD   R2, [R0+4]     ; B[i]
ADD  R3, R1, R2
ST   R3, [R0+8]     ; C[i]
HALT                ; end of kernel: control returns to the controller