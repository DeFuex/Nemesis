extends Node
## Loads the rest of Nemesis from this folder. The host game compiles these
## scripts at runtime, so they must not depend on a path inside that game.

var root_dir := ""

func boot(host: Node, runtime_root: String = "") -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	root_dir = runtime_root if not runtime_root.is_empty() else _discover_root()
	if root_dir.is_empty():
		push_error("Nemesis runtime folder was not found")
		return
	var bridge_script := _load_script(root_dir.path_join("bridge.gd"))
	if bridge_script == null:
		push_error("Nemesis bridge failed to load")
		return
	var bridge: Node = bridge_script.new()
	bridge.name = "NemesisBridge"
	bridge.process_mode = Node.PROCESS_MODE_ALWAYS
	host.add_child(bridge)
	if bridge.has_method("setup"):
		bridge.setup(root_dir)

func _discover_root() -> String:
	var env := OS.get_environment("NEMESIS_ROOT").strip_edges()
	if not env.is_empty():
		return env.path_join("runtime") if not env.ends_with("runtime") else env
	var project := ProjectSettings.globalize_path("res://").rstrip("/")
	var sibling := project.get_base_dir().path_join("Nemesis/runtime")
	if DirAccess.dir_exists_absolute(sibling):
		return sibling
	return ""

func _load_script(path: String) -> GDScript:
	if not FileAccess.file_exists(path):
		push_error("Nemesis script missing: " + path)
		return null
	var script := GDScript.new()
	script.source_code = FileAccess.get_file_as_string(path)
	var err := script.reload()
	if err != OK:
		push_error("Nemesis script failed to compile: %s (%s)" % [path, error_string(err)])
		return null
	return script
