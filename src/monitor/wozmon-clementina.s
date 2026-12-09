; ============================================================================
; wozmon-clementina.s - WozMon ported to Clementina kernel console I/O
; ----------------------------------------------------------------------------
; The WOZ Monitor (Steve Wozniak, 1976), with Apple-1 PIA I/O replaced by the
; Clementina kernel console (CHRIN/CHROUT via the kernel jump table). No
; interrupt vector table and no .org: this is a relocatable segment intended to
; be linked into the combined kernel image and entered with `JMP WOZMON`.
;
; Internally WozMon keeps the Apple-1 convention of bit7-set characters; the I/O
; primitives translate to/from the kernel's plain-ASCII console.
;
; Linked into the combined image and reached through the kernel jump table at
; KERN_WOZMON ($0424); enter with `JMP WOZMON` (or BASIC `MON`/`USR`). Quit back
; to BASIC by typing `Q` (or run the warm-start vector manually with `403R`).
; The jump table is bottom-anchored at KERN_BASE=$0400 - see docs/memory-map.md.
; ============================================================================

.setcpu "65C02"

; Kernel jump table: it starts the KERNEL region (clementina.cfg), so the
; base comes from the linker; the offsets are the ABI in ../kernel/kernel.inc.
.import __KERNEL_START__
KERN_WARMSTART  = __KERNEL_START__ + $03
KERN_CHROUT     = __KERNEL_START__ + $06
KERN_CHRIN      = __KERNEL_START__ + $09

; Page 0 variables, in the system's block ($E8-$EF, docs/memory-map.md §2)
; instead of the Apple-1's $24-$2B, so a trip through WozMon leaves BASIC's
; zero page and the programs' block ($98-$DF) untouched. SETADR indexes
; L-1/STL-1/XAML-1, so keep the eight bytes in this order.
XAML            = $E8           ; Last "opened" location Low
XAMH            = $E9           ; Last "opened" location High
STL             = $EA           ; Store address Low
STH             = $EB           ; Store address High
L               = $EC           ; Hex value parsing Low
H               = $ED           ; Hex value parsing High
YSAV            = $EE           ; Used to see if hex value is given
MODE            = $EF           ; $00=XAM, $7F=STOR, $AE=BLOCK XAM

; Line buffer (shared $0200 page).
IN              = $0200         ; Input buffer to $027F

; Own segment name ("WOZCODE"), not the shared "CODE" basic.s uses - keeps
; WozMon grouped with kernel.s's own "KERNCODE" in the permanently-resident
; KERNEL memory region (clementina.cfg), strictly below BASIC's reclaimable
; territory. See kernel.s's segment comment and docs/memory-map.md.
.segment "WOZCODE"
                .export WOZMON

WOZMON:
RESET:          CLD             ; Clear decimal arithmetic mode.
                CLI
                LDY #$7F        ; Set up for a clean prompt line.
                LDA #$00
NOTCR:          CMP #'_'+$80    ; "_"?
                BEQ BACKSPACE   ; Yes.
                CMP #$9B        ; ESC?
                BEQ ESCAPE      ; Yes.
                INY             ; Advance text index.
                BPL NEXTCHAR    ; Auto ESC if > 127.
ESCAPE:         LDA #'\'+$80    ; "\".
                JSR ECHO        ; Output it.
GETLINE:        LDA #$8D        ; CR.
                JSR ECHO        ; Output it.
                LDY #$01        ; Initialize text index.
BACKSPACE:      DEY             ; Back up text index.
                BMI GETLINE     ; Beyond start of line, reinitialize.
NEXTCHAR:       JSR KERN_CHRIN  ; Read a character (blocking).
                ORA #$80        ; WozMon convention: high bit set.
                CMP #$E0        ; Lowercase (and {|}~ DEL)?
                BCC UPPER       ; No.
                AND #$DF        ; Fold to uppercase: a-f are hex, q quits.
UPPER:          STA IN,Y        ; Add to text buffer.
                JSR ECHO        ; Display character.
                CMP #$8D        ; CR?
                BNE NOTCR       ; No.
                LDY #$FF        ; Reset text index.
                LDA #$00        ; For XAM mode.
                TAX             ; 0->X.
