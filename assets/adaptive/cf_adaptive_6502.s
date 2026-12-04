; cf_adaptive_6502.s: adaptive states for Chiptune Forge's 6502 players
; (ca65 syntax). The same logic as cf_adaptive.c: see that file for what
; the calls do, and scripts/targets/console_adaptive.gd for the table.
;
; Include it after defining cf_zp as two bytes of zero page it may use
; while cf_init and cf_frame run. Its variables go in the current segment,
; or in segment "BSS" when CF_BSS is defined. Then:
;
;     lda #<states        ; the song's state table
;     ldx #>states
;     jsr cf_init         ; when the song starts
;     jsr cf_frame        ; once per music frame, before the chip writes
;
; The game's calls only leave a request, which the next cf_frame carries
; out, so they are safe to make while the music plays from an interrupt
; (the last call before a frame wins):
;
;     lda #n              ; a state number (see the README)
;     jsr cf_set_state
;     lda #v              ; or an intensity, 0 to 255
;     jsr cf_set_intensity
;     jsr cf_clear_state  ; back to the song as arranged
;
; cf_att holds each channel's attenuation (4 channels at most): 0 for
; full, 255 for silent, else chip volume steps to take off.

.ifdef CF_BSS
.pushseg
.segment "BSS"
.endif
cf_table:	.res 2
cf_fno:		.res 2
cf_bar:		.res 2
cf_seg:		.res 2
cf_tmp:		.res 2
cf_t2:		.res 2
cf_n:		.res 2
cf_state:	.res 1
cf_pend:	.res 1
cf_req_kind:	.res 1
cf_req_val:	.res 1
cf_chg:		.res 1
cf_ch:		.res 1
cf_ns:		.res 1
cf_size:	.res 1
cf_rs:		.res 1
cf_rs2:		.res 1
cf_v:		.res 1
cf_best:	.res 1
cf_bmin:	.res 1
cf_att:		.res 4
.ifdef CF_BSS
.popseg
.endif

; The game's calls: leave a request for the next frame.
cf_set_state:
	sta cf_req_val
	lda #1
	sta cf_req_kind
	rts

cf_set_intensity:
	sta cf_req_val
	lda #2
	sta cf_req_kind
	rts

cf_clear_state:
	lda #3
	sta cf_req_kind
	rts

; cf_init: use the state table at A (low) / X (high), with no state chosen.
cf_init:
	sta cf_table
	stx cf_table + 1
	sta cf_zp
	stx cf_zp + 1
	ldy #4
	lda (cf_zp),y
	sta cf_ch
	iny
	lda (cf_zp),y
	sta cf_ns
	lda #2
	ldx cf_ch
	beq @sized
@add:
	clc
	adc cf_ns
	dex
	bne @add
@sized:
	sta cf_size
	; fall through

; cf_start: back to the start of the song, with no state chosen.
cf_start:
	lda #0
	sta cf_fno
	sta cf_fno + 1
	sta cf_bar
	sta cf_bar + 1
	sta cf_seg
	sta cf_seg + 1
	sta cf_req_kind
	lda #$ff
	sta cf_state
	sta cf_pend
	jmp cf_recompute

; cf_point: cf_zp = the table + cf_tmp.
cf_point:
	clc
	lda cf_table
	adc cf_tmp
	sta cf_zp
	lda cf_table + 1
	adc cf_tmp + 1
	sta cf_zp + 1
	rts

; cf_word: cf_tmp = the 16-bit value at table offset cf_tmp.
cf_word:
	jsr cf_point
	ldy #0
	lda (cf_zp),y
	sta cf_tmp
	iny
	lda (cf_zp),y
	sta cf_tmp + 1
	rts

; cf_hdr: cf_tmp = the 16-bit header value at offset A.
cf_hdr:
	sta cf_tmp
	lda #0
	sta cf_tmp + 1
	jmp cf_word

; cf_muladd: cf_tmp += cf_t2 * A.
cf_muladd:
	tax
	beq @done
@loop:
	clc
	lda cf_tmp
	adc cf_t2
	sta cf_tmp
	lda cf_tmp + 1
	adc cf_t2 + 1
	sta cf_tmp + 1
	dex
	bne @loop
@done:
	rts

; cf_add2: cf_tmp += 2 * cf_n.
cf_add2:
	ldx #2
@loop:
	clc
	lda cf_tmp
	adc cf_n
	sta cf_tmp
	lda cf_tmp + 1
	adc cf_n + 1
	sta cf_tmp + 1
	dex
	bne @loop
	rts

; cf_recompute: every channel's attenuation for the state and segment.
cf_recompute:
	lda cf_state
	cmp cf_ns
	bcs @full
	lda #10
	jsr cf_hdr
	lda cf_tmp
	ora cf_tmp + 1
	beq @full
	lda #18
	jsr cf_hdr
	lda cf_seg
	sta cf_t2
	lda cf_seg + 1
	sta cf_t2 + 1
	lda cf_size
	jsr cf_muladd
	lda cf_state
	sta cf_t2
	lda #0
	sta cf_t2 + 1
	lda cf_ch
	jsr cf_muladd
	clc
	lda cf_tmp
	adc #2
	sta cf_tmp
	bcc @point
	inc cf_tmp + 1
@point:
	jsr cf_point
	ldy #0
@copy:
	lda (cf_zp),y
	sta cf_att,y
	iny
	cpy cf_ch
	bne @copy
	rts
@full:
	lda #0
	tay
@zero:
	sta cf_att,y
	iny
	cpy cf_ch
	bne @zero
	rts

; cf_route: A = how a change to state A lands (0 now, 1 bar, 2 phrase).
cf_route:
	sta cf_rs
	lda cf_state
	cmp cf_ns
	bcc @from
	lda cf_ns
