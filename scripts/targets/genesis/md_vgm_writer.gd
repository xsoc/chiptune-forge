class_name MdVgmWriter
extends RefCounted
## Writes Mega Drive songs as VGM files, the format SGDK's rescomp converts
## to XGM music (and that VGM players, Furnace and DefleMask open).
##
## [MdPlayer] writes the chips' registers once per frame; recording those
## writes with a stand-in for [MdSound] gives the VGM commands: 0x52 and
## 0x53 for the YM2612's two register banks, 0x50 for the SN76489, and a
## 1/60 s wait (0x62) after each frame. XGM's converter works on exactly
## this frame-by-frame form.

const CMD_PSG := 0x50
const CMD_YM_PORT0 := 0x52
const CMD_YM_PORT1 := 0x53
const CMD_WAIT_FRAME := 0x62
const CMD_END := 0x66
const SAMPLES_PER_FRAME := 735


## A chip stand-in that keeps the commands written to it.
class Recorder:
	extends RefCounted

	var bytes := PackedByteArray()
	var channel_gain := PackedFloat32Array([1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0])

	func fm_write(port: int, reg: int, value: int) -> void:
		bytes.append(CMD_YM_PORT1 if port else CMD_YM_PORT0)
		bytes.append(reg & 0xFF)
		bytes.append(value & 0xFF)

	func psg_write(value: int) -> void:
		bytes.append(CMD_PSG)
		bytes.append(value & 0xFF)

	func reset() -> void:
		pass


## Plays [param song] once through and returns {frames: one PackedByteArray
## of VGM commands per frame, loop_frame: the frame the loop starts on, or
## -1}. At the loop point every register is written again, so the loop
## sounds the same however the song ended. Frame 0 also holds the setup
## writes made before the first note.
static func record(song: MdSong, channel_mask := 0x3FF) -> Dictionary:
	var rec := Recorder.new()
	var player := MdPlayer.new(song, rec)
	player.channel_mask = channel_mask
	# The constructor already wrote the setup with every channel; start again
	# with the mask in place.
	rec.bytes = PackedByteArray()
	player.start(0)
	var setup := rec.bytes
	var total := song.frames_before(song.row_count)
	var loop_frame := song.frames_before(song.loop_start_row) if song.looping else -1
	var frames: Array[PackedByteArray] = []
	for f in total:
		rec.bytes = PackedByteArray()
		if f == 0:
			rec.bytes.append_array(setup)
		if f == loop_frame and f > 0:
			player.invalidate()
		player.tick()
		frames.append(rec.bytes)
	return {"frames": frames, "loop_frame": loop_frame}


## The song's adaptive state table: the players' levels move 2 dB a step.
static func adaptive_bytes(song: MdSong) -> PackedByteArray:
	return ConsoleAdaptive.table_bytes(song, MdSong.CHANNEL_COUNT, 2.0)


## Like [method record], with every channel at its level in state
## [param state] (255: as arranged) as the song plays. A looping song keeps
## only its loop, which loops whole, so the game can start it when the
## song it replaces reaches its loop end.
static func record_state(song: MdSong, state: int) -> Dictionary:
	var runtime := ConsoleAdaptive.Runtime.new(adaptive_bytes(song))
	if state < runtime.state_count:
		runtime.state = state
		runtime._recompute()
	var rec := Recorder.new()
	var player := MdPlayer.new(song, rec)
	rec.bytes = PackedByteArray()
	player.adaptive_att = runtime.att
	player.start(0)
	var setup := rec.bytes
	var total := song.frames_before(song.row_count)
	var loop_frame := song.frames_before(song.loop_start_row) if song.looping else -1
	var frames: Array[PackedByteArray] = []
	for f in total:
		rec.bytes = PackedByteArray()
		if f == maxi(loop_frame, 0):
			rec.bytes.append_array(setup)
		if f == loop_frame and f > 0:
			player.invalidate()
		runtime.step()
		player.adaptive_att = runtime.att
		player.tick()
		if f >= loop_frame:
			frames.append(rec.bytes)
	return {"frames": frames, "loop_frame": 0 if song.looping else -1}


## Name suffixes of the state copies: the song as arranged ("arranged",
## state 255), then each state's name, lower case.
static func state_suffixes(song: MdSong) -> PackedStringArray:
	var out: PackedStringArray = ["arranged"]
	for state_name in ConsoleAdaptive.names_of(song).slice(0, adaptive_bytes(song)[5]):
		out.append(ConsoleAdaptive.c_name(state_name).to_lower())
	return out


