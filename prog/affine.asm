;=============================================================================
; prog/affine.asm -- picoMIPS affine-transform demo program (16 instructions)
;
;   x2 =  0.75*x1 + 0.5*y1 + 20
;   y2 = -0.5*x1  + 0.75*y1 - 20
;
; Source of truth for rtl/prog1.sv and prog/affine.hex. Edit this file, then
; regenerate both artifacts with:
;
;     python tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex
;
; The regression runs `python tools/asm.py ... --check` and fails if the
; generated files are stale.
;
; Syntax
;   label:            define a symbol for the current address (may precede an
;                     instruction on the same line)
;   .word <value>     emit a raw 15-bit instruction word (hex/decimal/binary)
;   INPUT %d
;   ADD   %d, %s      %d <- %d + %s
;   ADDI  %d, %s, imm %d <- %s + imm8 (signed integer)
;   MULI  %d, %s, imm %d <- %s * coeff ; imm is Q0.7: 0.75 / 0.5 / -0.5 (or raw
;                     0xNN); rounded to nearest and saturated by the core
;   HOLD  a, target   while SW8 == a: PC <- target; when SW8 != a: PC <- PC+1
;   ; or #            line comment
;
; PC is 4 bits (16 ROM entries). The program fills all 16 addresses. On the
; final SHOW_Y HOLD, releasing SW8 lets PC increment and wrap 15 -> 0 back to
; WAIT_X, so no separate restart instruction is needed.
;
; Convention: ADDI doubles as the output instruction. The core updates LED
; only when an ADDI commits, so each output below ends with ADDI (see README,
; "Output convention: ADDI is the output instruction"). If an ADDI is inserted
; mid-computation it will refresh LED with that intermediate value.
;=============================================================================

; ---- wait for SW8=1, capture x1 from SW[7:0] -------------------------------
WAIT_X:         HOLD 0, WAIT_X      ; PC 0  hold while SW8=0; SW8=1 -> LOAD_X
LOAD_X:         INPUT %0            ; PC 1  %0 <- signed SW[7:0] (x1, Q9.2)
RELEASE_X:      HOLD 1, RELEASE_X   ; PC 2  hold while SW8=1; SW8=0 -> WAIT_Y

; ---- wait for SW8=1 again, capture y1 ---------------------------------------
WAIT_Y:         HOLD 0, WAIT_Y      ; PC 3  hold while SW8=0; SW8=1 -> LOAD_Y
LOAD_Y:         INPUT %1            ; PC 4  %1 <- signed SW[7:0] (y1, Q9.2)
RELEASE_Y:      HOLD 1, RELEASE_Y   ; PC 5  hold while SW8=1; SW8=0 -> COMPUTE_X

; ---- x2 = 0.75*x1 + 0.5*y1 + 20 -------------------------------------------
COMPUTE_X:      MULI %2, %0, 0.75   ; PC 6  %2 <- 0.75*x1
X_TERM:         MULI %3, %1, 0.5    ; PC 7  %3 <- 0.5*y1
ADD_X:          ADD  %2, %3         ; PC 8  %2 <- %2 + %3
OUTPUT_X:       ADDI %2, %2, 20     ; PC 9  %2 <- %2 + 20; ADDI -> LED <- x2
SHOW_X:         HOLD 0, SHOW_X      ; PC 10 hold x2 on LED; SW8=1 -> COMPUTE_Y

; ---- y2 = -0.5*x1 + 0.75*y1 - 20 ------------------------------------------
COMPUTE_Y:      MULI %2, %0, -0.5   ; PC 11 %2 <- -0.5*x1
Y_TERM:         MULI %3, %1, 0.75   ; PC 12 %3 <- 0.75*y1
ADD_Y:          ADD  %2, %3         ; PC 13 %2 <- %2 + %3
OUTPUT_Y:       ADDI %2, %2, -20    ; PC 14 %2 <- %2 - 20; ADDI -> LED <- y2
SHOW_Y:         HOLD 1, SHOW_Y      ; PC 15 hold y2 on LED; SW8=0 -> PC+1 wraps to 0