SETSTOR:        ASL             ; Leaves $7B if setting STOR mode.
SETMODE:        STA MODE        ; $00=XAM, $7B=STOR, $AE=BLOCK XAM.
BLSKIP:         INY             ; Advance text index.
NEXTITEM:       LDA IN,Y        ; Get character.
                CMP #$8D        ; CR?
                BEQ GETLINE     ; Yes, done this line.
                CMP #'.'+$80    ; "."?
                BCC BLSKIP      ; Skip delimiter.
                BEQ SETMODE     ; Set BLOCK XAM mode.
                CMP #':'+$80    ; ":"?
                BEQ SETSTOR     ; Yes. Set STOR mode.
                CMP #'R'+$80    ; "R"?
                BEQ RUN         ; Yes. Run user program.
                CMP #'Q'+$80    ; "Q"?
                BEQ QUIT        ; Yes. Return to BASIC.
                STX L           ; $00->L.
                STX H           ;  and H.
                STY YSAV        ; Save Y for comparison.
NEXTHEX:        LDA IN,Y        ; Get character for hex test.
                EOR #$B0        ; Map digits to $0-9.
                CMP #$0A        ; Digit?
                BCC DIG         ; Yes.
                ADC #$88        ; Map letter "A"-"F" to $FA-FF.
                CMP #$FA        ; Hex letter?
                BCC NOTHEX      ; No, character not hex.
DIG:            ASL
                ASL             ; Hex digit to MSD of A.
                ASL
                ASL
                LDX #$04        ; Shift count.
HEXSHIFT:       ASL             ; Hex digit left, MSB to carry.
                ROL L           ; Rotate into LSD.
                ROL H           ; Rotate into MSD's.
                DEX             ; Done 4 shifts?
                BNE HEXSHIFT    ; No, loop.
                INY             ; Advance text index.
                BNE NEXTHEX     ; Always taken. Check next character for hex.
NOTHEX:         CPY YSAV        ; Check if L, H empty (no hex digits).
                BEQ ESCAPE      ; Yes, generate ESC sequence.
                BIT MODE        ; Test MODE byte.
                BVC NOTSTOR     ; B6=0 STOR, 1 for XAM and BLOCK XAM
                LDA L           ; LSD's of hex data.
                STA (STL,X)     ; Store at current 'store index'.
                INC STL         ; Increment store index.
                BNE NEXTITEM    ; Get next item. (no carry).
                INC STH         ; Add carry to 'store index' high order.
TONEXTITEM:     JMP NEXTITEM    ; Get next command item.
RUN:            JMP (XAML)      ; Run at current XAM index.
QUIT:           JMP KERN_WARMSTART
NOTSTOR:        BMI XAMNEXT     ; B7=0 for XAM, 1 for BLOCK XAM.
                LDX #$02        ; Byte count.
SETADR:         LDA L-1,X       ; Copy hex data to
                STA STL-1,X     ;  'store index'.
                STA XAML-1,X    ; And to 'XAM index'.
                DEX             ; Next of 2 bytes.
                BNE SETADR      ; Loop unless X=0.
NXTPRNT:        BNE PRDATA      ; NE means no address to print.
                LDA #$8D        ; CR.
                JSR ECHO        ; Output it.
                LDA XAMH        ; 'Examine index' high-order byte.
                JSR PRBYTE      ; Output it in hex format.
                LDA XAML        ; Low-order 'examine index' byte.
                JSR PRBYTE      ; Output it in hex format.
                LDA #':'+$80    ; ":".
                JSR ECHO        ; Output it.
PRDATA:         LDA #$A0        ; Blank.
                JSR ECHO        ; Output it.
                LDA (XAML,X)    ; Get data byte at 'examine index'.
                JSR PRBYTE      ; Output it in hex format.
XAMNEXT:        STX MODE        ; 0->MODE (XAM mode).
                LDA XAML
                CMP L           ; Compare 'examine index' to hex data.
                LDA XAMH
                SBC H
                BCS TONEXTITEM  ; Not less, so no more data to output.
                INC XAML
                BNE MOD8CHK     ; Increment 'examine index'.
                INC XAMH
MOD8CHK:        LDA XAML        ; Check low-order 'examine index' byte
                AND #$07        ;  For MOD 8=0
                BPL NXTPRNT     ; Always taken.
PRBYTE:         PHA             ; Save A for LSD.
                LSR
                LSR
                LSR             ; MSD to LSD position.
                LSR
                JSR PRHEX       ; Output hex digit.
                PLA             ; Restore A.
PRHEX:          AND #$0F        ; Mask LSD for hex print.
                ORA #'0'+$80    ; Add "0".
                CMP #$BA        ; Digit?
                BCC ECHO        ; Yes, output it.
                ADC #$06        ; Add offset for letter.
; ----------------------------------------------------------------------------
; ECHO - output A (bit7-set ASCII) to the kernel console as plain ASCII.
; Preserves A/X/Y.
; ----------------------------------------------------------------------------
ECHO:           PHA
                AND #$7F        ; Drop WozMon's high bit for the kernel.
                JSR KERN_CHROUT
                PLA
                RTS
