class_name ItStates
extends RefCounted
## Adaptive states in an Impulse Tracker module, for players that run the
## whole module themselves and offer no per-channel volume a game can
## reach (Maxmod on the GBA, the DOS players on the Gravis Ultrasound).
##
## The module holds the song more than once, in blocks of orders of the
## same length: block 0 as arranged, then one block per state, in which
## each channel's note volumes are scaled to its level in that state (off,
## low, mid or full: the loudest layer it carries, as in [ConsoleAdaptive])
## and set again where a bar changes them mid-note. Every block breaks its
## patterns at the same rows, so the same order in another block is the
## same place in the song: the game moves to it when a pattern starts
## (assets/adaptive/cf_module.c works out where). A looping block jumps
## back to its own loop; a block that doesn't loop ends on a silent order
## after the last block.

const RUNTIME := "res://assets/adaptive/cf_module.c"
## The music's channels (the last is left for sound effects).
const CHANNELS := SnesSong.CHANNEL_COUNT - 1
## Gains of the level codes the table holds: [1, 2] for low and mid.
const STEPS := [1, 2]


static func gain_of(code: int) -> float:
	match code:
		ConsoleAdaptive.OFF:
			return 0.0
		1:
			return pow(10.0, ConsoleAdaptive.LOW_DB / 20.0)
		2:
			return pow(10.0, ConsoleAdaptive.MID_DB / 20.0)
	return 1.0


## The adaptive table for [param snes] (see [method ConsoleAdaptive.build]),
## level codes as [constant STEPS].
static func table(snes: SnesSong) -> Dictionary:
	return ConsoleAdaptive.build(snes, CHANNELS, STEPS)


## The tracker rows of [param snes] for state [param state] of
## [param tab]: a copy of [method SnesSong.rows] with note volumes scaled.
static func state_rows(snes: SnesSong, tab: Dictionary, state: int) -> Array:
	var base := snes.rows()
	var levels: Array = tab["states"][state]["levels"]
	var segments: Array = tab["segments"]
	var bar_rows := maxi(snes.steps_per_bar, 1)
	var rows: Array = []
	rows.resize(base.size())
	var volume: Array = []
	var gains: Array = []
	for c in CHANNELS:
		volume.append(64)
		gains.append(1.0)
	var next_segment := 0
	for r in base.size():
		var row: Array = (base[r] as Array).duplicate()
		var moved: Array = []
		if next_segment < segments.size() and int(segments[next_segment]["bar"]) * bar_rows == r:
			var masks: Array = segments[next_segment]["masks"]
			for c in CHANNELS:
				var g := gain_of(ConsoleAdaptive.attenuation(int(masks[c]), levels, STEPS))
				if g != gains[c]:
					gains[c] = g
					moved.append(c)
			next_segment += 1
		for c in CHANNELS:
			var cell = row[c]
			if cell != null:
				cell = (cell as Dictionary).duplicate()
				row[c] = cell
			if cell != null and int(cell["volume"]) >= 0:
				volume[c] = int(cell["volume"])
				cell["volume"] = _scaled(volume[c], gains[c])
			elif moved.has(c):
				# Set the playing note's volume where the level changes.
				if cell == null:
					cell = {"note": -1, "instrument": 0, "volume": -1, "command": 0, "param": 0}
					row[c] = cell
				cell["volume"] = _scaled(volume[c], gains[c])
		var sfx = row[SnesSong.SFX_CHANNEL]
		if sfx != null:
			row[SnesSong.SFX_CHANNEL] = (sfx as Dictionary).duplicate()
		rows[r] = row
	return rows


static func _scaled(volume: int, gain: float) -> int:
	if gain <= 0.0 or volume <= 0:
		return 0
	return clampi(roundi(volume * gain), 1, 64)


## The module's layout with states: [method ItWriter.pattern_layout]'s
## {patterns, orders, loop_order} plus block_orders (orders a block),
## states (how many state blocks follow block 0; fewer than the song's
## when they wouldn't fit the module) and table.
## With [param max_bytes] (0 or more), the patterns must also fit in that
## many bytes (as Impulse Tracker packs them), for the SNES's audio RAM.
static func layout(snes: SnesSong, max_patterns: int, max_bytes := -1) -> Dictionary:
	var tab := table(snes)
	var base := ItWriter.pattern_layout(snes)
	var starts: Array = base["starts"]
	var n := starts.size()
	var variants: Array = [_copy_rows(snes.rows())]
	for s in (tab["states"] as Array).size():
		variants.append(state_rows(snes, tab, s))
	while true:
		var result := _blocks(snes, variants, starts, int(base["loop_order"]))
		if (result["orders"] as Array).size() <= ItWriter.MAX_ORDERS and (result["patterns"] as Array).size() <= max_patterns \
				and (max_bytes < 0 or variants.size() == 1 or pattern_bytes(result) <= max_bytes):
			result["block_orders"] = n
			result["states"] = variants.size() - 1
			result["table"] = tab
			return result
		variants.pop_back()
	return {}


