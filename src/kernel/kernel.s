; ============================================================================
; kernel.s - Clementina kernel
; ----------------------------------------------------------------------------
; Loaded by MIA into base RAM, placed by clementina.cfg so the image starts
; at a fixed low address (kernel, then WozMon, then BASIC growing upward -
; the top of that block up through $BFFF is reclaimable by a loaded program
; that no longer needs BASIC), entered via the MIA-backed RESET vector, which
; points at the jump table's fixed bottom-anchored address (KERN_BASE=$0400,
; kernel.inc). Provides the console (overlay text + input FIFO), a stable
; jump-table ABI, and storage load/execute (KERN_LOAD).
;
; Cold start enables the overlay text layer, clears the screen, prints the
; banner, then enters BASIC through the fixed kernel jump table.
;
; Console addressing: the overlay nametable is a fixed 40x25 grid in MIA RAM at
; $10080, reached through the preconfigured video index $B8. Because CFG now
; configures whichever index the window has selected, the console binds $B8 to
; window A and sets its current address (via CFG) to the cursor cell before each
; write. scroll_up uses kernel-reserved indexes $F0-$F3 for DMA copies.
; ============================================================================

.setcpu "65C02"

.include "kernel.inc"

.import BASIC_COLD_START
.import BASIC_WARM_START
.import WOZMON
; BASIC routines behind the BAS_* entries (exported by clementina_extra.s)
.import CHKCOM, FRMNUM, FRMEVL, GETADR, GETBYT, PTRGET, ERROR, LINPRT

; ----------------------------------------------------------------------------
; Kernel zero page ($00F0-, see clementina.cfg)
; ----------------------------------------------------------------------------
.segment "KZEROPAGE": zeropage
KPTR:   .res 2          ; general 16-bit pointer (PRSTR source, etc.)
KTMP:   .res 2          ; scratch: computed overlay offset / address bytes
KCNT:   .res 2          ; 16-bit loop counter (fills / copies)
KCHR:   .res 1          ; character being printed by CHROUT
_KJIFFY_STORAGE: .res 2 ; free-running 16-bit tick counter; +1 per VIA Timer-1
                        ; IRQ. Addressed as KJIFFY (fixed $00F7, kernel.inc) so
                        ; BASIC PLAY can reach it; this just reserves the space.
.assert _KJIFFY_STORAGE = KJIFFY, error, "KZEROPAGE grew into KJIFFY ($00F7)"