## The README section on states, for the files [param base]_<suffix>.vgm.
static func states_readme(base: String, song: MdSong) -> String:
	var suffixes := state_suffixes(song)
	if suffixes.size() == 1:
		return "\nAdaptive states: this song has none, so it plays as arranged.\n"
	var lines: PackedStringArray = [
		"",
		"Adaptive states (set_state and intensity, as in the app):",
		"XGM plays a whole song and has no volume per channel, so each state has a",
		"copy of the song's %s, with its channels turned down or off as the state" % ("loop" if song.looping else "whole length"),
		"says, and %s_arranged.vgm is the song as arranged:" % base,
	]
	for i in suffixes.size():
		lines.append("  %s_%s.vgm%s" % [base, suffixes[i], "" if i == 0 else "  CF_STATE_%s" % suffixes[i].to_upper()])
	lines.append_array([
		"Add them to resources.res and put song_states.h and cf_module.c in inc/",
		"(not src/: main.c includes cf_module.c, and SGDK builds each file in src/).",
		"Call cf_set_state(n), cf_set_intensity(0 to 255) or cf_clear_state() at",
		"any time; main.c's cf_md_frame(), once a frame, lets the song play to its",
		"loop end (XGM_setLoopNumber(0)), then starts the state's copy, which",
		"loops. In main.c, C picks the next state and B the song as arranged.",
	])
	return "\n".join(lines) + "\n"


## song_states.h for cf_module.c: the state numbers and their lowest
## intensities.
static func states_header(song: MdSong) -> String:
	var data := adaptive_bytes(song)
	var count: int = data[5]
	var names := ConsoleAdaptive.names_of(song)
	var mins_at := data.decode_u16(20)
	var lines: PackedStringArray = [
		"/* %s: adaptive states for cf_module.c. */" % song.title.replace("*/", ""),
		"#ifndef CF_SONG_STATES_H",
		"#define CF_SONG_STATES_H",
	]
	var mins: PackedStringArray = []
	for s in count:
		lines.append("#define CF_STATE_%s %d" % [ConsoleAdaptive.c_name(names[s]), s])
		mins.append(str(data[mins_at + s]))
	lines.append_array([
		"#define CF_STATE_COUNT %d" % count,
		"/* Not used on the Mega Drive: a whole copy of the song per state. */",
		"#define CF_BLOCK_ORDERS 1",
		"static const unsigned char cf_state_min[%d] = { %s };" % [maxi(count, 1), ", ".join(mins) if count > 0 else "0"],
		"#endif",
	])
	return "\n".join(lines) + "\n"


## A VGM 1.60 file of recorded frames, NTSC.
static func vgm_bytes(recorded: Dictionary, title := "", credit := "") -> PackedByteArray:
	var frames: Array = recorded["frames"]
	var loop_frame := int(recorded["loop_frame"])
	var data := PackedByteArray()
	var loop_offset := -1
	for f in frames.size():
		if f == loop_frame:
			loop_offset = data.size()
		data.append_array(frames[f])
		data.append(CMD_WAIT_FRAME)
	data.append(CMD_END)
	var header := PackedByteArray()
	header.resize(0x100)
	header.fill(0)
	header.encode_u32(0x00, 0x206D6756)
	header.encode_u32(0x08, 0x160)
	header.encode_u32(0x0C, int(SmsPsg.CLOCK))
	header.encode_u32(0x18, frames.size() * SAMPLES_PER_FRAME)
	if loop_offset >= 0:
		header.encode_u32(0x1C, 0x100 + loop_offset - 0x1C)
		header.encode_u32(0x20, (frames.size() - loop_frame) * SAMPLES_PER_FRAME)
	header.encode_u32(0x24, 60)
	header.encode_u16(0x28, 0x0009)
	header[0x2A] = 16
	header.encode_u32(0x2C, int(Ym2612.CLOCK))
	header.encode_u32(0x34, 0x100 - 0x34)
	header.append_array(data)
	var gd3 := gd3_tag(title, credit)
	if not gd3.is_empty():
		header.encode_u32(0x14, header.size() - 0x14)
		header.append_array(gd3)
	header.encode_u32(0x04, header.size() - 4)
	return header


## A GD3 tag (VGM's metadata block) with the track title, the system and a
## note, in UTF-16.
static func gd3_tag(title: String, note: String) -> PackedByteArray:
	if title == "" and note == "":
		return PackedByteArray()
	var strings := [title, "", "", "", "Sega Mega Drive / Genesis", "", "", "", "Chiptune Forge", "", "", note]
	var body := PackedByteArray()
	for s: String in strings:
		body.append_array(s.to_utf16_buffer())
		body.append_array(PackedByteArray([0, 0]))
	var out := PackedByteArray()
	out.resize(12)
	out.encode_u32(0, 0x20336447)
	out.encode_u32(4, 0x100)
	out.encode_u32(8, body.size())
	out.append_array(body)
	return out


## The SGDK resource line for a song.
static func res_line(symbol: String, file: String) -> String:
	return "XGM %s \"%s\"" % [symbol, file]


