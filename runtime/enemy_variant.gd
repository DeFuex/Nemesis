extends Node
## Runtime mutation of one pooled enemy. Cleared when the enemy leaves the tree.

const REFLECT_RADIUS := 2.4
const SEARCH_MAX_NODES := 1024
const SEARCH_MAX_DEPTH := 10
const TOWARD_CAP_DOT := 0.15
const BULLET_GROUPS := ["magic_bullets", "magic_bullet", "bullets", "projectiles", "player_shots"]
const BASE_TINT := Color(0.96, 1.0, 1.04)
const VARIANT_TINT := Color(0.62, 0.38, 0.95)

var cap: Node3D
var hero: Node3D
var definition: Dictionary = {}
var _saved := {}
var _phase := "idle"
var _clock := 0.0
var _ability := ""
var _telegraph := 0.8
var _duration := 1.2
var _recovery := 1.5
var _cooldown := 7.0
var _model: Node3D
var _loaded_model_path := ""
var _sprite_sheet: Sprite3D
var _loaded_sprite_path := ""
var _sheet_frames := 9
var _difficulty_tint := VARIANT_TINT
var _reflected := {}
var _reflected_shots: Array = []

func apply(target: Node3D, player: Node3D, enemy: Dictionary) -> void:
	cap = target
	hero = player
	definition = enemy
	name = "NemesisVariant"
	if not _saved.is_empty():
		_restore()
	_saved = {
		"display_name": cap.get("display_name"),
		"scale": cap.scale,
		"max_health": cap.get("max_health"),
		"health": cap.get("health"),
		"volley_range": cap.get("volley_range"),
		"aim_lead": cap.get("aim_lead"),
		"spore_spread": cap.get("spore_spread"),
		"sprite_visible": _sprite_visible(),
		"presentation_processing": _presentation_processing(),
		"model_visible": _cap_model_visible(),
		"model_scale": _cap_model().scale if _cap_model() else Vector3.ONE,
	}
	var stats: Dictionary = enemy.get("stats", {})
	var mult := float(stats.get("health_multiplier", 1.0))
	if "max_health" in cap:
		cap.max_health = float(_saved.max_health) * mult
		cap.health = cap.max_health
	if enemy.has("name"):
		cap.display_name = str(enemy.name)
	_apply_current_model_difficulty(mult)
	var sword_multiplier := float(stats.get("sword_multiplier", 1.0))
	if sword_multiplier < 0.99:
		cap.set_meta("nemesis_sword_multiplier", sword_multiplier)
		print("Nemesis: sword hits land at x", sword_multiplier, " magic bullets stay full")
	for ability in enemy.get("abilities", []):
		if typeof(ability) != TYPE_DICTIONARY:
			continue
		_ability = str(ability.get("id", ""))
		if _ability == "cap_reflect":
			_telegraph = float(ability.get("telegraph_duration", 0.8))
			_duration = float(ability.get("duration", 1.2))
			_recovery = float(ability.get("recovery", 1.5))
			_cooldown = float(ability.get("cooldown", 7.0))
			_phase = "telegraph"
			_clock = 0.0
		elif _ability == "offset_volley":
			if "aim_lead" in cap:
				cap.aim_lead = float(ability.get("aim_lead", 0.9))
			if "spore_spread" in cap and cap.spore_spread is Vector2:
				cap.spore_spread = cap.spore_spread * 1.35
	var appearance: Dictionary = enemy.get("appearance", {})
	_try_load_sprites(str(appearance.get("generated_sprites", "")))
	print("Nemesis: variant applied ", str(enemy.get("name", "variant")), " health x", mult)

func _apply_current_model_difficulty(health_multiplier: float) -> void:
	var word := "steady"
	if health_multiplier < 0.98:
		word = "easiest"
	elif health_multiplier > 1.02:
		word = "harder"
	_tint(BASE_TINT)
	print("Nemesis: existing enemy visual kept, difficulty ", word, " health x", health_multiplier)

