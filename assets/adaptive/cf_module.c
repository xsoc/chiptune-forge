/*
 * cf_module.c: adaptive states for Chiptune Forge's Impulse Tracker
 * exports (Maxmod on the GBA, the Gravis Ultrasound's module on DOS).
 *
 * The module holds the song once as arranged and once per state, in
 * blocks of CF_BLOCK_ORDERS orders (see README.txt). Include it once after
 * the song's header:
 *
 *     #include "song_states.h"
 *     #include "cf_module.c"
 *
 *     cf_set_state(n);        n from song_states.h, e.g. CF_STATE_COMBAT
 *     cf_set_intensity(v);    0 to 255: picks the state whose band holds v
 *     cf_clear_state();       back to the song as arranged
 *
 * and each time the player starts a new order, move to cf_order(order)
 * when it differs. Plain C89.
 */

#define CF_NONE 255

unsigned char cf_state = CF_NONE;

void cf_set_state(unsigned char state)
{
	if (state < CF_STATE_COUNT)
		cf_state = state;
}

/* The state with the highest lowest-intensity at or below v. */
unsigned char cf_state_for(unsigned char v)
{
	unsigned char s, best = CF_NONE, best_min = 0;
	for (s = 0; s < CF_STATE_COUNT; ++s)
		if (cf_state_min[s] <= v && (best == CF_NONE || cf_state_min[s] > best_min)) {
			best = s;
			best_min = cf_state_min[s];
		}
	return best;
}

void cf_set_intensity(unsigned char v)
{
	unsigned char s = cf_state_for(v);
	if (s != CF_NONE)
		cf_state = s;
}

void cf_clear_state(void)
{
	cf_state = CF_NONE;
}

/* The order to play instead of order: the same place in the block of the
   current state. Orders past the blocks (the silent end) stay. */
unsigned int cf_order(unsigned int order)
{
	unsigned int block = cf_state == CF_NONE ? 0 : cf_state + 1u;
	if (order >= (CF_STATE_COUNT + 1u) * CF_BLOCK_ORDERS)
		return order;
	return order % CF_BLOCK_ORDERS + block * CF_BLOCK_ORDERS;
}