## The bytes of a layout's patterns, packed as in the module.
static func pattern_bytes(lay: Dictionary) -> int:
	var total := 0
	for p in lay["patterns"]:
		total += ItWriter._pattern(p).size()
	return total


static func _copy_rows(rows: Array) -> Array:
	var out: Array = []
	for row in rows:
		var copy: Array = (row as Array).duplicate()
		for c in copy.size():
			if copy[c] != null:
				copy[c] = (copy[c] as Dictionary).duplicate()
		out.append(copy)
	return out


static func _blocks(snes: SnesSong, variants: Array, starts: Array, loop_order: int) -> Dictionary:
	var n := starts.size()
	var row_count: int = (variants[0] as Array).size()
	var end_order := n * variants.size()
	var patterns: Array = []
	var keys := {}
	var orders: Array = []
	for b in variants.size():
		var rows: Array = variants[b]
		# The block's last row jumps back to its own loop, or to the silent
		# order at the end.
		var last: Dictionary = rows[row_count - 1][SnesSong.SFX_CHANNEL] if rows[row_count - 1][SnesSong.SFX_CHANNEL] != null else {"note": -1, "instrument": 0, "volume": -1, "command": 0, "param": 0}
		last["command"] = SnesSong.CMD_JUMP
		last["param"] = b * n + loop_order if snes.looping else end_order
		rows[row_count - 1][SnesSong.SFX_CHANNEL] = last
		for i in n:
			var first: int = starts[i]
			var stop: int = starts[i + 1] if i + 1 < n else row_count
			var chunk: Array = rows.slice(first, stop)
			var key := var_to_str(chunk)
			if not keys.has(key):
				keys[key] = patterns.size()
				patterns.append(chunk)
			orders.append(keys[key])
	if not snes.looping:
		var silent: Array = []
		silent.resize(SnesSong.CHANNEL_COUNT)
		for c in CHANNELS:
			silent[c] = {"note": SnesSong.NOTE_CUT, "instrument": 0, "volume": -1, "command": 0, "param": 0}
		orders.append(patterns.size())
		patterns.append([silent])
	return {"patterns": patterns, "orders": orders, "loop_order": loop_order}


## song_states.h: the state numbers, how many orders a block has, and
## each state's lowest intensity, for cf_module.c.
static func header(snes: SnesSong, lay: Dictionary) -> String:
	var tab: Dictionary = lay["table"]
	var count := int(lay["states"])
	var lines: PackedStringArray = [
		"/* %s: adaptive states for cf_module.c. */" % snes.title.replace("*/", ""),
		"#ifndef CF_SONG_STATES_H",
		"#define CF_SONG_STATES_H",
	]
	var mins: PackedStringArray = []
	for s in count:
		lines.append("#define CF_STATE_%s %d" % [ConsoleAdaptive.c_name(str(tab["states"][s]["name"])), s])
		mins.append(str(int(tab["states"][s]["min"])))
	lines.append_array([
		"#define CF_STATE_COUNT %d" % count,
		"/* Orders in each block: block 0 is the song as arranged, block n + 1 state n. */",
		"#define CF_BLOCK_ORDERS %d" % int(lay["block_orders"]),
		"static const unsigned char cf_state_min[%d] = { %s };" % [maxi(count, 1), ", ".join(mins) if count > 0 else "0"],
		"#endif",
	])
	return "\n".join(lines) + "\n"


static func runtime() -> String:
	return FileAccess.get_file_as_string(RUNTIME)


## The README section on states. [param jump] says how the player moves
## to an order (e.g. "mmPosition(order)").
static func readme(snes: SnesSong, lay: Dictionary, module_file: String, jump: String) -> PackedStringArray:
	var count := int(lay["states"])
	if count == 0:
		return PackedStringArray(["", "Adaptive states: this song has none, so %s plays as arranged." % module_file])
	var tab: Dictionary = lay["table"]
	var n := int(lay["block_orders"])
	var lines: PackedStringArray = [
		"",
		"Adaptive states (set_state and intensity, as in the app):",
		"%s holds the song %d times, in blocks of %d orders: orders 0 to %d play" % [module_file, count + 1, n, n - 1],
		"it as arranged, and each state's block follows with its channels turned",
		"down or off as the state says:",
	]
	for s in count:
		lines.append("  orders %3d to %3d  %s (CF_STATE_%s)" % [(s + 1) * n, (s + 2) * n - 1, tab["states"][s]["name"], ConsoleAdaptive.c_name(str(tab["states"][s]["name"]))])
	if count < (tab["states"] as Array).size():
		lines.append("(The other states didn't fit in the module.)")
	lines.append_array([
		"The same order in another block is the same place in the song, so a",
		"state change is a move to another block when a pattern starts. With",
		"song_states.h and cf_module.c, call cf_set_state(n), cf_set_intensity(0",
		"to 255) or cf_clear_state() at any time, and each time the player starts",
		"a new order, ask cf_order(order) where to go: if it isn't that order,",
		"%s. The change is a cut, at the next pattern" % jump,
		"(up to four bars), rather than the bar or phrase the song's transitions",
		"ask for.",
	])
	return lines
