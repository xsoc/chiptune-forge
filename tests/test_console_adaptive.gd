extends "res://tests/test_case.gd"
## Adaptive states in the console players (ConsoleAdaptive and the players
## that read its table).


func _song() -> ChipSong:
	var s := SongSettings.new()
	s.vibes.assign(["happy"])
	s.style = "platformer"
	s.seed_text = "42"
	return SongGenerator.generate(s)


func test_levels_and_steps() -> void:
	check_eq(ConsoleAdaptive.level_index("off"), 0, "off")
	check_eq(ConsoleAdaptive.level_index("Mid"), 2, "names ignore case")
	check_eq(ConsoleAdaptive.level_index(0.4), 1, "a gain picks the nearest level")
	check_eq(ConsoleAdaptive.level_index(1.0), 3, "full")
	check_eq(ConsoleAdaptive.steps_for(2.0), [5, 2], "2 dB steps: low -9 dB, mid -4 dB")
	check_eq(ConsoleAdaptive.c_name("Boss fight!"), "BOSS_FIGHT_", "state names as C identifiers")


func test_table_follows_feeds_and_states() -> void:
	var song := _song()
	var pce: PceSong = ExportJob.arrange("pce", song)
	var table := ConsoleAdaptive.build(pce, 6, [5, 2])
	check_eq(table["states"].size(), song.data["states"].size(), "every state")
	check_eq(table["bars"][0], 0, "the first bar starts the song")
	check_eq(table["total"], pce.total_frames(), "the song's length in frames")
	check(not table["segments"].is_empty(), "segments of channel layers")
	var data := ConsoleAdaptive.bytes(table)
	check_eq(data.slice(0, 3).get_string_from_ascii(), "CFA", "magic")
	var rt := ConsoleAdaptive.Runtime.new(data)
	check_eq(rt.state_count, table["states"].size(), "states read back")
	# Find the state named Tension, where the lead is off.
	var names := ConsoleAdaptive.names_of(pce)
	var tension := names.find("Tension")
	check(tension >= 0, "Tension is a state")
	check_eq(rt.state_for(0), 0, "intensity 0 picks the first state")
	check_eq(rt.state_for(255), names.size() - 1, "full intensity picks the last")
	rt.set_state(tension)
	check_eq(rt.state, 255, "a bar rule waits for the bar")
	var lead_channel := -1
	for c in 6:
		for s in pce.sources_at(pce.row_count / 2, c):
			if str(song.data["layers"][0]["name"]) == "Lead" and song.data["layers"][0]["channels"].has(int(s)):
				lead_channel = c
	check(lead_channel >= 0, "some channel plays the lead mid-song")
	var mid_frame := pce.frames_before(pce.row_count / 2)
	for f in mid_frame:
		rt.step()
	check_eq(rt.state, tension, "the state landed")
	check_eq(rt.att[lead_channel], ConsoleAdaptive.OFF, "Tension turns the lead off")
	rt.clear_state()
	check_eq(rt.att[lead_channel], 0, "clearing plays the song as arranged")


func test_pce_driver_turns_channels_down() -> void:
	var song := _song()
	var pce: PceSong = ExportJob.arrange("pce", song)
	var data := PceWriter.song_bytes(pce)
	var plain := PceDriver.new(PcePsg.new(44100.0), data)
	var adaptive := PceDriver.new(PcePsg.new(44100.0), data)
	adaptive.adaptive = ConsoleAdaptive.Runtime.new(PceWriter.adaptive_bytes(pce))
	plain.start()
	adaptive.start()
	var tension := ConsoleAdaptive.names_of(pce).find("Tension")
	adaptive.adaptive.set_state(tension)
	var quieter := 0
	var louder := 0
	for f in pce.total_frames():
		plain.frame()
		adaptive.frame()
		for c in 6:
			var a := int(plain.psg.channel_state(c)["control"]) & 0x1F
			var b := int(adaptive.psg.channel_state(c)["control"]) & 0x1F
			if b < a:
				quieter += 1
			elif b > a:
				louder += 1
	check(quieter > 0, "Tension turns some channels down (%d channel-frames)" % quieter)
	check_eq(louder, 0, "and never turns one up")


func test_state_header_and_runtime_source() -> void:
	var pce: PceSong = ExportJob.arrange("pce", _song())
	var header := ConsoleAdaptive.states_h(pce)
	check(header.contains("#define CF_STATE_COMBAT 2"), "state numbers")
	check(header.contains("#define CF_STATE_COUNT 4"), "state count")
	check(ConsoleAdaptive.runtime_c().contains("void cf_set_intensity"), "the C runtime ships")
	var main := PceWriter.main_c("t", 0, true)
	check(main.contains("#define PCE_ADAPTIVE") and main.contains("cf_set_state"), "main.c tries the states")
	check(PceWriter.player_c().contains("cf_att[pce_c]"), "the player applies the levels")
	var job := ExportJob.for_target_song("pce", _song(), {"wav": false})
	job.run()
	for name in ["pce/adaptive.bin", "pce/song_states.h", "pce/cf_adaptive.c"]:
		check(job.files.has(name), "the export has " + name)


