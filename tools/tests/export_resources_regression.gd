extends SceneTree
## Run against the exported EXE using --main-pack and an external audit manifest.
var failures: Array[String] = []

func _initialize() -> void:
	ProjectSettings.set_setting("northern_lab/testing/settings_path", "user://export_resources_%d.json" % OS.get_process_id())
	ProjectSettings.set_setting("northern_lab/testing/controls_path", "user://export_resources_%d.cfg" % OS.get_process_id())
	run.call_deferred()

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok: failures.append(label)

func check_fonts() -> void:
	var journal := load("res://scenes/ui/journal/journal_theme.tres") as Theme
	var clicker := load("res://scenes/ui/clicker/pixel_theme.tres") as Theme
	var fonts := {
		"menu": load("res://scenes/ui/menu_title_font.tres"),
		"HUD": load("res://assets/fonts/hud/body.tres"),
		"HUD heading": load("res://assets/fonts/hud/heading.tres"),
		"journal": journal.default_font if journal else null,
		"journal heading": journal.get_font("font", "JournalHeading") if journal else null,
		"clicker": clicker.default_font if clicker else null,
	}
	var server := TextServerManager.get_primary_interface()
	var letters := "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯабвгдеёжзийклмнопрстуфхцчшщъыьэюя"
	for label in fonts:
		var font := fonts[label] as Font
		if not font or font.get_rids().is_empty():
			check(false, "load font: " + label)
			continue
		var faces := font.get_rids()
		var primary := "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
		var extra := " °%−—–…№«»×→↑↓←•"
		if label == "clicker": extra += letters
		else: primary += letters
		var missing := ""
		for ch in primary:
			if not server.font_has_char(faces[0], ch.unicode_at(0)): missing += ch
		for ch in extra:
			var found := false
			for face in faces:
				if server.font_has_char(face, ch.unicode_at(0)):
					found = true
					break
			if not found: missing += ch
		check(missing.is_empty(), "embedded glyphs %s (%s), missing [%s]" % [label, font.get_font_name(), missing])

func check_loading_plan() -> void:
	const Plan = preload("res://scripts/network/level_load_plan.gd")
	var plan := load(Plan.PLAN_PATH)
	if not plan or plan.get_meta("schema", 0) != Plan.SCHEMA:
		check(false, "packaged loading plan matches the game")
		return
	var chunks: Dictionary = plan.get_meta("chunks", {})
	var signatures: Dictionary = plan.get_meta("signatures", {})
	check(chunks.has(Plan.ROOT_PATH) and chunks.has("res://scenes/levels/snow_exterior.tscn"),
		"loading plan covers the base and snow terrain")
	for path in chunks:
		var scene := load(path) as PackedScene
		check(scene != null and Plan.signature(scene, chunks[path]) == signatures.get(path, ""),
			"loading plan matches exported scene " + path)

func run() -> void:
	check(FileAccess.file_exists("res://project.binary"), "audit runs against the exported package")
	check_fonts()
	check_loading_plan()
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(OS.get_environment("NORTHERNLAB_EXPORT_MANIFEST")))
	if not manifest is Dictionary:
		check(false, "export audit manifest is readable")
		quit(1)
		return
	var missing: Array[String] = []
	for path in manifest.resources:
		if not ResourceLoader.exists(path): missing.append(path)
	check(missing.is_empty(), "all %d reachable resources are packaged: %s" % [manifest.resources.size(), missing])
	var unloadable: Array[String] = []
	for path in manifest.roots:
		if load(path) == null: unloadable.append(path)
	check(unloadable.is_empty(), "all %d export roots load with their dependencies: %s" % [manifest.roots.size(), unloadable])
	# These are loaded by string paths; do not rely solely on the generated manifest.
	for path in ["res://scenes/ui/characters/tactical_a.scn", "res://scenes/ui/characters/tactical_b.scn"]:
		check(ResourceLoader.exists(path) and load(path) is PackedScene, "dynamic character preview is packaged and loads: " + path)
	for path in ["res://assets/models/weapons/pistol.glb", "res://assets/characters/tactical_a/scene.gltf", "res://scenes/tests", "res://tools", "res://blender", "res://assets/models/modular_scifi_megakit/models"]:
		check(not ResourceLoader.exists(path) and not DirAccess.dir_exists_absolute(path), "unused/source content is absent: " + path)
	for path in ["res://network_build.cfg", "res://game_actions_480.vdf", "res://assets/models/item_model_credits.md"]:
		check(FileAccess.file_exists(path), "runtime configuration or attribution is packaged: " + path)
	var expected := OS.get_environment("NORTHERNLAB_EXPECTED_IDENTITY")
	if not expected.is_empty():
		var config := ConfigFile.new()
		check(config.load("res://network_build.cfg") == OK and config.get_value("build", "identity", "") == expected, "embedded multiplayer identity matches the candidate")
		check(ProjectSettings.get_setting("application/config/version") == OS.get_environment("NORTHERNLAB_EXPECTED_VERSION"), "embedded application version matches the candidate")
	print("EXPORT RESOURCES RESULT ", failures)
	quit(0 if failures.is_empty() else 1)