; ============================================================================
; Jump table - must land exactly on the KERN_* addresses from kernel.inc.
; The purpose of the jump table is to keep kernel addresses fixed even if the
; code changes in size. Placed FIRST in clementina.cfg's SEGMENTS list, so it
; always starts exactly at KERN_BASE (KERNEL's fixed low anchor), regardless
; of how much kernel/WozMon code follows it. The asserts below check the
; table's size and, at link time, that it really landed on KERN_BASE.
; ============================================================================
.segment "JUMPTAB"
jumptab_start:
        jmp coldstart           ; KERN_COLDSTART
        jmp warmstart           ; KERN_WARMSTART
        jmp chrout              ; KERN_CHROUT
        jmp chrin               ; KERN_CHRIN
        jmp getkey_nb           ; KERN_GETKEY_NB
        jmp clrscr              ; KERN_CLRSCR
        jmp prhex               ; KERN_PRHEX
        jmp prbyte              ; KERN_PRBYTE
        jmp prstr               ; KERN_PRSTR
        jmp load                ; KERN_LOAD
        jmp editkey             ; KERN_EDITKEY
        jmp chrout_glyph        ; KERN_CHROUT_GLYPH
        jmp WOZMON              ; KERN_WOZMON
        jmp set_backdrop        ; KERN_SET_BACKDROP
        jmp irq_handler         ; KERN_IRQ
        jmp plot                ; KERN_PLOT
        jmp timing_read         ; KERN_RDTIM
        jmp settim              ; KERN_SETTIM
        ; BASIC entry points: valid only while BASIC is in memory (kernel.inc)
        jmp CHKCOM              ; BAS_CHKCOM
        jmp FRMNUM              ; BAS_FRMNUM
        jmp FRMEVL              ; BAS_FRMEVL
        jmp GETADR              ; BAS_GETADR
        jmp GETBYT              ; BAS_GETBYT
        jmp PTRGET              ; BAS_PTRGET
        jmp ERROR               ; BAS_ERROR
        jmp LINPRT              ; BAS_LINPRT
        ; KERN_VERSION: three bytes of data, not a call (kernel.inc)
        .byte KERN_VERSION_MAJOR, KERN_VERSION_MINOR, KERN_VERSION_PATCH

; Compile-time guard: confirm the table is exactly KERN_JUMPTAB_SIZE bytes
; (kernel.inc) - a relative check, independent of where the linker ends up
; placing this segment (see header comment above).
.assert (* - jumptab_start = KERN_JUMPTAB_SIZE), error, "kernel jump table size/layout mismatch"
.assert jumptab_start = KERN_BASE, lderror, "jump table is not at KERN_BASE: check KERNEL's start in clementina.cfg"

; ============================================================================
; Code - own segment name ("KERNCODE", not the shared "CODE" basic.s and
; every other platform's msbasic source also use), so ld65 can place all of
; kernel+WozMon's code as one contiguous block strictly below all of BASIC's
; segments (clementina.cfg's KERNEL memory region) instead of merging with
; BASIC's own "CODE" contribution in link-file order. This is what makes
; "everything from BASIC's start through $BFFF is safely reclaimable, nothing
; kernel-resident is interleaved into it" a real, linker-checked property
; instead of an accident of file order. See clementina.cfg and
; docs/memory-map.md.
; ============================================================================
.segment "KERNCODE"

; ----------------------------------------------------------------------------
; coldstart - reset entry point
; ----------------------------------------------------------------------------
coldstart:
        sei             ; disables interrupts
        cld             ; clears decimal mode
        
        ; Sets the stack pointer to $01FF (stack is empty)
        ldx #$FF        
        txs

        ; Install our real interrupt handlers into the MIA-backed vectors.
        ; MIA defaulted NMI/IRQ/BRK to the load base; replace them now.
        lda #<nmi_handler
        sta NMI_VEC
        lda #>nmi_handler
        sta NMI_VEC+1
        lda #<irq_handler
        sta IRQ_VEC
        lda #>irq_handler
        sta IRQ_VEC+1

        ; Clear kernel variable page state we rely on.
        stz CURSOR_X            ; cursor position on the screen
        stz CURSOR_Y
        lda #ATTR_WHITE         ; sets color white for the text
        sta TEXT_ATTR
        sta BASIC_DEFAULT_ATTR
        sta EDITOR_PEN          ; editor pen starts white too
        stz BASIC_STYLE_MASK
        stz LAST_KEY            ;
        stz CURSOR_VISIBLE
        stz CURSOR_SAVE_CHR
        stz CURSOR_SAVE_ATTR
        stz EDIT_STATE          ; screen editor starts idle
        stz EDIT_MODE           ; glyph mode 0 (identity) at cold start
        stz EDIT_PAINT          ; not painting
        stz EDIT_CMD_PENDING    ; no ESC command pending
        stz CURSOR_BLINK_ACTIVE
        stz CURSOR_BLINK_COUNT

        jsr via_init

        ; Initializes video and clear screen
        jsr video_init
        jsr clrscr
        jsr print_banner

        cli             ; enable interrupts
        jmp BASIC_COLD_START

; ----------------------------------------------------------------------------
; warmstart - re-enter BASIC preserving the current program (READY prompt).
; Reachable from the jump table and used as WozMon's "quit" target: the user may
; arrive here mid-statement (e.g. after `403R` from the monitor), so reset the
; stack, reinstall the kernel's IRQ handler, set the VIA up as reset does
; (BASIC's Extended RAM bank, only Timer 1's interrupt, Timer 1 at its default
; rate), and re-enable interrupts before handing control back to BASIC.
; ----------------------------------------------------------------------------
warmstart:
        sei
        ldx #$FF
        txs
        ; A program may have pointed IRQ_VEC at its own handler, which BASIC
        ; can overwrite from here on; put the kernel's handler back.
        lda #<irq_handler
        sta IRQ_VEC
        lda #>irq_handler
        sta IRQ_VEC+1
        ; The kernel's handler clears only Timer 1, so a VIA source the program
        ; left on would hold IRQB low; a stopped Timer 1 would stop KJIFFY and
        ; the cursor blink.
        jsr via_init
        cli
        jmp BASIC_WARM_START

; ============================================================================
; Subsystem sources
; ----------------------------------------------------------------------------
; Each file is textually included into this one translation unit, so labels and
; kernel.inc constants resolve directly (no .import/.export between them). The
; include order sets CODE/RODATA emission order - keep it stable to preserve
; the image layout.
; ============================================================================
.include "video.s"
.include "console.s"
.include "input.s"
.include "timing.s"
.include "memory.s"
.include "editor.s"
.include "print.s"
.include "interrupts.s"
.include "load.s"
