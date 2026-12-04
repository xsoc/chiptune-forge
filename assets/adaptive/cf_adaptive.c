/*
 * cf_adaptive.c: adaptive states for Chiptune Forge's console exports.
 *
 * Lets a game switch the song between its states (such as Explore, Tension,
 * Combat and Boss) by name or by intensity, the way ChipMusicPlayer does in
 * Godot. Each chip channel takes the level (off, low, mid or full) of the
 * loudest song layer it is carrying at the time; a change lands now, on the
 * next bar or on the next phrase, from the song's transition rules.
 *
 * Plain C for GBDK, HuCC, SDCC, devkitARM, SGDK and cc65. Include it once
 * after defining where the table is:
 *
 *     #include "song_adaptive.h"   (const unsigned char cf_table[] = ...)
 *     #include "cf_adaptive.c"
 *
 * or define CF_BYTE(offset) to read the table some other way (the PC Engine
 * player uses farpeek on #incbin data). Then:
 *
 *     cf_start();             when the song starts
 *     cf_frame();             once per music frame, BEFORE the driver's update
 *     cf_set_state(n);        n from song_adaptive.h, e.g. CF_STATE_COMBAT
 *     cf_set_intensity(v);    0 to 255: picks the state whose band holds v
 *     cf_clear_state();       back to the song as arranged
 *
 * cf_att[c] is chip channel c's attenuation in the chip's own volume steps
 * (0 for full, CF_OFF for silent). The player or wrapper applies it.
 * The table format is described in scripts/targets/console_adaptive.gd.
 */

#ifndef CF_BYTE
#define CF_BYTE(offset) (cf_table[offset])
#endif

#ifndef CF_MAX_CHANNELS
#define CF_MAX_CHANNELS 16
#endif

#define CF_OFF 255
#define CF_NONE 255
#define CF_NO_LOOP 0xFFFF

unsigned char cf_att[CF_MAX_CHANNELS];
unsigned char cf_state;
unsigned char cf_pending;
unsigned int cf_frame_no;
unsigned int cf_bar;
unsigned int cf_segment;
unsigned int cf_w;

unsigned int cf_word(unsigned int offset)
{
	cf_w = CF_BYTE(offset + 1);
	cf_w = (cf_w << 8) | CF_BYTE(offset);
	return cf_w;
}

/* Every channel's attenuation for the current state and segment. */
void cf_recompute(void)
{
	unsigned char c;
	unsigned char channels;
	unsigned int at;
	channels = CF_BYTE(4);
	if (cf_state >= CF_BYTE(5) || cf_word(10) == 0) {
		for (c = 0; c < channels; ++c)
			cf_att[c] = 0;
		return;
	}
	at = cf_word(18) + cf_segment * (2 + CF_BYTE(5) * channels) + 2 + cf_state * channels;
	for (c = 0; c < channels; ++c)
		cf_att[c] = CF_BYTE(at + c);
}

void cf_start(void)
{
	cf_frame_no = 0;
	cf_bar = 0;
	cf_segment = 0;
	cf_state = CF_NONE;
	cf_pending = CF_NONE;
	cf_recompute();
}

/* How a change from the current state to state s lands: 0 now, 1 next bar,
   2 next phrase. */
unsigned char cf_route(unsigned char s)
{
	unsigned char from;
	from = cf_state;
	if (from >= CF_BYTE(5))
		from = CF_BYTE(5);
	return CF_BYTE(cf_word(22) + from * CF_BYTE(5) + s);
}

void cf_set_state(unsigned char s)
{
	if (s >= CF_BYTE(5))
		return;
	if (s == cf_state) {
		cf_pending = CF_NONE;
		return;
	}
	if (cf_route(s) == 0) {
		cf_state = s;
		cf_pending = CF_NONE;
		cf_recompute();
	} else {
		cf_pending = s;
	}
}

/* The state whose intensity band holds v (0 to 255), or CF_NONE. */
unsigned char cf_state_for(unsigned char v)
{
	unsigned char s;
	unsigned char best;
	unsigned char lowest;
	unsigned char best_min;
	best = CF_NONE;
	best_min = 0;
	for (s = 0; s < CF_BYTE(5); ++s) {
		lowest = CF_BYTE(cf_word(20) + s);
		if (lowest <= v && (best == CF_NONE || lowest > best_min)) {
			best = s;
			best_min = lowest;
		}
	}
	return best;
}

void cf_set_intensity(unsigned char v)
{
	unsigned char s;
	s = cf_state_for(v);
	if (s == cf_state)
		cf_pending = CF_NONE;
	else if (s != CF_NONE && s != cf_pending)
		cf_set_state(s);
}

void cf_clear_state(void)
{
	cf_state = CF_NONE;
	cf_pending = CF_NONE;
	cf_recompute();
}

/* Moves on one frame. Call once per music frame, before the driver writes
   the chip, so the frame's writes use the new levels. */
void cf_frame(void)
{
	unsigned char changed;
	unsigned int seg_size;
	if (CF_BYTE(5) == 0)
		return;
	changed = 0;
	if (cf_frame_no >= cf_word(12)) {
		if (cf_word(14) == CF_NO_LOOP)
			return;
		cf_frame_no = cf_word(14);
		cf_bar = 0;
		cf_segment = 0;
		changed = 1;
	}
	while (cf_bar + 1 < cf_word(8) && cf_frame_no >= cf_word(cf_word(16) + (cf_bar + 1) * 2))
		++cf_bar;
	seg_size = 2 + CF_BYTE(5) * CF_BYTE(4);
	while (cf_segment + 1 < cf_word(10) && cf_bar >= cf_word(cf_word(18) + (cf_segment + 1) * seg_size)) {
		++cf_segment;
		changed = 1;
	}
	if (cf_pending != CF_NONE && cf_frame_no == cf_word(cf_word(16) + cf_bar * 2)) {
		if (cf_route(cf_pending) != 2 || (cf_bar & 3) == 0) {
			cf_state = cf_pending;
			cf_pending = CF_NONE;
			changed = 1;
		}
	}
	if (changed)
		cf_recompute();
	++cf_frame_no;
}
