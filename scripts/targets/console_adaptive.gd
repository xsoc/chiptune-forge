class_name ConsoleAdaptive
extends RefCounted
## Adaptive states for the console players: the song's states, intensity
## bands and transition timing, packed into a small table that each
## exported player reads, so a game can call set_state or set an intensity
## on the console the way [ChipMusicPlayer] does in Godot.
##
## The consoles play one fixed arrangement, in which a chip channel may
## carry different song layers from section to section (see
## [member NesSong.feeds]). Like the console previews, each chip channel
## takes the level of the loudest layer it is carrying now, so a state turns
## a channel down, or off, only while all of its layers are down or off.
##
## Levels are off, low, mid and full ([constant ChipMusicPlayer.LEVELS]).
## Each player turns them into its chip's own volume steps: the table holds
## how many steps "low" and "mid" take off. A state change lands now, on the
## next bar, or on the next phrase (4 bars), from the song's transition
## rules; "beat" rules land on the next bar, since the players count bars.
## Crossfades and stingers are not played: a state change is a cut.
##
## Table format (all 16-bit values little-endian, offsets from the start):
##   0  "CFA", version 1
##   4  chip channels C, 5 states S (0: the song has none, and the calls
##      do nothing), 6 and 7 zero
##   8  bars B, 10 segments N
##   12 frames in the song (the loop end), 14 loop frame (65535: no loop)
##   16 offset of the bars: B start frames, ascending, the first 0
##   18 offset of the segments: N x (first bar, then for each state, each
##      channel's attenuation in chip volume steps, 255 for silent), in bar
##      order, the first at bar 0
##   20 offset of the states' lowest intensities (S bytes, 0 to 255)
##   22 offset of the routes: (S + 1) x S timings (0 now, 1 next bar,
##      2 next phrase), from each state (row S: from no state) to each
## With no state chosen, every channel plays at full.

const RUNTIME_C := "res://assets/adaptive/cf_adaptive.c"
const MAGIC := "CFA"
const VERSION := 1
const HEADER := 24
const MAX_LAYERS := 8
const NO_LOOP := 0xFFFF
## Channel attenuation meaning "silent".
const OFF := 255
const LEVEL_NAMES: PackedStringArray = ["off", "low", "mid", "full"]
const NOW := 0
const BAR := 1
const PHRASE := 2
## Gain of the "low" and "mid" levels, in decibels.
const LOW_DB := -9.12
const MID_DB := -3.74


## Keeps what the table needs from [param song] (its layers, states and
## transitions) on [param arranged], the song arranged for a console.
static func attach(arranged: Object, song: ChipSong) -> void:
	if arranged == null or song == null:
		return
	arranged.set_meta("adaptive_source", {
		"layers": song.data.get("layers", []).duplicate(true),
		"states": song.data.get("states", []).duplicate(true),
		"transitions": song.data.get("transitions", []).duplicate(true),
	})


## Volume steps that "low" and "mid" take off, for a chip whose volume
## moves [param db_per_step] decibels a step.
static func steps_for(db_per_step: float) -> Array:
	return [int(roundf(-LOW_DB / db_per_step)), int(roundf(-MID_DB / db_per_step))]


## The level (0 to 3) for a state's layer setting: a name or a gain.
static func level_index(value: Variant) -> int:
	if value is String:
		var i := LEVEL_NAMES.find(str(value).to_lower())
		return i if i >= 0 else 3
	var gain := float(value)
	var best := 3
	var best_d := 2.0
	for i in 4:
		var d := absf(float(ChipMusicPlayer.LEVELS[LEVEL_NAMES[i]]) - gain)
		if d < best_d:
			best = i
			best_d = d
	return best


static func _quantize(when: String) -> int:
	match when:
		"now":
			return NOW
		"phrase":
			return PHRASE
	return BAR


