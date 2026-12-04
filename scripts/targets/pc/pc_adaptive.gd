class_name PcAdaptive
extends RefCounted
## Adaptive states for the DOS exports: the song's state table
## ([ConsoleAdaptive]) for the FM cards, the Tandy and the MIDI modules,
## with assets/adaptive/cf_dos.c, which filters what the game's own player
## sends to the card. (The Gravis Ultrasound's module is handled apart.)

const RUNTIME := "res://assets/adaptive/cf_dos.c"
## The OPL's total level moves 0.75 dB a step.
const OPL_DB := 0.75
## MIDI attenuation is in decibels (cf_dos.c scales controller 7).
const MIDI_DB := 1.0
const MIDI_CHANNELS := 16


## A [ModuleSong] seen as rows of steps for [method ConsoleAdaptive.build]:
## a table channel per MIDI channel, which carries the song channels whose
## parts play on it, and one frame per step.
class MidiView:
	extends RefCounted
	var row_count := 0
	var steps_per_bar := 16
	var loop_start_row := 0
	var looping := true
	var _sources: Array = []

	func _init(mod: ModuleSong) -> void:
		var song := mod.source
		row_count = song.get_length_steps()
		steps_per_bar = song.get_steps_per_beat() * song.get_beats_per_bar()
		looping = bool(song.data["timing"].get("loop", true))
		loop_start_row = song.get_loop_start_step()
		for c in MIDI_CHANNELS:
			_sources.append([])
		for c in mod.parts:
			(_sources[int(mod.parts[c]["midi"])] as Array).append(int(c))
		if mod.has_meta("adaptive_source"):
			set_meta("adaptive_source", mod.get_meta("adaptive_source"))

	func sources_at(_row: int, channel: int) -> Array:
		return _sources[channel]

	func frames_before(row: int) -> int:
		return row


## The table for [param arranged]: an [OplSong], the Tandy's [SmsSong] or a
## [ModuleSong].
static func table_bytes(arranged: Object) -> PackedByteArray:
	if arranged is ModuleSong:
		return ConsoleAdaptive.table_bytes(MidiView.new(arranged), MIDI_CHANNELS, MIDI_DB)
	if arranged is SmsSong:
		return PsgWriter.adaptive_bytes(arranged)
	var opl: OplSong = arranged
	return ConsoleAdaptive.table_bytes(opl, opl.layout.size(), OPL_DB)


## cf_opl_map: for each bank's 22 operator slots, the table channel (the
## index in [member OplSong.layout]) it follows, 255 for none; bit 7 marks
## a modulator (heard only in additive mode), bit 6 a rhythm drum's own
## operator.
static func opl_map(opl: OplSong) -> PackedByteArray:
	var map := PackedByteArray()
	map.resize(44)
	map.fill(255)
	var drum_slots := {"bd": [16, 19], "hh": [17], "sd": [20], "tom": [18], "cym": [21]}
	for i in opl.layout.size():
		var v: Dictionary = opl.layout[i]
		var bank := int(v["bank"]) & 1
		var drum := str(v["drum"])
		if drum == "":
			var mod_off: int = Opl.OP_OFFSET[int(v["ch"])]
			map[bank * 22 + mod_off] = i | 0x80
			map[bank * 22 + mod_off + 3] = i
		elif drum == "bd":
			# The bass drum is a whole two-operator channel.
			map[bank * 22 + 16] = i | 0x80
			map[bank * 22 + 19] = i
		else:
			for slot in drum_slots[drum]:
				map[bank * 22 + int(slot)] = i | 0x40
	return map