func test_ay_and_sid_tables_fold_the_drums_into_voice_two() -> void:
	var song := _song()
	for target in ["msx", "c64"]:
		var arranged: Object = ExportJob.arrange(target, song)
		var data := AyWriter.adaptive_bytes(arranged) if target == "msx" else SidWriter.adaptive_bytes(arranged)
		var rt := ConsoleAdaptive.Runtime.new(data)
		check_eq(rt.channels, 3, "%s: three voices" % target)
		check_eq(rt.state_count, 4, "%s: every state" % target)
	var sid: SidSong = ExportJob.arrange("c64", song)
	var psid := SidWriter.psid_bytes(sid)
	var body := psid.slice(0x7C + 2)
	var at := body.decode_u16(SidWriter.STATES_POINTER) - SidWriter.LOAD_ADDRESS
	check_eq(body.slice(at, at + 3).get_string_from_ascii(), "CFA", "the PSID points the player at its state table")
	var job := ExportJob.for_target_song("msx", song, {"wav": false})
	job.run()
	for name in ["msx/adaptive.bin", "msx/cf_adaptive_z80.asm"]:
		check(job.files.has(name), "the MSX export has " + name)
	check(job.files["msx/msx_main.asm"].get_string_from_utf8().contains("call cf_init"), "the example starts the states")
	job = ExportJob.for_target_song("c64", song, {"wav": false})
	job.run()
	for name in ["c64/adaptive.bin", "c64/cf_adaptive_6502.s"]:
		check(job.files.has(name), "the C64 export has " + name)


func test_game_boy_nes_and_master_system_exports() -> void:
	var song := _song()
	var gb: GbSong = ExportJob.arrange("gameboy", song)
	var gb_rt := ConsoleAdaptive.Runtime.new(GbCWriter.adaptive_bytes(gb))
	check_eq(gb_rt.state_count, 4, "Game Boy: every state")
	var tension := ConsoleAdaptive.names_of(gb).find("Tension")
	gb_rt.set_state(tension)
	for f in gb.row_count / 2 * gb.ticks_per_row:
		gb_rt.step()
	for c in 4:
		check(gb_rt.att[c] == 0 or gb_rt.att[c] == ConsoleAdaptive.OFF, "Game Boy channels are only on or off")
	var project := GbCWriter.song_project(gb, "song_t", "t", "")
	check(project.has("src/song_adaptive.h") and project.has("src/cf_adaptive.c"), "the Game Boy project has the table and runtime")
	var main: String = project["src/main.c"].get_string_from_utf8()
	check(main.contains("add_TIM(music_tick)") and main.contains("hUGE_mute_channel"), "main.c mutes through hUGEDriver")

	var nes: NesSong = ExportJob.arrange("nes", song)
	var files := FamiStudioAsmWriter.song_project(nes, "t", "")
	var main_s: String = files["main.s"].get_string_from_utf8()
	check(main_s.contains("FAMISTUDIO_CFG_USER_MIX") and main_s.contains("famistudio_user_mix:"), "the NES project hooks the engine")
	check(files["song_adaptive.s"].get_string_from_utf8().contains("cf_song_states:"), "the NES table")
	check(FileAccess.get_file_as_string("res://assets/nes/famistudio/famistudio_ca65.s").contains("jsr famistudio_user_mix"), "the engine calls the hook")

	var job := ExportJob.for_target_song("sms", song, {"wav": false})
	job.run()
	var names: PackedStringArray = job.files.keys()
	check(names.has("sms/cf_sms.c") and names.has("sms/cf_adaptive.c"), "the Master System export has the glue")
	check(job.files["sms/cf_sms.c"].get_string_from_utf8().contains("PSGSetMusicVolumeChannelsAttenuation"), "through PSGlib's attenuation")