## The table for [param arranged] (a [NesSong] or [GbSong], or any song
## with feeds, row_count, loop_start_row, steps_per_bar and frames_before
## or ticks_per_row), as a Dictionary:
## {channels, layers, states, steps, bars, segments, total, loop, routes}.
## [param steps] are the volume steps "low" and "mid" take off.
## [param merge] maps a table channel to more arrangement channels whose
## layers it also carries (such as drums played on another channel's
## volume): {1: [3]}.
static func build(arranged: Object, channels: int, steps: Array, merge := {}) -> Dictionary:
	var source: Dictionary = arranged.get_meta("adaptive_source", {}) if arranged else {}
	var layers: Array = source.get("layers", []).slice(0, MAX_LAYERS)
	var layer_of := {}
	for l in layers.size():
		for c in layers[l].get("channels", []):
			if not layer_of.has(int(c)):
				layer_of[int(c)] = l
	var states: Array = []
	for state in source.get("states", []):
		var levels: Array = []
		var named: Dictionary = state.get("levels", {})
		for layer in layers:
			levels.append(level_index(named.get(str(layer.get("name", "")), "full")))
		states.append({
			"name": str(state.get("name", "")),
			"min": clampi(int(roundf(float(state.get("min_intensity", 0.0)) * 255.0)), 0, 255),
			"levels": levels,
		})
	var routes: Array = []
	var names: Array = states.map(func(s: Dictionary) -> String: return s["name"])
	for from in names + [""]:
		for to in names:
			var rule := _rule_for(source.get("transitions", []), from, to)
			routes.append(_quantize(str(rule.get("when", "beat"))))

	var row_count := int(arranged.get("row_count"))
	var bar_rows := maxi(int(arranged.get("steps_per_bar")) if "steps_per_bar" in arranged else 16, 1)
	var bars: Array = []
	var segments: Array = []
	var row := 0
	while row < row_count:
		var masks: Array = []
		for c in channels:
			var mask := 0
			for chip_channel in [c] + Array(merge.get(c, [])):
				for s in arranged.sources_at(row, int(chip_channel)):
					if layer_of.has(int(s)):
						mask |= 1 << int(layer_of[int(s)])
			masks.append(mask)
		if segments.is_empty() or segments[-1]["masks"] != masks:
			segments.append({"bar": bars.size(), "masks": masks})
		bars.append(_frames_before(arranged, row))
		row += bar_rows
	var total := _frames_before(arranged, row_count)
	var looping: bool = bool(arranged.get("looping")) if "looping" in arranged else true
	var loop := _frames_before(arranged, int(arranged.get("loop_start_row"))) if looping else NO_LOOP
	if total >= NO_LOOP:
		# Too long to count in 16 bits: leave the song without states.
		states = []
	# A segment's size must fit in a byte for the assembly players.
	states = states.slice(0, (255 - 2) / maxi(channels, 1))
	return {
		"channels": channels, "layers": layers.size(), "states": states,
		"steps": steps, "bars": bars, "segments": segments,
		"total": total, "loop": loop, "routes": routes if not states.is_empty() else [],
	}


static func _frames_before(arranged: Object, row: int) -> int:
	if arranged.has_method("frames_before"):
		return int(arranged.frames_before(row))
	return row * int(arranged.get("ticks_per_row"))


static func _rule_for(rules: Array, from_state: String, to_state: String) -> Dictionary:
	var best := {}
	var best_score := -1
	for rule in rules:
		var rule_from := str(rule.get("from", "*")).to_lower()
		var rule_to := str(rule.get("to", "*")).to_lower()
		if rule_from != "*" and rule_from != from_state.to_lower():
			continue
		if rule_to != "*" and rule_to != to_state.to_lower():
			continue
		var score := (2 if rule_to != "*" else 0) + (1 if rule_from != "*" else 0)
		if score > best_score:
			best = rule
			best_score = score
	return best