func _physics_process(delta: float) -> void:
	if not is_instance_valid(cap) or cap.get("is_dead") == true:
		return
	_update_generated_sprite_frame()
	if _ability != "cap_reflect":
		return
	_hit_hero_with_reflected_shots()
	_clock += delta
	match _phase:
		"telegraph":
			_tint(Color(0.95, 0.75, 1.0))
			if _clock >= _telegraph:
				_phase = "window"
				_clock = 0.0
		"window":
			_tint(Color(0.45, 0.2, 1.0))
			_reflect_nearby()
			if _clock >= _duration:
				_phase = "recovery"
				_clock = 0.0
				if "volley_range" in cap:
					cap.volley_range = 0.2
		"recovery":
			_tint(Color(0.85, 0.7, 0.35))
			if _clock >= _recovery:
				if "volley_range" in cap:
					cap.volley_range = _saved.get("volley_range", 11.0)
				_phase = "cooldown"
				_clock = 0.0
		"cooldown":
			_tint(VARIANT_TINT)
			if _clock >= _cooldown:
				_phase = "telegraph"
				_clock = 0.0

func _hit_hero_with_reflected_shots() -> void:
	if not is_instance_valid(hero):
		return
	for index in range(_reflected_shots.size() - 1, -1, -1):
		var bullet = _reflected_shots[index]
		if not is_instance_valid(bullet) or bullet.get("_active") != true:
			_reflected_shots.remove_at(index)
			continue
		if bullet.global_position.distance_to(hero.global_position + Vector3.UP * 0.8) > 0.9:
			continue
		if hero.has_method("take_damage"):
			hero.take_damage(float(bullet.get("damage")))
		if bullet.has_method("return_to_pool"):
			bullet.return_to_pool()
		_reflected_shots.remove_at(index)

func _reflect_nearby() -> void:
	if not is_instance_valid(hero) or not is_instance_valid(cap):
		return
	_prune_reflected()
	for node in _bullet_candidates():
		_try_reflect(node)

func _bullet_candidates() -> Array:
	var tree := get_tree()
	if tree == null:
		return []
	for group_name in BULLET_GROUPS:
		if tree.get_node_count_in_group(group_name) > 0:
			return _nearby_from_list(tree.get_nodes_in_group(group_name))
	var found: Array = []
	var seen := {}
	# Pooled shots are usually parented to root or current_scene. Collect those
	# first so a later bounded walk cannot miss them if the node budget runs out.
	_collect_direct_near(tree.root, found)
	if tree.current_scene != null and tree.current_scene != tree.root:
		_collect_direct_near(tree.current_scene, found)
	var visited := 0
	if tree.current_scene != null:
		visited = _walk_for_bullets(tree.current_scene, 0, visited, found, seen)
	if visited < SEARCH_MAX_NODES:
		_walk_for_bullets(tree.root, 0, visited, found, seen)
	return found

func _collect_direct_near(parent: Node, found: Array) -> void:
	if parent == null:
		return
	for child in parent.get_children():
		if _is_near_cap(child) and not found.has(child):
			found.append(child)

func _nearby_from_list(nodes: Array) -> Array:
	var found: Array = []
	for node in nodes:
		if _is_near_cap(node):
			found.append(node)
	return found

func _walk_for_bullets(node: Node, depth: int, visited: int, found: Array, seen: Dictionary) -> int:
	if node == null or visited >= SEARCH_MAX_NODES or depth > SEARCH_MAX_DEPTH:
		return visited
	var id := node.get_instance_id()
	if seen.has(id):
		return visited
	seen[id] = true
	visited += 1
	if _is_near_cap(node) and not found.has(node):
		found.append(node)
	if depth >= SEARCH_MAX_DEPTH or not _may_contain_bullets(node):
		return visited
	for child in node.get_children():
		visited = _walk_for_bullets(child, depth + 1, visited, found, seen)
		if visited >= SEARCH_MAX_NODES:
			break
	return visited

func _may_contain_bullets(node: Node) -> bool:
	return not (
		node is MeshInstance3D
		or node is CollisionShape3D
		or node is GPUParticles3D
		or node is CPUParticles3D
		or node is AnimationPlayer
		or node is Skeleton3D
		or node is Sprite3D
	)

