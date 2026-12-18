extends Node
## Loads the rest of Nemesis from this folder. Destination Empire compiles these
## scripts at runtime, so they must not depend on res://addons/nemesis.

const ROOT := "/Users/thecurlydev/Documents/Games/Nemesis/runtime"

func boot(host: Node) -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var bridge_script := _load_script(ROOT + "/games/destination_empire/bridge.gd")
	if bridge_script == null:
		push_error("Nemesis bridge failed to load")
		return
	var bridge: Node = bridge_script.new()
	bridge.name = "NemesisBridge"
	bridge.process_mode = Node.PROCESS_MODE_ALWAYS
	host.add_child(bridge)
	if bridge.has_method("setup"):
		bridge.setup(ROOT)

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
