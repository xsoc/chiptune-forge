; cf_adaptive_z80.asm: adaptive states for Chiptune Forge's Z80 player
; (Pasmo syntax). The same logic as cf_adaptive.c: see that file for what
; the calls do, and scripts/targets/console_adaptive.gd for the table.
;
; Include this file next to ay_player.asm, with CF_RAM defined as the
; address of 16 bytes of RAM. Before ay_init:
;
;     ld hl,states        ; the song's state table (adaptive.bin)
;     call cf_init
;
; Then, at any time:
;
;     ld a,n              ; a state number (see the README)
;     call cf_set_state
;     ld a,v              ; or an intensity, 0 to 255
;     call cf_set_intensity
;     call cf_clear_state ; back to the song as arranged
;
; These change AF, BC, DE and HL.

CF_TABLE	equ CF_RAM
CF_FRAME	equ CF_RAM + 2
CF_BAR		equ CF_RAM + 4
CF_SEG		equ CF_RAM + 6
CF_STATE	equ CF_RAM + 8
CF_PEND		equ CF_RAM + 9
CF_TMP		equ CF_RAM + 10
CF_CHG		equ CF_RAM + 11
; Each channel's attenuation (4 channels at most): 0 full, 255 silent.
CF_ATT		equ CF_RAM + 12

; cf_init: use the state table at HL, with no state chosen.
cf_init:
	ld (CF_TABLE),hl
	; fall through

; cf_start: back to the start of the song, with no state chosen.
cf_start:
	ld hl,0
	ld (CF_FRAME),hl
	ld (CF_BAR),hl
	ld (CF_SEG),hl
	ld a,255
	ld (CF_STATE),a
	ld (CF_PEND),a
	jp cf_recompute

; cf_word: HL = the 16-bit value at table offset HL. Changes DE.
cf_word:
	ld de,(CF_TABLE)
	add hl,de
	ld e,(hl)
	inc hl
	ld d,(hl)
	ex de,hl
	ret

; cf_byte: A = the byte at table offset HL. Changes DE and HL.
cf_byte:
	ld de,(CF_TABLE)
	add hl,de
	ld a,(hl)
	ret

; cf_mul: HL = DE * A.
cf_mul:
	ld hl,0
	or a
	ret z
cf_mul_add:
	add hl,de
	dec a
	jr nz,cf_mul_add
	ret

; cf_segsize: A = the size of a segment, 2 + states * channels. Changes BC.
cf_segsize:
	ld hl,4
	call cf_byte
	ld b,a
	ld hl,5
	call cf_byte
	ld c,a
	ld a,2
cf_segsize_add:
	add a,c
	djnz cf_segsize_add
	ret

; cf_recompute: every channel's attenuation for the state and segment.
cf_recompute:
	ld hl,4
	call cf_byte
	ld b,a
	push bc
	ld hl,5
	call cf_byte
	ld c,a
	ld a,(CF_STATE)
	cp c
	jr nc,cf_recompute_full
	ld hl,10
	call cf_word
	ld a,h
	or l
	jr z,cf_recompute_full
	; offset = segments + segment * size + 2 + state * channels
	call cf_segsize
	ld de,(CF_SEG)
	call cf_mul
	push hl
	ld a,(CF_STATE)
	ld e,a
	ld d,0
	ld hl,4
	push de
	call cf_byte
	pop de
	call cf_mul
	pop de
	add hl,de
	inc hl
	inc hl
	push hl
	ld hl,18
	call cf_word
	pop de
	add hl,de
	ld de,(CF_TABLE)
	add hl,de
	pop bc
	ld de,CF_ATT
cf_recompute_copy:
	ld a,(hl)
	ld (de),a
	inc hl
	inc de
	djnz cf_recompute_copy
	ret
cf_recompute_full:
	pop bc
	ld hl,CF_ATT
	xor a
cf_recompute_zero:
	ld (hl),a
	inc hl
	djnz cf_recompute_zero
	ret

; cf_route: A = how a change to state A lands (0 now, 1 bar, 2 phrase).
cf_route:
	push bc
	ld c,a
	ld hl,5
	call cf_byte
	ld b,a
	ld a,(CF_STATE)
	cp b
	jr c,cf_route_from
	ld a,b
cf_route_from:
	ld e,a
	ld d,0
	ld a,b
	call cf_mul
	ld e,c
	ld d,0
	add hl,de
	push hl
	ld hl,22
	call cf_word
	pop de
	add hl,de
	call cf_byte
	pop bc
	ret

; cf_set_state: move to state A (now, or when its rule says).
cf_set_state:
	ld c,a
	ld hl,5
	call cf_byte
	ld b,a
	ld a,c
	cp b
	ret nc
	ld a,(CF_STATE)
	cp c
	jr nz,cf_set_state_new
	ld a,255
	ld (CF_PEND),a
	ret
