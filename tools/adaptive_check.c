/*
 * adaptive_check.c: runs assets/adaptive/cf_adaptive.c on a state table
 * with a script of calls, printing every channel's attenuation each frame,
 * so CI can compare it with ConsoleAdaptive.Runtime (tools/adaptive_trace.gd).
 *
 *   cc -I assets/adaptive -o adaptive_check tools/adaptive_check.c
 *   ./adaptive_check table.bin script.txt frames > trace.txt
 *
 * Script lines: "<frame> state <n>", "<frame> intensity <v>",
 * "<frame> clear". Calls run before that frame's cf_frame().
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

unsigned char cf_table[65536];
#include "cf_adaptive.c"

int main(int argc, char **argv)
{
	FILE *f;
	long frames, frame;
	int calls_frame[1024], calls_value[1024];
	char calls_kind[1024][16];
	int call_count = 0, next = 0, c;
	if (argc < 4)
		return 2;
	f = fopen(argv[1], "rb");
	if (!f)
		return 1;
	fread(cf_table, 1, sizeof(cf_table), f);
	fclose(f);
	f = fopen(argv[2], "r");
	if (!f)
		return 1;
	while (call_count < 1024) {
		calls_value[call_count] = 0;
		if (fscanf(f, "%d %15s", &calls_frame[call_count], calls_kind[call_count]) != 2)
			break;
		if (strcmp(calls_kind[call_count], "clear") != 0)
			fscanf(f, "%d", &calls_value[call_count]);
		++call_count;
	}
	fclose(f);
	frames = atol(argv[3]);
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
		printf("%ld %d", frame, cf_state);
		for (c = 0; c < cf_table[4]; ++c)
			printf(" %d", cf_att[c]);
		printf("\n");
	}
	return 0;
}