## song_adaptive.h: the state numbers, the table as cf_table and, for the
## FM cards, cf_opl_map.
static func header(arranged: Object) -> String:
	var table := table_bytes(arranged)
	var lines: PackedStringArray = [
		"/* %s: adaptive states for cf_adaptive.c and cf_dos.c. */" % str(arranged.title).replace("*/", ""),
		"#define CF_MAX_CHANNELS %d" % maxi(table[4], 1),
		ConsoleAdaptive.states_h(arranged),
		ConsoleAdaptive.c_array(table, "cf_table"),
	]
	if arranged is OplSong:
		var map := opl_map(arranged)
		var rows: PackedStringArray = []
		for bank in 2:
			var cells: PackedStringArray = []
			for slot in 22:
				cells.append(str(map[bank * 22 + slot]))
			rows.append("\t{ %s }" % ", ".join(cells))
		lines.append("const unsigned char cf_opl_map[2][22] = {\n%s\n};" % ",\n".join(rows))
	return "\n".join(lines)


static func runtime() -> String:
	return FileAccess.get_file_as_string(RUNTIME)


## The README section on states.
static func readme(arranged: Object, file_name: String) -> PackedStringArray:
	var names := ConsoleAdaptive.names_of(arranged)
	if names.is_empty():
		return PackedStringArray([
			"", "Adaptive states: this song has none, so song_adaptive.h only holds an",
			"empty table. Add states in the app to switch them in your game.",
		])
	var kind := "opl"
	if arranged is ModuleSong:
		kind = "midi"
	elif arranged is SmsSong:
		kind = "psg"
	var lines: PackedStringArray = [
		"",
		"Adaptive states (set_state and intensity, as in the app):",
		"  song_adaptive.h  The song's states as a table, with a number for each:",
	]
	for i in names.size():
		lines.append("                     %d  CF_STATE_%s" % [i, ConsoleAdaptive.c_name(names[i])])
	lines.append_array([
		"  cf_adaptive.c    The runtime: cf_start, cf_frame, cf_set_state(n),",
		"                   cf_set_intensity(0 to 255), cf_clear_state.",
		"  cf_dos.c         A filter for the bytes your player sends to the card.",
		"",
		"Build them with your player, after defining how it reaches the card:",
		"",
	])
	match kind:
		"opl":
			lines.append_array([
				"    #define CF_OPL",
				"    #define CF_OPL_WRITE(bank, reg, value)  opl_write(bank, reg, value)",
			])
		"psg":
			lines.append_array([
				"    #define CF_PSG",
				"    #define CF_PSG_WRITE(value)  outp(0xC0, value)",
			])
		"midi":
			lines.append_array([
				"    #define CF_MIDI",
				"    #define CF_MIDI_WRITE(channel, value)  midi_cc(channel, 7, value)",
			])
	lines.append_array([
		"    #include \"song_adaptive.h\"",
		"    #include \"cf_adaptive.c\"",
		"    #include \"cf_dos.c\"",
		"",
	])
	match kind:
		"opl":
			lines.append_array([
				"Call cf_start() as %s starts and cf_frame() every 1/70 s of song" % file_name,
				"time (every 10 ticks of the IMF file, every 1000/70 ms of the DRO), before",
				"that frame's writes. Pass each write through the filter,",
				"opl_write(bank, reg, cf_opl_filter(bank, reg, value)), then call",
				"cf_dos_refresh(). It lowers the total level of each channel's operators.",
			])
		"psg":
			lines.append_array([
				"Call cf_start() as %s starts and cf_frame() at each 1/60 s wait" % file_name,
				"(command 0x62), before the next writes. Send each byte through the",
				"filter, outp(0xC0, cf_psg_filter(byte)), then call cf_dos_refresh().",
			])
		"midi":
			lines.append_array([
				"Call cf_start() when %s's music starts (after the SysEx and the" % file_name,
				"beat of silence) and cf_frame() each time the song moves one step (%d" % (MidiWriter.PPQ / maxi((arranged as ModuleSong).source.get_steps_per_beat(), 1)),
				"ticks). Pass the value of each channel volume (controller 7) through",
				"cf_midi_filter(channel, value), then call cf_dos_refresh(), which sends",
				"controller 7 again on channels whose level moved.",
			])
	lines.append_array([
		"Call cf_set_state, cf_set_intensity and cf_clear_state from the game at",
		"any time; a change lands now, on the next bar or the next phrase, as the",
		"song's transitions say, and is a cut (no crossfade).",
	])
	return lines
