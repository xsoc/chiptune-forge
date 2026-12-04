/*
 * cf_dos.c: adaptive states for Chiptune Forge's DOS exports.
 *
 * DOS games play the exported files (IMF, DRO, VGM or MIDI) with their own
 * player, so this file works as a filter on the bytes the player sends to
 * the card: it turns each channel down by its attenuation from
 * cf_adaptive.c, and writes the card again when a state change moves a
 * channel. Plain C89 (Open Watcom, DJGPP, Borland, Microsoft C).
 *
 * Define one of CF_OPL, CF_PSG or CF_MIDI and the function that reaches
 * the card, then include it after cf_adaptive.c:
 *
 *     #define CF_OPL
 *     #define CF_OPL_WRITE(bank, reg, value)  opl_write(bank, reg, value)
 *     #include "song_adaptive.h"    (cf_table, cf_opl_map)
 *     #include "cf_adaptive.c"
 *     #include "cf_dos.c"
 *
 * Each music frame (1/70 s of song time for the OPL, 1/60 s for the
 * Tandy's SN76496, one step of the song for MIDI; see README.txt):
 *
 *     cf_frame();
 *     ... send that frame's writes, each through the filter:
 *         opl_write(bank, reg, cf_opl_filter(bank, reg, value));
 *         outp(0xC0, cf_psg_filter(byte));
 *         if CC 7: value = cf_midi_filter(channel, value);
 *     cf_dos_refresh();    rewrites what the attenuation has moved
 */

#ifdef CF_OPL
/*
 * cf_opl_map[bank][slot] (from song_adaptive.h): the table channel whose
 * level an operator slot follows, for each of the 22 operator slots
 * (register 40h + slot) of each bank; 255 for none. Bit 7: a modulator,
 * which sounds only when its channel is in additive mode (bit 0 of C0h);
 * bit 6: a rhythm mode drum's own operator, which always sounds.
 */
static unsigned char cf_opl_tl[2][22];
static unsigned char cf_opl_sent[2][22];
static unsigned char cf_opl_seen[2][22];
static unsigned char cf_opl_c0[2][9];

static unsigned char cf_opl_level(unsigned char bank, unsigned char slot)
{
	unsigned char map = cf_opl_map[bank][slot];
	unsigned char tl = cf_opl_tl[bank][slot];
	unsigned char ch = (unsigned char)((slot >> 3) * 3 + (slot & 7) % 3);
	unsigned int level;
	if (map == 255)
		return tl;
	if ((map & 0xC0) == 0x80 && !(cf_opl_c0[bank][ch] & 1))
		return tl;
	if (cf_att[map & 0x3F] == CF_OFF)
		return (unsigned char)(tl | 63);
	level = (unsigned int)(tl & 63) + cf_att[map & 0x3F];
	if (level > 63)
		level = 63;
	return (unsigned char)((tl & 0xC0) | level);
}

/* The value to write to register reg of bank (0, or 1 for the OPL3's
   second bank or the right-hand OPL2). */
unsigned char cf_opl_filter(unsigned char bank, unsigned char reg, unsigned char value)
{
	unsigned char slot;
	bank &= 1;
	if (reg >= 0xC0 && reg <= 0xC8) {
		cf_opl_c0[bank][reg - 0xC0] = value;
		return value;
	}
	if (reg < 0x40 || reg > 0x55 || ((reg - 0x40) & 7) > 5)
		return value;
	slot = (unsigned char)(reg - 0x40);
	cf_opl_tl[bank][slot] = value;
	cf_opl_seen[bank][slot] = 1;
	cf_opl_sent[bank][slot] = cf_opl_level(bank, slot);
	return cf_opl_sent[bank][slot];
}

void cf_dos_refresh(void)
{
	unsigned char bank, slot, level;
	for (bank = 0; bank < 2; ++bank)
		for (slot = 0; slot < 22; ++slot) {
			if (!cf_opl_seen[bank][slot] || (slot & 7) > 5)
				continue;
			level = cf_opl_level(bank, slot);
			if (level != cf_opl_sent[bank][slot]) {
				cf_opl_sent[bank][slot] = level;
				CF_OPL_WRITE(bank, 0x40 + slot, level);
			}
		}
}
#endif

#ifdef CF_PSG
/* The SN76496's volume bytes (1cc1vvvv, v the attenuation in 2 dB steps,
   15 silent); channel c is table channel c (3: noise). */
static unsigned char cf_psg_vol[4];
static unsigned char cf_psg_sent[4];
static unsigned char cf_psg_seen[4];

static unsigned char cf_psg_level(unsigned char c)
{
	unsigned int v = cf_psg_vol[c];
	if (cf_att[c] == CF_OFF)
		return 15;
	v += cf_att[c];
	return (unsigned char)(v > 15 ? 15 : v);
}

unsigned char cf_psg_filter(unsigned char value)
{
	unsigned char c;
	if ((value & 0x90) != 0x90)
		return value;
	c = (unsigned char)((value >> 5) & 3);
	cf_psg_vol[c] = (unsigned char)(value & 15);
	cf_psg_seen[c] = 1;
	cf_psg_sent[c] = cf_psg_level(c);
	return (unsigned char)((value & 0xF0) | cf_psg_sent[c]);
}

void cf_dos_refresh(void)
{
	unsigned char c, level;
	for (c = 0; c < 4; ++c) {
		if (!cf_psg_seen[c])
			continue;
		level = cf_psg_level(c);
		if (level != cf_psg_sent[c]) {
			cf_psg_sent[c] = level;
			CF_PSG_WRITE((unsigned char)(0x90 | (c << 5) | level));
		}
	}
}
#endif

#ifdef CF_MIDI
/* Channel volume (controller 7) on MIDI channel c (0 to 15) follows table
   channel c, whose attenuation is in decibels. A module's gain goes with
   the square of the controller, so a decibel is a factor of 10^(1/40). */
static const unsigned char cf_midi_scale[16] = {
	128, 121, 114, 108, 102, 96, 91, 86, 81, 76, 72, 68, 64, 61, 57, 54
};
static unsigned char cf_midi_vol[16];
static unsigned char cf_midi_sent[16];
static unsigned char cf_midi_seen[16];

static unsigned char cf_midi_level(unsigned char c)
{
	unsigned char a = cf_att[c];
	if (a == CF_OFF)
		return 0;
	if (a > 15)
		a = 15;
	return (unsigned char)(((unsigned int)cf_midi_vol[c] * cf_midi_scale[a]) >> 7);
}

/* The value to send for controller 7 on channel c. */
unsigned char cf_midi_filter(unsigned char c, unsigned char value)
{
	c &= 15;
	cf_midi_vol[c] = (unsigned char)(value & 127);
	cf_midi_seen[c] = 1;
	cf_midi_sent[c] = cf_midi_level(c);
	return cf_midi_sent[c];
}

void cf_dos_refresh(void)
{
	unsigned char c, level;
	for (c = 0; c < 16; ++c) {
		if (!cf_midi_seen[c] || c >= CF_BYTE(4))
			continue;
		level = cf_midi_level(c);
		if (level != cf_midi_sent[c]) {
			cf_midi_sent[c] = level;
			CF_MIDI_WRITE(c, level);
		}
	}
}
#endif