@from:
	sta cf_t2
	lda #0
	sta cf_t2 + 1
	lda #22
	jsr cf_hdr
	lda cf_ns
	jsr cf_muladd
	clc
	lda cf_tmp
	adc cf_rs
	sta cf_tmp
	bcc @read
	inc cf_tmp + 1
@read:
	jsr cf_point
	ldy #0
	lda (cf_zp),y
	rts

; cf_do_state: move to state A (now, or when its rule says).
cf_do_state:
	cmp cf_ns
	bcs @done
	cmp cf_state
	bne @new
	lda #$ff
	sta cf_pend
@done:
	rts
@new:
	sta cf_rs2
	jsr cf_route
	bne @wait
	lda cf_rs2
	sta cf_state
	lda #$ff
	sta cf_pend
	jmp cf_recompute
@wait:
	lda cf_rs2
	sta cf_pend
	rts

; cf_state_for: A = the state whose intensity band holds A, or 255.
cf_state_for:
	sta cf_v
	lda #$ff
	sta cf_best
	lda #0
	sta cf_bmin
	lda cf_ns
	beq @done
	lda #20
	jsr cf_hdr
	jsr cf_point
	ldy #0
@loop:
	lda (cf_zp),y
	cmp cf_v
	beq @fits
	bcs @next
@fits:
	ldx cf_best
	cpx #$ff
	beq @take
	cmp cf_bmin
	beq @next
	bcc @next
@take:
	sta cf_bmin
	sty cf_best
@next:
	iny
	cpy cf_ns
	bne @loop
@done:
	lda cf_best
	rts

; cf_do_intensity: move to the state for intensity A.
cf_do_intensity:
	jsr cf_state_for
	cmp cf_state
	bne @new
	lda #$ff
	sta cf_pend
	rts
@new:
	cmp #$ff
	beq @done
	cmp cf_pend
	beq @done
	jmp cf_do_state
@done:
	rts

; cf_frame: carry out the game's request, then move on one frame.
cf_frame:
	lda cf_req_kind
	beq @counted
	ldx #0
	stx cf_req_kind
	cmp #1
	bne @not_state
	lda cf_req_val
	jsr cf_do_state
	jmp @counted
@not_state:
	cmp #2
	bne @clear
	lda cf_req_val
	jsr cf_do_intensity
	jmp @counted
@clear:
	lda #$ff
	sta cf_state
	sta cf_pend
	jsr cf_recompute
@counted:
	lda cf_ns
	bne @run
	rts
@run:
	lda #0
	sta cf_chg
	; Past the end: back to the loop frame, or stop counting.
	lda #12
	jsr cf_hdr
	lda cf_fno
	cmp cf_tmp
	lda cf_fno + 1
	sbc cf_tmp + 1
	bcc @bars
	lda #14
	jsr cf_hdr
	lda cf_tmp
	and cf_tmp + 1
	cmp #$ff
	bne @loop
	rts
@loop:
	lda cf_tmp
	sta cf_fno
	lda cf_tmp + 1
	sta cf_fno + 1
	lda #0
	sta cf_bar
	sta cf_bar + 1
	sta cf_seg
	sta cf_seg + 1
	lda #1
	sta cf_chg
@bars:
	; While the next bar has started, move to it.
	clc
	lda cf_bar
	adc #1
	sta cf_n
	lda cf_bar + 1
	adc #0
	sta cf_n + 1
	lda #8
	jsr cf_hdr
	lda cf_n
	cmp cf_tmp
	lda cf_n + 1
	sbc cf_tmp + 1
	bcs @segs
	lda #16
	jsr cf_hdr
	jsr cf_add2
	jsr cf_word
	lda cf_fno
	cmp cf_tmp
	lda cf_fno + 1
	sbc cf_tmp + 1
	bcc @segs
	lda cf_n
	sta cf_bar
	lda cf_n + 1
	sta cf_bar + 1
	jmp @bars
@segs:
	; While the next segment has started, move to it.
	clc
	lda cf_seg
	adc #1
	sta cf_n
	lda cf_seg + 1
	adc #0
	sta cf_n + 1
	lda #10
	jsr cf_hdr
	lda cf_n
	cmp cf_tmp
	lda cf_n + 1
	sbc cf_tmp + 1
	bcs @pending
	lda #18
	jsr cf_hdr
	lda cf_n
	sta cf_t2
	lda cf_n + 1
	sta cf_t2 + 1
	lda cf_size
	jsr cf_muladd
	jsr cf_word
	lda cf_bar
	cmp cf_tmp
	lda cf_bar + 1
	sbc cf_tmp + 1
	bcc @pending
	lda cf_n
	sta cf_seg
	lda cf_n + 1
	sta cf_seg + 1
	lda #1
	sta cf_chg
	jmp @segs
@pending:
	; A waiting state lands at the start of a bar (or phrase).
	lda cf_pend
	cmp #$ff
	beq @done
	lda cf_bar
	sta cf_n
	lda cf_bar + 1
	sta cf_n + 1
	lda #16
	jsr cf_hdr
	jsr cf_add2
	jsr cf_word
	lda cf_fno
	cmp cf_tmp
	bne @done
	lda cf_fno + 1
	cmp cf_tmp + 1
	bne @done
	lda cf_pend
	jsr cf_route
	cmp #2
	bne @land
	lda cf_bar
	and #3
	bne @done
@land:
	lda cf_pend
	sta cf_state
	lda #$ff
	sta cf_pend
	lda #1
	sta cf_chg
@done:
	lda cf_chg
	beq @next_frame
	jsr cf_recompute
@next_frame:
	inc cf_fno
	bne @end
	inc cf_fno + 1
@end:
	rts
