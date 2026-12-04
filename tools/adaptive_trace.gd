extends SceneTree
## Writes adaptive state tables with a script of calls and the trace
## ConsoleAdaptive.Runtime plays from them, for CI to compare with the C
## runtime (tools/adaptive_check.c) and the console players:
##   godot --headless --path . -s tools/adaptive_trace.gd -- out_dir
## For each target: out_dir/<target>.bin, <target>_script.txt and
## <target>_trace.txt (one line a frame: frame, state, each channel's
## attenuation), and <target>_frames.txt (the frame count).

const SONG := ["happy", "platformer", "42"]
## The calls (tools/adaptive_script.txt), as [frame, kind, value]: state
## changes by number and by intensity, a clear, and enough frames to pass
## the loop. The emulator checks of our players use the same file.
const SCRIPT_PATH := "res://tools/adaptive_script.txt"


static func script_calls() -> Array:
	var calls: Array = []
	for line in FileAccess.get_file_as_string(SCRIPT_PATH).split("\n", false):
		var parts := line.split(" ", false)
		if parts.size() >= 2:
			calls.append([int(parts[0]), parts[1], int(parts[2]) if parts.size() > 2 else 0])
	return calls


static func tables() -> Dictionary:
	return {
		"pce": func(a: Object) -> PackedByteArray: return PceWriter.adaptive_bytes(a),
		"msx": func(a: Object) -> PackedByteArray: return AyWriter.adaptive_bytes(a),
		"c64": func(a: Object) -> PackedByteArray: return SidWriter.adaptive_bytes(a),
		"gameboy": func(a: Object) -> PackedByteArray: return GbCWriter.adaptive_bytes(a),
		"nes": func(a: Object) -> PackedByteArray: return FamiStudioAsmWriter.adaptive_bytes(a),
		"sms": func(a: Object) -> PackedByteArray: return PsgWriter.adaptive_bytes(a),
		# DOS cards: "pc_" and the card.
		"pc_adlib": func(a: Object) -> PackedByteArray: return PcAdaptive.table_bytes(a),
		"pc_sb16": func(a: Object) -> PackedByteArray: return PcAdaptive.table_bytes(a),
		"pc_tandy": func(a: Object) -> PackedByteArray: return PcAdaptive.table_bytes(a),
		"pc_mt32": func(a: Object) -> PackedByteArray: return PcAdaptive.table_bytes(a),
	}


func _initialize() -> void:
	var out := OS.get_cmdline_user_args()[0]
	DirAccess.make_dir_recursive_absolute(out)
	var s := SongSettings.new()
	s.vibes.assign([SONG[0]])
	s.style = SONG[1]
	s.seed_text = SONG[2]
	var song := SongGenerator.generate(s)
	var all := tables()
	var SCRIPT := script_calls()
	for target in all:
		var arranged: Object = ExportJob.arrange("pc", song, {"card": target.substr(3)}) if target.begins_with("pc_") else ExportJob.arrange(target, song)
		var data: PackedByteArray = all[target].call(arranged)
		var runtime := ConsoleAdaptive.Runtime.new(data)
		var frames := runtime._w(12) + 1200
		var lines := PackedStringArray()
		var next := 0
		for frame in frames:
			while next < SCRIPT.size() and int(SCRIPT[next][0]) == frame:
				match str(SCRIPT[next][1]):
					"state":
						runtime.set_state(int(SCRIPT[next][2]))
					"intensity":
						runtime.set_intensity(int(SCRIPT[next][2]))
					_:
						runtime.clear_state()
				next += 1
			runtime.step()
			var parts := PackedStringArray([str(frame), str(runtime.state)])
			for c in runtime.channels:
				parts.append(str(runtime.att[c]))
			lines.append(" ".join(parts))
		var script := PackedStringArray()
		for call in SCRIPT:
			script.append("%d %s%s" % [call[0], call[1], "" if call[1] == "clear" else " %d" % call[2]])
		_write(out.path_join(target + ".bin"), data)
		_write(out.path_join(target + "_script.txt"), ("\n".join(script) + "\n").to_utf8_buffer())
		_write(out.path_join(target + "_trace.txt"), ("\n".join(lines) + "\n").to_utf8_buffer())
		_write(out.path_join(target + "_frames.txt"), str(frames).to_utf8_buffer())
		if target.begins_with("pc_"):
			# For tools/dos_filter_check.c.
			_write(out.path_join(target + ".h"), PcAdaptive.header(arranged).to_utf8_buffer())
		print("%s: %d bytes, %d states, %d frames traced" % [target, data.size(), runtime.state_count, frames])
	quit()


func _write(path: String, data: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()