## How to use the exported music, for the README inside the zip.
static func readme(base: String) -> String:
	var sym := PsgWriter.symbol(base)
	return "\n".join([
		"%s.vgm: music for the Mega Drive / Genesis, for SGDK" % base,
		"",
		"SGDK (https://github.com/Stephane-D/SGDK, MIT licence) converts VGM files to",
		"its XGM driver's format when it builds your game. The music uses FM 1 to 5",
		"and the PSG; FM 6 is left free for XGM's sampled sound effects.",
		"",
		"Files:",
		"  %s.vgm        The song (YM2612 + SN76489, NTSC, with its loop point)." % base,
		"  resources.res  The resource line for rescomp.",
		"  main.c         A minimal SGDK program that plays it.",
		"",
		"To try it, make an SGDK project with res/ and src/ folders, put %s.vgm and" % base,
		"resources.res in res/ and main.c in src/, and build as usual, for example:",
		"",
		"  docker run --rm -v \"$PWD\":/src ghcr.io/stephane-d/sgdk",
		"",
		"In your own game:",
		"",
		"  #include <genesis.h>",
		"  #include \"resources.h\"",
		"",
		"  XGM_startPlay(%s);      /* loops from the loop point */" % sym,
		"  XGM_stopPlay();",
		"",
		"%s.vgm also opens in VGM players, Furnace and DefleMask." % base,
		"",
		"Timing is NTSC (60 frames a second). On a PAL console XGM can keep the",
		"speed: call XGM_setForceDelayDMA or see SGDK's XGM documentation.",
	]) + "\n"


## A minimal SGDK program that shows the title and plays the song.
## With [param states] (from [method state_symbols]), it switches between
## the state copies: C for the next state, B for the song as arranged.
static func main_c(symbol: String, title: String, states: PackedStringArray = []) -> String:
	var shown := title.replace("\\", "/").replace("\"", "'").left(36)
	var lines: PackedStringArray = [
		"/* Plays %s with SGDK's XGM driver. Made with Chiptune Forge. */" % symbol,
		"#include <genesis.h>",
		"#include \"resources.h\"",
		"",
	]
	if not states.is_empty():
		lines.append_array([
			"/* The song's states: a copy of the song's loop for each (see README.txt). */",
			"#include \"song_states.h\"",
			"#include \"cf_module.c\"",
			"",
			"static const u8 *const cf_songs[] = { %s };" % ", ".join(states),
			"static u8 cf_playing = CF_NONE;",
			"static u8 cf_waiting = FALSE;",
			"",
			"/* Once a frame: when the state has changed, lets the song play to its",
			"   loop end, then starts the new state's copy, which loops. */",
			"static void cf_md_frame(void)",
			"{",
			"    if (cf_state == cf_playing)",
			"    {",
			"        if (cf_waiting)",
			"        {",
			"            XGM_setLoopNumber(-1);",
			"            cf_waiting = FALSE;",
			"        }",
			"        return;",
			"    }",
			"    if (!cf_waiting)",
			"    {",
			"        XGM_setLoopNumber(0);",
			"        cf_waiting = TRUE;",
			"    }",
			"    else if (!XGM_isPlaying())",
			"    {",
			"        XGM_startPlay(cf_songs[cf_state == CF_NONE ? 0 : cf_state + 1]);",
			"        XGM_setLoopNumber(-1);",
			"        cf_playing = cf_state;",
			"        cf_waiting = FALSE;",
			"    }",
			"}",
			"",
		])
	lines.append_array([
		"int main(bool hardReset)",
		"{",
		"    (void) hardReset;",
		"    VDP_drawText(\"%s\", 2, 2);" % shown,
		"    VDP_drawText(\"Made with Chiptune Forge\", 2, 4);",
		"    XGM_startPlay(%s);" % symbol,
	])
	if not states.is_empty():
		lines.append_array([
			"    u8 demo_state = 0;",
			"    u16 pad_last = 0;",
		])
	lines.append_array([
		"    while (TRUE)",
		"    {",
	])
	if not states.is_empty():
		lines.append_array([
			"        u16 pad = JOY_readJoypad(JOY_1);",
			"        if ((pad & ~pad_last & BUTTON_C) && CF_STATE_COUNT > 0)",
			"        {",
			"            cf_set_state(demo_state);",
			"            demo_state = (demo_state + 1) % (CF_STATE_COUNT > 0 ? CF_STATE_COUNT : 1);",
			"        }",
			"        if (pad & ~pad_last & BUTTON_B)",
			"            cf_clear_state();",
			"        pad_last = pad;",
			"        cf_md_frame();",
		])
	lines.append_array([
		"        SYS_doVBlankProcess();",
		"    }",
		"    return 0;",
		"}",
	])
	return "\n".join(lines) + "\n"
