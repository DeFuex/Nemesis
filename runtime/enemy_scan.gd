extends RefCounted
## Finds enemies without a game-specific path.
## A .glb or .tscn is not an enemy by itself. Recognition uses a group, a
## metadata flag, or a keyword in the node name, scene path, or script path.

const GROUPS := ["nemesis_enemy", "enemies", "enemy", "combat_enemies", "Enemy"]
const KEYWORDS := ["enemy", "enemies", "mob", "mobs", "foe", "foes", "monster", "monsters", "hostile"]
const EXCLUDE := ["player", "hero", "warning", "vfx", "impact", "decorative", "projectile", "bullet", "pickup"]
const ASSET_EXTENSIONS := ["glb", "gltf", "tscn", "scn", "blend", "fbx", "obj"]

static func is_enemy(node: Node, hero: Node = null) -> bool:
	if node == null or not is_instance_valid(node) or node == hero:
		return false
	if not (node is Node3D):
		return false
	if _excluded(node):
		return false
	if not _looks_like_combatant(node):
		return false
	if node.has_meta("nemesis_enemy") and bool(node.get_meta("nemesis_enemy")):
		return true
	for group_name in GROUPS:
		if node.is_in_group(group_name):
			return true
	return _has_keyword(_identity_text(node))

static func collect(root: Node, hero: Node = null) -> Array:
	var found: Array = []
	if root == null:
		return found
	_walk(root, hero, found)
	return found

static func archetype_of(node: Node) -> String:
	if node == null:
		return "enemy"
	var scene_path := str(node.scene_file_path)
	if not scene_path.is_empty():
		return scene_path.get_file().get_basename().to_lower()
	var script: Script = node.get_script()
	if script and not str(script.resource_path).is_empty():
		return str(script.resource_path).get_file().get_basename().to_lower()
	return str(node.name).to_lower()

static func scan_assets(project_root: String, limit: int = 200) -> Array:
	var found: Array = []
	if project_root.is_empty():
		return found
	_scan_dir(project_root, found, limit)
	return found

static func _walk(node: Node, hero: Node, found: Array) -> void:
	if is_enemy(node, hero):
		found.append(node)
	for child in node.get_children():
		_walk(child, hero, found)

static func _looks_like_combatant(node: Node) -> bool:
	if "health" in node or "max_health" in node:
		return true
	for group_name in GROUPS:
		if node.is_in_group(group_name):
			return true
	return node.has_meta("nemesis_enemy")

static func _excluded(node: Node) -> bool:
	if node.is_in_group("player") or node.is_in_group("hero"):
		return true
	var text := _identity_text(node)
	for word in EXCLUDE:
		if word in text:
			return true
	return false

static func _identity_text(node: Node) -> String:
	var parts: PackedStringArray = [str(node.name)]
	if not str(node.scene_file_path).is_empty():
		parts.append(str(node.scene_file_path))
	var script: Script = node.get_script()
	if script and not str(script.resource_path).is_empty():
		parts.append(str(script.resource_path))
	return " ".join(parts).to_lower()

static func _has_keyword(text: String) -> bool:
	for word in KEYWORDS:
		if word in text:
			return true
	return false

static func _scan_dir(path: String, found: Array, limit: int) -> void:
	if found.size() >= limit:
		return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with("."):
			entry = dir.get_next()
			continue
		var child := path.path_join(entry)
		if dir.current_is_dir():
			if entry in ["node_modules", ".git", ".godot"]:
				entry = dir.get_next()
				continue
			_scan_dir(child, found, limit)
		else:
			var ext := entry.get_extension().to_lower()
			if ext in ASSET_EXTENSIONS and _asset_looks_like_enemy(child):
				found.append(child)
		if found.size() >= limit:
			break
		entry = dir.get_next()
	dir.list_dir_end()

static func _asset_looks_like_enemy(path: String) -> bool:
	var text := path.to_lower()
	for word in EXCLUDE:
		if word in text:
			return false
	return _has_keyword(text)