func test_dos_cards_get_tables_and_filters() -> void:
	var song := _song()
	var opl: OplSong = ExportJob.arrange("pc", song, {"card": "adlib"})
	var map := PcAdaptive.opl_map(opl)
	for i in opl.layout.size():
		var v: Dictionary = opl.layout[i]
		if str(v["drum"]) == "":
			var car: int = Opl.OP_OFFSET[int(v["ch"])] + 3
			check_eq(map[int(v["bank"]) * 22 + car], i, "%s's carrier follows its channel" % v["name"])
			check_eq(map[int(v["bank"]) * 22 + car - 3], i | 0x80, "%s's modulator, in additive mode" % v["name"])
	var rt := ConsoleAdaptive.Runtime.new(PcAdaptive.table_bytes(opl))
	check_eq(rt.channels, opl.layout.size(), "a table channel per FM voice")
	check_eq(rt.state_count, song.data["states"].size(), "every state")
	var mod: ModuleSong = ExportJob.arrange("pc", song, {"card": "gm"})
	var midi := ConsoleAdaptive.Runtime.new(PcAdaptive.table_bytes(mod))
	check_eq(midi.channels, 16, "a table channel per MIDI channel")
	for card in ["adlib", "tandy", "mt32"]:
		var arranged: Object = ExportJob.arrange("pc", song, {"card": card})
		var job := ExportJob.for_pc_song(arranged, {"wav": false, "prefix": "s"})
		job.run()
		for name in ["pc/song_adaptive.h", "pc/cf_adaptive.c", "pc/cf_dos.c"]:
			check(job.files.has(name), "%s: %s" % [card, name])
		var readme: String = job.files["pc/README.txt"].get_string_from_utf8()
		check(readme.contains("cf_dos_refresh"), "%s: the README says how to use the filter" % card)


func test_module_blocks_per_state() -> void:
	var song := _song()
	var gba: GbaSong = ExportJob.arrange("gba", song)
	var lay := GbaWriter.states_layout(gba)
	var n := int(lay["block_orders"])
	var count := int(lay["states"])
	check_eq(count, song.data["states"].size(), "a block for every state")
	check_eq((lay["orders"] as Array).size(), n * (count + 1) + (0 if gba.looping else 1), "blocks of the same length")
	var plain := ItWriter.pattern_layout(gba)
	check_eq(n, (plain["orders"] as Array).size(), "a block has the module's orders")
	# Block 0 is the song as arranged.
	var patterns: Array = lay["patterns"]
	for i in n:
		check_eq(var_to_str(_without_jumps(patterns[lay["orders"][i]])), var_to_str(_without_jumps(plain["patterns"][plain["orders"][i]])), "order %d as arranged" % i)
	# Each block jumps back to its own loop.
	for b in count + 1:
		var last: Array = patterns[lay["orders"][(b + 1) * n - 1]]
		var cell: Dictionary = last[-1][SnesSong.SFX_CHANNEL]
		check_eq(int(cell["param"]), b * n + int(plain["loop_order"]), "block %d loops to itself" % b)
	# A state with a layer off silences the channels carrying only it.
	var tab: Dictionary = lay["table"]
	var quiet := 0
	for s in count:
		var rows := ItStates.state_rows(gba, tab, s)
		for r in rows.size():
			for c in ItStates.CHANNELS:
				var cell = rows[r][c]
				if cell != null and int(cell["volume"]) == 0:
					quiet += 1
	check(quiet > 0, "some state turns a channel off")
	var header := ItStates.header(gba, lay)
	check(header.contains("#define CF_BLOCK_ORDERS %d" % n), "the header says how long a block is")
	check(ItStates.runtime().contains("cf_order"), "the runtime")
	var job := ExportJob.for_gba_song(gba, {"wav": false, "prefix": "s"})
	job.run()
	for name in ["gba/song_states.h", "gba/cf_module.c", "gba/audio/s.it"]:
		check(job.files.has(name), "GBA export: " + name)
	check(job.files["gba/main.c"].get_string_from_utf8().contains("mmPosition(order)"), "the example moves between blocks")
	var gus: GusSong = ExportJob.arrange("pc", song, {"card": "gus"})
	var gus_job := ExportJob.for_pc_song(gus, {"wav": false, "prefix": "s"})
	gus_job.run()
	check(gus_job.files.has("pc/song_states.h") and gus_job.files.has("pc/cf_module.c"), "GUS export: states")
	check(gus_job.files["pc/README.txt"].get_string_from_utf8().contains("cf_order"), "GUS README says how to switch")


func _without_jumps(rows: Array) -> Array:
	var out: Array = []
	for row in rows:
		var copy: Array = (row as Array).duplicate(true)
		copy[SnesSong.SFX_CHANNEL] = null
		out.append(copy)
	return out