## The table's bytes (format at the top of this file).
static func bytes(table: Dictionary) -> PackedByteArray:
	var out := PackedByteArray()
	out.append_array(MAGIC.to_ascii_buffer())
	out.append(VERSION)
	var states: Array = table["states"]
	var bars: Array = table["bars"] if not states.is_empty() else [0]
	var segments: Array = table["segments"] if not states.is_empty() else []
	var channels := int(table["channels"])
	var steps: Array = table["steps"]
	out.append(channels)
	out.append(states.size())
	out.append(0)
	out.append(0)
	_u16(out, bars.size())
	_u16(out, segments.size())
	_u16(out, int(table["total"]) if not states.is_empty() else 0)
	_u16(out, int(table["loop"]) if not states.is_empty() else NO_LOOP)
	var at_bars := HEADER
	var at_segments := at_bars + bars.size() * 2
	var at_mins := at_segments + segments.size() * (2 + states.size() * channels)
	var at_routes := at_mins + states.size()
	for offset in [at_bars, at_segments, at_mins, at_routes]:
		_u16(out, offset)
	for frame in bars:
		_u16(out, int(frame))
	for segment in segments:
		_u16(out, int(segment["bar"]))
		for state in states:
			for c in channels:
				out.append(attenuation(int(segment["masks"][c]), state["levels"], steps))
	for state in states:
		out.append(int(state["min"]))
	for route in table["routes"]:
		out.append(int(route))
	return out


## A channel's attenuation for a state: the level of the loudest layer in
## [param mask] (0: none, so full), as chip volume steps.
static func attenuation(mask: int, levels: Array, steps: Array) -> int:
	var level := 3
	if mask != 0:
		level = 0
		for l in levels.size():
			if mask & (1 << l):
				level = maxi(level, int(levels[l]))
	match level:
		0:
			return OFF
		1:
			return clampi(int(steps[0]), 0, 254)
		2:
			return clampi(int(steps[1]), 0, 254)
	return 0


static func _u16(out: PackedByteArray, value: int) -> void:
	out.append(value & 0xFF)
	out.append((value >> 8) & 0xFF)


## The table for [param arranged] as bytes, in one call.
static func table_bytes(arranged: Object, channels: int, db_per_step: float, merge := {}) -> PackedByteArray:
	return bytes(build(arranged, channels, steps_for(db_per_step), merge))


## [param data] as C source: a const array named [param symbol], with the
## state numbers as #defines (prefix [param define_prefix]).
static func c_array(data: PackedByteArray, symbol: String, states: Array = [], define_prefix := "CF_STATE_", keyword := "const unsigned char") -> String:
	var lines := PackedStringArray()
	for i in states.size():
		lines.append("#define %s%s %d" % [define_prefix, c_name(str(states[i])), i])
	lines.append("%s %s[%d] = {" % [keyword, symbol, data.size()])
	var row := PackedStringArray()
	for i in data.size():
		row.append("0x%02X" % data[i])
		if row.size() == 16 or i == data.size() - 1:
			lines.append("\t" + ", ".join(row) + ",")
			row = PackedStringArray()
	lines.append("};")
	return "\n".join(lines) + "\n"


## [param data] as assembler data lines with [param directive] (such as
## ".byte" or "db"), under [param label].
static func asm_bytes(data: PackedByteArray, label: String, directive := ".byte", label_suffix := ":") -> String:
	var lines := PackedStringArray([label + label_suffix])
	var row := PackedStringArray()
	for i in data.size():
		row.append("$%02X" % data[i] if directive == ".byte" else "%d" % data[i])
		if row.size() == 16 or i == data.size() - 1:
			lines.append("\t%s %s" % [directive, ",".join(row)])
			row = PackedStringArray()
	return "\n".join(lines) + "\n"


## The 6502 runtime, for ca65 (assets/adaptive/cf_adaptive_6502.s).
static func runtime_6502() -> String:
	return FileAccess.get_file_as_string("res://assets/adaptive/cf_adaptive_6502.s")


## The portable C runtime (assets/adaptive/cf_adaptive.c).
static func runtime_c() -> String:
	return FileAccess.get_file_as_string(RUNTIME_C)