func _is_near_cap(node: Node) -> bool:
	if not (node is Node3D) or not is_instance_valid(cap):
		return false
	return (node as Node3D).global_position.distance_to(cap.global_position) <= REFLECT_RADIUS

func _try_reflect(node: Node) -> void:
	if not (node is Area3D) or node.get("_active") != true:
		return
	if node.get("_is_returning") == true:
		return
	if not _is_player_shot(node):
		return
	var bullet := node as Node3D
	if not _is_near_cap(bullet):
		return
	if not _moving_toward_cap(bullet):
		return
	if _already_reflected(bullet):
		return
	var toward := hero.global_position - bullet.global_position
	toward.y = 0.0
	if toward.length() < 0.05:
		return
	bullet.direction = toward.normalized()
	if "_distance_traveled" in bullet:
		bullet._distance_traveled = 0.0
	_mark_reflected(bullet)
	if not _reflected_shots.has(bullet):
		_reflected_shots.append(bullet)

func _is_player_shot(node: Node) -> bool:
	for group_name in BULLET_GROUPS:
		if node.is_in_group(group_name):
			return true
	var pool_name := str(node.get_meta("_pool_name", "")).to_lower()
	if "bullet" in pool_name or "projectile" in pool_name:
		return true
	var text := str(node.name).to_lower()
	var script: Script = node.get_script()
	if script:
		text += " " + str(script.resource_path).to_lower()
	return "bullet" in text or "projectile" in text or "player_shot" in text

func _moving_toward_cap(bullet: Node3D) -> bool:
	var heading: Vector3 = bullet.get("direction") if bullet.get("direction") is Vector3 else Vector3.ZERO
	if heading.length_squared() < 0.0001:
		return false
	var aim := cap.global_position + Vector3.UP * 0.85
	var to_cap := aim - bullet.global_position
	if to_cap.length_squared() < 0.0001:
		return false
	return heading.normalized().dot(to_cap.normalized()) >= TOWARD_CAP_DOT

func _shot_key(bullet: Node) -> String:
	var generation := 0
	if "_activation_generation" in bullet:
		generation = int(bullet.get("_activation_generation"))
	elif bullet.has_meta("_pool_borrow_generation"):
		generation = int(bullet.get_meta("_pool_borrow_generation"))
	return "%d:%d" % [bullet.get_instance_id(), generation]

func _already_reflected(bullet: Node) -> bool:
	return _reflected.has(_shot_key(bullet))

func _mark_reflected(bullet: Node) -> void:
	_reflected[_shot_key(bullet)] = true

func _prune_reflected() -> void:
	if _reflected.size() < 24:
		return
	var stale: Array = []
	for key in _reflected.keys():
		var parts := str(key).split(":")
		if parts.is_empty():
			stale.append(key)
			continue
		var obj := instance_from_id(int(parts[0]))
		if obj == null or not is_instance_valid(obj) or obj.get("_active") != true:
			stale.append(key)
	for key in stale:
		_reflected.erase(key)

func _tint(color: Color) -> void:
	if not is_instance_valid(cap):
		return
	var presentation = cap.get("_sprite_presentation")
	if presentation != null and "sprite_tint" in presentation:
		presentation.sprite_tint = color
		var material = presentation.get("_material")
		if material is ShaderMaterial:
			material.set_shader_parameter("tint", color)

func load_generated_model(path: String) -> void:
	_try_load_model(path)
	_show_generated_visuals()

func load_generated_sprites(path: String) -> void:
	_try_load_sprites(path)
	_show_generated_visuals()

