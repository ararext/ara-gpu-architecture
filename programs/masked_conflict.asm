; Masked lanes make no memory requests, so they cannot cause bank conflicts.
; Only the odd lanes (1 and 3) are active for the gather. In bank_conflict.asm
; all four lanes collided on bank 0; here only two do.
; Memory layout (programs/gather_data.hex): sources at 0, 4, 8, 12.
LID  R0             ; R0 = i
MOVI R1, 1
AND  R2, R0, R1     ; R2 = i & 1
MEQ  R2, R1         ; active where i is odd: lanes 1 and 3
MOVI R1, 2
SHL  R3, R0, R1     ; R3 = 4*i          (4 and 12 in the active lanes)
LD   R2, [R3+0]     ; two lanes on bank 0: 2 request cycles + 1 return
ST   R2, [R0+12]    ; addresses 13 and 15 only
MALL
HALT