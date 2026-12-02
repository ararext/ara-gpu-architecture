; Built to collide. Lane i reads mem[4*i], so all four lanes want bank 0
; in the same instruction and the arbiter has to serve them one at a time.
; Memory layout (programs/gather_data.hex): sources at 0, 4, 8, 12.
LID  R0             ; R0 = i
MOVI R1, 2
SHL  R0, R0, R1     ; R0 = 4*i          (0, 4, 8, 12)
LD   R2, [R0+0]     ; 4-way conflict on bank 0: 4 request cycles + 1 return
LID  R1             ; R1 = i
ST   R2, [R1+15]    ; addresses 15..18 -> banks 3,0,1,2: no conflict, 1 cycle
ST   R2, [R0+1]     ; addresses 1,5,9,13 -> all bank 1: 4 cycles
HALT