cf_set_state_new:
	ld a,c
	call cf_route
	or a
	jr nz,cf_set_state_wait
	ld a,c
	ld (CF_STATE),a
	ld a,255
	ld (CF_PEND),a
	jp cf_recompute
cf_set_state_wait:
	ld a,c
	ld (CF_PEND),a
	ret

; cf_state_for: A = the state whose intensity band holds A, or 255.
cf_state_for:
	ld c,a
	ld hl,5
	call cf_byte
	ld (CF_TMP),a
	ld b,a
	ld d,255
	or a
	jr z,cf_state_for_done
	push de
	ld hl,20
	call cf_word
	ld de,(CF_TABLE)
	add hl,de
	pop de
	ld e,0
cf_state_for_loop:
	ld a,(hl)
	cp c
	jr z,cf_state_for_fits
	jr nc,cf_state_for_next
cf_state_for_fits:
	ld a,d
	inc a
	ld a,(hl)
	jr z,cf_state_for_take
	cp e
	jr z,cf_state_for_next
	jr c,cf_state_for_next
cf_state_for_take:
	ld e,a
	ld a,(CF_TMP)
	sub b
	ld d,a
cf_state_for_next:
	inc hl
	djnz cf_state_for_loop
cf_state_for_done:
	ld a,d
	ret

; cf_set_intensity: move to the state for intensity A (0 to 255).
cf_set_intensity:
	call cf_state_for
	ld c,a
	ld a,(CF_STATE)
	cp c
	jr nz,cf_set_intensity_new
	ld a,255
	ld (CF_PEND),a
	ret
cf_set_intensity_new:
	ld a,c
	inc a
	ret z
	ld a,(CF_PEND)
	cp c
	ret z
	ld a,c
	jp cf_set_state

; cf_clear_state: back to the song as arranged.
cf_clear_state:
	ld a,255
	ld (CF_STATE),a
	ld (CF_PEND),a
	jp cf_recompute

; cf_frame: move on one frame (the player calls it once per music frame).
cf_frame:
	ld hl,5
	call cf_byte
	or a
	ret z
	xor a
	ld (CF_CHG),a
	; Past the end: back to the loop frame, or stop counting.
	ld hl,12
	call cf_word
	ex de,hl
	ld hl,(CF_FRAME)
	or a
	sbc hl,de
	jr c,cf_frame_bars
	ld hl,14
	call cf_word
	ld a,h
	and l
	inc a
	ret z
	ld (CF_FRAME),hl
	ld hl,0
	ld (CF_BAR),hl
	ld (CF_SEG),hl
	ld a,1
	ld (CF_CHG),a
cf_frame_bars:
	; While the next bar has started, move to it.
	ld hl,(CF_BAR)
	inc hl
	push hl
	ld hl,8
	call cf_word
	pop de
	or a
	sbc hl,de
	jr c,cf_frame_segs
	jr z,cf_frame_segs
	push de
	ld hl,16
	call cf_word
	pop de
	push de
	add hl,de
	add hl,de
	call cf_word
	ex de,hl
	ld hl,(CF_FRAME)
	or a
	sbc hl,de
	pop de
	jr c,cf_frame_segs
	ld (CF_BAR),de
	jr cf_frame_bars
cf_frame_segs:
	; While the next segment has started, move to it.
	ld hl,(CF_SEG)
	inc hl
	push hl
	ld hl,10
	call cf_word
	pop de
	or a
	sbc hl,de
	jr c,cf_frame_pending
	jr z,cf_frame_pending
	push de
	call cf_segsize
	pop de
	push de
	call cf_mul
	push hl
	ld hl,18
	call cf_word
	pop de
	add hl,de
	call cf_word
	ex de,hl
	ld hl,(CF_BAR)
	or a
	sbc hl,de
	pop de
	jr c,cf_frame_pending
	ld (CF_SEG),de
	ld a,1
	ld (CF_CHG),a
	jr cf_frame_segs
cf_frame_pending:
	; A waiting state lands at the start of a bar (or phrase).
	ld a,(CF_PEND)
	inc a
	jr z,cf_frame_done
	ld hl,16
	call cf_word
	ld de,(CF_BAR)
	add hl,de
	add hl,de
	call cf_word
	ex de,hl
	ld hl,(CF_FRAME)
	or a
	sbc hl,de
	jr nz,cf_frame_done
	ld a,(CF_PEND)
	call cf_route
	cp 2
	jr nz,cf_frame_land
	ld a,(CF_BAR)
	and 3
	jr nz,cf_frame_done
cf_frame_land:
	ld a,(CF_PEND)
	ld (CF_STATE),a
	ld a,255
	ld (CF_PEND),a
	ld a,1
	ld (CF_CHG),a
cf_frame_done:
	ld a,(CF_CHG)
	or a
	call nz,cf_recompute
	ld hl,(CF_FRAME)
	inc hl
	ld (CF_FRAME),hl
	ret