func _try_load_model(path: String) -> void:
	if path.is_empty() or not is_instance_valid(cap):
		return
	if is_instance_valid(_model) and _loaded_model_path == path:
		_show_generated_visuals()
		return
	if not FileAccess.file_exists(path):
		print("Nemesis: generated model missing ", path)
		return
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	if document.append_from_file(path, state) != OK:
		push_warning("Nemesis could not read " + path)
		print("Nemesis: generated model failed to read ", path)
		return
	var generated := document.generate_scene(state) as Node3D
	if generated == null:
		print("Nemesis: generated model produced no scene ", path)
		return
	_clear_generated_model()
	_model = generated
	_model.name = "NemesisGeneratedModel"
	_loaded_model_path = path
	cap.add_child(_model)
	print("Nemesis: loaded generated model ", path)
	_show_generated_visuals()

func _try_load_sprites(path: String) -> void:
	if path.is_empty() or not is_instance_valid(cap):
		return
	if is_instance_valid(_sprite_sheet) and _loaded_sprite_path == path:
		_show_generated_visuals()
		return
	if not FileAccess.file_exists(path):
		print("Nemesis: sprite sheet missing ", path)
		return
	var image := Image.new()
	if image.load(path) != OK:
		print("Nemesis: sprite sheet failed to read ", path)
		return
	var texture := ImageTexture.create_from_image(image)
	if not is_instance_valid(_sprite_sheet):
		_sprite_sheet = Sprite3D.new()
		_sprite_sheet.name = "NemesisGeneratedSprites"
		_sprite_sheet.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		_sprite_sheet.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		_sprite_sheet.shaded = false
		_sprite_sheet.centered = true
		cap.add_child(_sprite_sheet)
	_sprite_sheet.texture = texture
	_sprite_sheet.hframes = 3
	_sprite_sheet.vframes = 3
	_sprite_sheet.frame = 8
	_sprite_sheet.modulate = Color.WHITE
	_stand_sheet_on_ground(image)
	_loaded_sprite_path = path
	print("Nemesis: loaded sprite sheet ", path, " size=", image.get_width(), "x", image.get_height())
	_show_generated_visuals()

func _stand_sheet_on_ground(image: Image) -> void:
	var frame_w := image.get_width() / 3
	var frame_h := image.get_height() / 3
	var origin := Vector2i(frame_w * 2, frame_h * 2)
	var min_x := frame_w
	var max_x := 0
	var min_y := frame_h
	var max_y := 0
	var found := false
	for y in frame_h:
		for x in frame_w:
			if image.get_pixel(origin.x + x, origin.y + y).a <= 0.08:
				continue
			found = true
			min_x = mini(min_x, x)
			max_x = maxi(max_x, x)
			min_y = mini(min_y, y)
			max_y = maxi(max_y, y)
	if not found:
		_sprite_sheet.pixel_size = 0.012
		_sprite_sheet.position = Vector3(0, 1.1, 0)
		return
	var opaque_h := maxi(1, max_y - min_y + 1)
	var pixel := 2.4 / float(opaque_h)
	_sprite_sheet.pixel_size = pixel
	var foot := (float(max_y) + 0.5 - float(frame_h) * 0.5) * pixel
	var center_x := (float(min_x + max_x) * 0.5) - float(frame_w) * 0.5
	_sprite_sheet.position = Vector3(-center_x * pixel, foot + 0.05, 0)
	print("Nemesis: sprite sheet stood on the ground, pixel ", pixel, " height ", float(opaque_h) * pixel)

func _show_generated_visuals() -> void:
	var model := _cap_model()
	if is_instance_valid(_sprite_sheet) and not _loaded_sprite_path.is_empty():
		_set_sprite_presentation_hidden(true)
		if model:
			model.visible = false
		if is_instance_valid(_model):
			_model.visible = false
		_sprite_sheet.visible = true
		print("Nemesis: LIVE sprite sheet in use ", _loaded_sprite_path)
		return
	_set_sprite_presentation_hidden(false)
	if is_instance_valid(_model):
		_model.visible = false
	print("Nemesis: live visual is the existing enemy sprite sheet")

func _show_generated_model() -> void:
	_show_generated_visuals()

func _clear_generated_model() -> void:
	var stale: Array = []
	if is_instance_valid(_model):
		stale.append(_model)
	if is_instance_valid(cap):
		for child in cap.get_children():
			if str(child.name).begins_with("NemesisGeneratedModel") and not stale.has(child):
				stale.append(child)
	for node in stale:
		_discard_generated_model(node)
	_model = null
	_loaded_model_path = ""

