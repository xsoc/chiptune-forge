/*
 * dos_filter_check.c: runs assets/adaptive/cf_dos.c on a DOS export's
 * song_adaptive.h with the adaptive script, checking that every channel
 * the filter follows ends each frame at its written value turned down by
 * the runtime's attenuation (written through the filter, or rewritten by
 * cf_dos_refresh).
 *
 *   cc -DCF_OPL -include adaptive/pc_adlib.h -I assets/adaptive \
 *      -o check tools/dos_filter_check.c
 *   ./check tools/adaptive_script.txt frames
 * (CF_OPL, CF_PSG or CF_MIDI.)
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static unsigned char card[2][256];
static int writes;

#define CF_OPL_WRITE(bank, reg, value) (card[bank][reg] = (value), ++writes)
#define CF_PSG_WRITE(value) (card[0][((value) >> 5) & 3] = (value), ++writes)
#define CF_MIDI_WRITE(channel, value) (card[0][channel] = (value), ++writes)
#include "cf_adaptive.c"
#include "cf_dos.c"

static int fail(long frame, const char *what, int at, int got, int want)
{
	printf("frame %ld: %s %d is %d, expected %d\n", frame, what, at, got, want);
	return 1;
}

int main(int argc, char **argv)
{
	FILE *f;
	long frames, frame;
	int calls_frame[256], calls_value[256];
	char calls_kind[256][16];
	int call_count = 0, next = 0, i, a, want;
	if (argc < 3)
		return 2;
	f = fopen(argv[1], "r");
	if (!f)
		return 1;
	while (call_count < 256) {
		calls_value[call_count] = 0;
		if (fscanf(f, "%d %15s", &calls_frame[call_count], calls_kind[call_count]) != 2)
			break;
		if (strcmp(calls_kind[call_count], "clear") != 0)
			fscanf(f, "%d", &calls_value[call_count]);
		++call_count;
	}
	fclose(f);
	frames = atol(argv[2]);
	cf_start();
	for (frame = 0; frame < frames; ++frame) {
		while (next < call_count && calls_frame[next] == frame) {
			if (strcmp(calls_kind[next], "state") == 0)
				cf_set_state((unsigned char)calls_value[next]);
			else if (strcmp(calls_kind[next], "intensity") == 0)
				cf_set_intensity((unsigned char)calls_value[next]);
			else
				cf_clear_state();
			++next;
		}
		cf_frame();
#ifdef CF_OPL
		/* The player loads channel patches now and then: every TL with
		   KSL bits and level 10, channel 0 of each bank additive. */
		if (frame % 97 == 0)
			for (i = 0; i < 44; ++i) {
				int bank = i / 22, slot = i % 22;
				if ((slot & 7) > 5)
					continue;
				card[bank][0xC0] = cf_opl_filter((unsigned char)bank, 0xC0, 1);
				card[bank][0x40 + slot] = cf_opl_filter((unsigned char)bank, (unsigned char)(0x40 + slot), 0x4A);
			}
		cf_dos_refresh();
		for (i = 0; i < 44; ++i) {
			int bank = i / 22, slot = i % 22, m = cf_opl_map[bank][slot];
			int ch = (slot >> 3) * 3 + (slot & 7) % 3;
			if ((slot & 7) > 5 || m == 255)
				continue;
			want = 0x4A;
			if (!((m & 0xC0) == 0x80 && ch != 0)) {
				a = cf_att[m & 0x3F];
				want = a == CF_OFF ? 0x7F : 0x40 | (10 + a > 63 ? 63 : 10 + a);
			}
			if (card[bank][0x40 + slot] != want)
				return fail(frame, "TL slot", i, card[bank][0x40 + slot], want);
		}
#endif
#ifdef CF_PSG
		if (frame % 61 == 0)
			for (i = 0; i < 4; ++i)
				card[0][i] = cf_psg_filter((unsigned char)(0x90 | (i << 5) | 2));
		cf_dos_refresh();
		for (i = 0; i < 4; ++i) {
			a = cf_att[i];
			want = 0x90 | (i << 5) | (a == CF_OFF || 2 + a > 15 ? 15 : 2 + a);
			if (card[0][i] != want)
				return fail(frame, "volume", i, card[0][i], want);
		}
#endif
#ifdef CF_MIDI
		if (frame % 61 == 0)
			for (i = 0; i < CF_BYTE(4); ++i)
				card[0][i] = cf_midi_filter((unsigned char)i, 100);
		cf_dos_refresh();
		for (i = 0; i < CF_BYTE(4); ++i) {
			a = cf_att[i];
			want = a == CF_OFF ? 0 : (100 * cf_midi_scale[a > 15 ? 15 : a]) >> 7;
			if (card[0][i] != want)
				return fail(frame, "controller 7 on channel", i, card[0][i], want);
		}
#endif
	}
	printf("%ld frames, %d rewrites\n", frames, writes);
	return 0;
}