func test_snes_blocks_fit_audio_ram() -> void:
	var song := _song()
	var snes: SnesSong = ExportJob.arrange("snes", song)
	var lay := ItWriter.states_layout(snes)
	check(int(lay["states"]) > 0, "some states fit")
	check((lay["patterns"] as Array).size() <= ItWriter.MAX_PATTERNS, "within SNESMod's patterns")
	check(ItStates.pattern_bytes(lay) <= int(snes.ram_use()["free"]) - snes.sfx_reserve, "within the audio RAM left after the sound effects' share")
	# The soundbank may span ROM banks; audio RAM is the tighter limit.
	check(SnesSong.RAM_LIMIT + 1024 <= ItWriter.BANK_BYTES * ItWriter.SOUNDBANK_BANKS, "audio RAM's worth fits the soundbank's ROM banks")
	var job := ExportJob.for_snes_song(snes, {"wav": false, "prefix": "s"})
	job.run()
	check(job.files.has("snes/states/song_states.h") and job.files.has("snes/states/cf_module.c"), "the state calls")
	check(job.files["snes/main.c"].get_string_from_utf8().contains("spcPlay(order)"), "the example moves between blocks")
	check(job.files["snes/main.c"].get_string_from_utf8().contains("spcSetBank(&SOUNDBANK_START)"), "the example finds a split soundbank")
	check(job.files["snes/Makefile"].get_string_from_utf8().contains("SOUNDBANK__0"), "the Makefile names a split soundbank's start")
func test_mega_drive_state_copies() -> void:
	var song := _song()
	var md: MdSong = ExportJob.arrange("genesis", song)
	var suffixes := MdVgmWriter.state_suffixes(md)
	check_eq(suffixes.size(), song.data["states"].size() + 1, "a copy as arranged and one per state")
	var full := MdVgmWriter.record(md)
	var arranged := MdVgmWriter.record_state(md, 255)
	var loop := int(full["loop_frame"])
	check_eq((arranged["frames"] as Array).size(), (full["frames"] as Array).size() - loop, "the copy holds the loop")
	check_eq(int(arranged["loop_frame"]), 0, "and loops whole")
	# Some state writes quieter levels than the song as arranged.
	var differs := false
	for s in suffixes.size() - 1:
		var copy := MdVgmWriter.record_state(md, s)
		if var_to_str(copy["frames"]) != var_to_str(arranged["frames"]):
			differs = true
	check(differs, "the states change what the chips are sent")
	var job := ExportJob.for_md_song(md, {"wav": false, "prefix": "s"})
	job.run()
	for suffix in suffixes:
		check(job.files.has("genesis/s_%s.vgm" % suffix), "the export has s_%s.vgm" % suffix)
	check(job.files.has("genesis/song_states.h") and job.files.has("genesis/cf_module.c"), "the state calls")
	var main: String = job.files["genesis/main.c"].get_string_from_utf8()
	check(main.contains("cf_md_frame()") and main.contains("s_arranged"), "main.c switches between the copies")
	check(job.files["genesis/resources.res"].get_string_from_utf8().contains("s_arranged.vgm"), "the copies are resources")


func test_snes_sound_effect_ram_is_configurable() -> void:
	var song := _song()
	var roomy: SnesSong = ExportJob.arrange("snes", song, {"sfx_ram_kb": 0})
	var tight: SnesSong = ExportJob.arrange("snes", song, {"sfx_ram_kb": 24})
	check_eq(roomy.sfx_reserve, 0, "0 KB kept")
	check_eq(tight.sfx_reserve, 24 * 1024, "24 KB kept")
	var unknown: SnesSong = ExportJob.arrange("snes", song, {"sfx_ram_kb": 5})
	check_eq(unknown.sfx_reserve, SnesSong.DEFAULT_SFX_RESERVE_KB * 1024, "a size that isn't a choice falls back to the default")
	var many := int(ItWriter.states_layout(roomy)["states"])
	var few := int(ItWriter.states_layout(tight)["states"])
	check(many >= few, "keeping less audio RAM never fits fewer states")
	for snes: SnesSong in [roomy, tight]:
		var lay := ItWriter.states_layout(snes)
		if int(lay["states"]) > 0:
			check(ItStates.pattern_bytes(lay) <= int(snes.ram_use()["free"]) - snes.sfx_reserve, "the blocks leave the RAM kept")
	var report := "\n".join(TargetReport.lines("snes", true, song, tight, {}))
	check(report.contains("24 KB of audio RAM kept"), "the report says how much is kept")
	var job := ExportJob.for_snes_song(roomy, {"wav": false, "prefix": "s"})
	job.run()
	if many > 0:
		check(job.files["snes/README.txt"].get_string_from_utf8().contains("at least 0 KB free"), "the README says how much is kept")


func test_snes_sound_effect_ram_in_project() -> void:
	var song := _song()
	var text := ProjectFile.for_song(song, SongSettings.new(), "snes", {"sfx_ram_kb": 12})
	var project := ProjectFile.parse(text)
	check_eq(int(project["gameboy"].get("sfx_ram_kb", -1)), 12, "the project keeps the SNES's sound effect RAM")
	check(not ProjectFile.for_song(song, SongSettings.new(), "nes", {"sfx_ram_kb": 12}).contains("sfx_ram_kb"), "only SNES projects keep it")