func _update_generated_sprite_frame() -> void:
	if not is_instance_valid(_sprite_sheet) or not is_instance_valid(cap) or not is_instance_valid(hero):
		return
	var offset := hero.global_position - cap.global_position
	var angle := atan2(offset.x, offset.z)
	var frame := int(round(angle / TAU * 8.0)) % 8
	if frame < 0:
		frame += 8
	_sprite_sheet.frame = frame

func _clear_generated_sprites() -> void:
	if is_instance_valid(_sprite_sheet):
		_sprite_sheet.queue_free()
	_sprite_sheet = null
	_loaded_sprite_path = ""

func _discard_generated_model(node: Node) -> void:
	if not is_instance_valid(node) or node.is_queued_for_deletion():
		return
	node.name = "NemesisGeneratedModelFreeing"
	if node is Node3D:
		(node as Node3D).visible = false
	node.queue_free()

func _exit_tree() -> void:
	_restore()

func _restore() -> void:
	if not is_instance_valid(cap) or _saved.is_empty():
		return
	if _saved.has("display_name"):
		cap.display_name = _saved.display_name
	cap.scale = _saved.get("scale", Vector3.ONE)
	var model := _cap_model()
	if model and _saved.has("model_scale"):
		model.scale = _saved.model_scale
	if "max_health" in cap and _saved.has("max_health"):
		cap.max_health = _saved.max_health
		if "health" in cap:
			cap.health = minf(float(cap.health), float(cap.max_health))
	if "volley_range" in cap:
		cap.volley_range = _saved.get("volley_range", cap.volley_range)
	if "aim_lead" in cap:
		cap.aim_lead = _saved.get("aim_lead", cap.aim_lead)
	if "spore_spread" in cap and _saved.has("spore_spread"):
		cap.spore_spread = _saved.spore_spread
	if cap.has_meta("nemesis_sword_multiplier"):
		cap.remove_meta("nemesis_sword_multiplier")
	_tint(BASE_TINT)
	_clear_generated_model()
	_clear_generated_sprites()
	model = _cap_model()
	if model:
		model.visible = bool(_saved.get("model_visible", true))
	_set_sprite_presentation_hidden(false)
	_saved.clear()
	_reflected.clear()

func _presentation() -> Node:
	if not is_instance_valid(cap):
		return null
	var presentation = cap.get("_sprite_presentation")
	return presentation if presentation is Node else null

func _sprite_node() -> Node3D:
	var presentation := _presentation()
	if presentation != null:
		var sprite = presentation.get("sprite")
		if sprite is Node3D:
			return sprite
	if is_instance_valid(cap):
		return cap.get_node_or_null("Sprite3D") as Node3D
	return null

func _cap_model() -> Node3D:
	if not is_instance_valid(cap):
		return null
	var named := cap.get_node_or_null("SporecapModel") as Node3D
	if named:
		return named
	for child in cap.get_children():
		if child is Node3D and str(child.name).to_lower().ends_with("model"):
			return child
	return null

func _sprite_visible() -> bool:
	var sprite := _sprite_node()
	if sprite:
		return sprite.visible
	return true

func _presentation_processing() -> bool:
	var presentation := _presentation()
	return presentation.is_processing() if presentation else true

func _cap_model_visible() -> bool:
	var model := _cap_model()
	return model.visible if model else true

func _set_sprite_presentation_hidden(hidden: bool) -> void:
	var presentation := _presentation()
	var sprite := _sprite_node()
	if hidden:
		if presentation:
			if presentation.has_method("_set_displayed"):
				presentation.call("_set_displayed", false)
			presentation.set_process(false)
		if sprite:
			sprite.visible = false
		return
	if presentation:
		presentation.set_process(bool(_saved.get("presentation_processing", true)))
	if sprite:
		sprite.visible = bool(_saved.get("sprite_visible", true))
