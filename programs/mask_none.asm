; Edge case: the condition is false in EVERY lane, so no lane is active.
; The load and the store must do nothing, memory must stay untouched, and
; the array must not hang waiting for lanes that never ask for memory.
; Then MALL must bring every lane back, even though none was active.
; Uses programs/masked_data.hex.
MOVI R1, 1
MOVI R2, 2
MEQ  R1, R2         ; 1 == 2 is false everywhere: mask = 0000
MOVI R3, 9          ; no lane writes
LD   R3, [R0+0]     ; no lane requests
ST   R3, [R0+8]     ; no lane stores: C stays 0xEE
MALL                ; mask = 1111 again
LID  R0
MOVI R3, 7
ST   R3, [R0+12]    ; proof that every lane is back: mem[12..15] = 7
HALT