## A C header naming the states: #define CF_STATE_<NAME> n, plus
## CF_STATE_COUNT.
static func states_h(arranged: Object, comment := "") -> String:
	var lines := PackedStringArray()
	if comment != "":
		lines.append("/* %s */" % comment)
	lines.append_array(["#ifndef CF_SONG_STATES_H", "#define CF_SONG_STATES_H"])
	var names := names_of(arranged)
	for i in names.size():
		lines.append("#define CF_STATE_%s %d" % [c_name(str(names[i])), i])
	lines.append("#define CF_STATE_COUNT %d" % names.size())
	lines.append("#endif")
	return "\n".join(lines) + "\n"


## A state name as a C identifier part: upper case, letters, digits, "_".
static func c_name(state_name: String) -> String:
	var out := ""
	for ch in state_name.to_upper():
		out += ch if (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") else "_"
	return out if out != "" else "STATE"


## The states' names, from the table's source song.
static func names_of(arranged: Object) -> Array:
	var source: Dictionary = arranged.get_meta("adaptive_source", {}) if arranged else {}
	return source.get("states", []).map(func(s: Dictionary) -> String: return str(s.get("name", "")))


## Plays a table the way the exported players do, frame by frame, for
## tests and for drivers written in GDScript (see [PceDriver]).
class Runtime:
	extends RefCounted
	var data: PackedByteArray
	var channels := 0
	var state_count := 0
	## Each channel's attenuation in chip volume steps, or [constant OFF].
	var att: PackedInt32Array = []
	var state := 255
	var pending := 255
	var frame := 0
	var bar := 0
	var segment := 0

	func _init(table: PackedByteArray) -> void:
		data = table
		channels = data[4]
		state_count = data[5]
		att.resize(channels)
		start()

	func _w(at: int) -> int:
		return data[at] | (data[at + 1] << 8)

	func start() -> void:
		frame = 0
		bar = 0
		segment = 0
		state = 255
		pending = 255
		_recompute()

	## The state for an intensity (0 to 255): the one with the highest
	## lowest-intensity at or below it.
	func state_for(intensity: int) -> int:
		var best := 255
		var best_min := 0
		for s in state_count:
			var lowest: int = data[_w(20) + s]
			if lowest <= intensity and (best == 255 or lowest > best_min):
				best = s
				best_min = lowest
		return best

	func _route(s: int) -> int:
		var from := state if state < state_count else state_count
		return data[_w(22) + from * state_count + s]

	func set_state(s: int) -> void:
		if s >= state_count:
			return
		if s == state:
			pending = 255
			return
		if _route(s) == NOW:
			state = s
			pending = 255
			_recompute()
		else:
			pending = s

	func set_intensity(intensity: int) -> void:
		var s := state_for(intensity)
		if s == state:
			pending = 255
		elif s != 255 and s != pending:
			set_state(s)

	func clear_state() -> void:
		state = 255
		pending = 255
		_recompute()

	## Call once a frame, before the frame's chip writes.
	func step() -> void:
		if state_count == 0:
			return
		var changed := false
		if frame >= _w(12):
			if _w(14) == NO_LOOP:
				return
			frame = _w(14)
			bar = 0
			segment = 0
			changed = true
		while bar + 1 < _w(8) and frame >= _w(_w(16) + (bar + 1) * 2):
			bar += 1
		var seg_size := 2 + state_count * channels
		while segment + 1 < _w(10) and bar >= _w(_w(18) + (segment + 1) * seg_size):
			segment += 1
			changed = true
		if pending != 255 and frame == _w(_w(16) + bar * 2):
			if _route(pending) != PHRASE or bar % 4 == 0:
				state = pending
				pending = 255
				changed = true
		if changed:
			_recompute()
		frame += 1

	func _recompute() -> void:
		var at := _w(18) + segment * (2 + state_count * channels) + 2 + state * channels
		for c in channels:
			att[c] = data[at + c] if state < state_count and _w(10) > 0 else 0
