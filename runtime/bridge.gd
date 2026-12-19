extends Node
## Watches a fight, asks the local service for a design, and stamps the next
## recognized enemy. Gameplay stays playable if the service is down.

const SERVICE := "http://127.0.0.1:8787"
const MESHY_KEYS_URL := "https://www.meshy.ai/developers/keys"
var root_dir := ""
var scan_script: GDScript
var variant_script: GDScript
var arena: Node
var director: Node
var hero: Node3D
var meter: Node
var pending: Dictionary = {}
var last_response: Dictionary = {}
var shots := 0
var sword_hits := 0
var _sword_bound := false
var _shots_at_design := 0
var _sword_at_design := 0
var dashes := 0
var dash_right := 0
var damage := 0.0
var last_health := -1.0
var encounter_index := 0
var requesting := false
var health_busy := false
var asset_busy := false
var http: HTTPRequest
var health_http: HTTPRequest
var asset_http: HTTPRequest
var panel: CanvasLayer
var label: Label
var panel_visible := true
var startup: CanvasLayer
var startup_label: Label
var asset_status := ""
var applied_variant: Node
var applied_variants: Array = []
var polling_asset := ""
var queued_asset: Dictionary = {}
var asset_poll_waiting := false
var _health_retry := 0.0
var _damage_at_design := 0.0

func setup(runtime_root: String) -> void:
	root_dir = runtime_root
	process_mode = Node.PROCESS_MODE_ALWAYS
	scan_script = _load_script(runtime_root.path_join("enemy_scan.gd"))
	variant_script = _load_script(runtime_root.path_join("enemy_variant.gd"))
	http = HTTPRequest.new()
	http.process_mode = Node.PROCESS_MODE_ALWAYS
	http.timeout = 25.0
	add_child(http)
	http.request_completed.connect(_on_design)
	health_http = HTTPRequest.new()
	health_http.process_mode = Node.PROCESS_MODE_ALWAYS
	health_http.timeout = 4.0
	add_child(health_http)
	health_http.request_completed.connect(_on_health)
	asset_http = HTTPRequest.new()
	asset_http.process_mode = Node.PROCESS_MODE_ALWAYS
	asset_http.timeout = 8.0
	add_child(asset_http)
	asset_http.request_completed.connect(_on_asset)
	_build_panel()
	_build_startup()
	get_tree().node_added.connect(_on_node_added)
	_check_health.call_deferred()

func _process(_delta: float) -> void:
	if arena == null or not is_instance_valid(arena):
		_bind_arena()
	if is_instance_valid(hero):
		_sample_hero()
		_bind_sword()
	_refresh_panel()
	if startup and startup.visible:
		_health_retry += _delta
		if _health_retry >= 2.0:
			_health_retry = 0.0
			_check_health()

func _unhandled_input(event: InputEvent) -> void:
	if startup and startup.visible and event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_ENTER or event.physical_keycode == KEY_KP_ENTER or event.physical_keycode == KEY_SPACE or event.physical_keycode == KEY_ESCAPE:
			_finish_startup()
			get_viewport().set_input_as_handled()
			return
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F8:
		panel_visible = not panel_visible
		if panel:
			panel.visible = panel_visible

func _bind_arena() -> void:
	var found := get_tree().get_first_node_in_group("nemesis_arena")
	if found == null:
		return
	arena = found
	director = arena.get("director")
	hero = arena.get("hero")
	meter = arena.get("intensity")
	if director and director.has_signal("group_spawned") and not director.group_spawned.is_connected(_on_group_spawned):
		director.group_spawned.connect(_on_group_spawned)
	if director and director.has_signal("group_spawned"):
		for group in director.groups:
			if group.has_signal("encounter_completed") and not group.encounter_completed.is_connected(_on_encounter_completed):
				group.encounter_completed.connect(_on_encounter_completed)

func _on_group_spawned(group: Node, _plan: Dictionary) -> void:
	encounter_index += 1
	if group.has_signal("encounter_completed") and not group.encounter_completed.is_connected(_on_encounter_completed):
		group.encounter_completed.connect(_on_encounter_completed)
	if pending.is_empty() or variant_script == null:
		return
	if not group.has_method("get_live_members"):
		return
	var adapted := 0
	for enemy in group.get_live_members():
		if not _is_enemy(enemy):
			continue
		var variant: Node = enemy.get_node_or_null("NemesisVariant")
		if variant == null:
			variant = variant_script.new() as Node
			enemy.add_child(variant)
		variant.apply(enemy, hero, pending)
		applied_variant = variant
		if not applied_variants.has(variant):
			applied_variants.append(variant)
		adapted += 1
	if adapted > 0:
		last_response["applied"] = pending.get("name", "variant")
		print("Nemesis: difficulty adapted enemy loaded ", str(pending.get("name", "variant")), " on ", adapted, " enemies")
		_announce_adapted(pending)
		pending = {}

func _on_encounter_completed(_group: Node) -> void:
	if requesting or _http_in_flight(http):
		return
	var summary := _summary()
	pending = _difficulty_enemy(summary)
	_attach_asset(pending)
	print("Nemesis: next wave prepared as ", str(pending.get("name", "")), " health x", pending.get("stats", {}).get("health_multiplier", 1.0), " sword x", pending.get("stats", {}).get("sword_multiplier", 1.0))
	_damage_at_design = damage
	_shots_at_design = shots
	_sword_at_design = sword_hits
	requesting = true
	last_response = {"stage": "designing", "summary": summary}
	var err := http.request(SERVICE + "/v1/designs", ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify(summary))
	if err != OK:
		requesting = false
		_use_local_mock(summary, "service unreachable")

func _on_design(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	requesting = false
	var summary: Dictionary = last_response.get("summary", _summary())
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_use_local_mock(summary, "service unavailable")
		return
	var parsed = JSON.parse_string(body.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY or parsed.get("ok") != true:
		_use_local_mock(summary, "invalid service response")
		return
	last_response = parsed
	var enemy = parsed.get("enemy")
	print("Nemesis: design source=", str(parsed.get("source", "")), " enemy=", str(enemy.get("name", "") if typeof(enemy) == TYPE_DICTIONARY else "none"))
	if typeof(enemy) == TYPE_DICTIONARY and _valid(enemy):
		var prepared: Dictionary = pending if not pending.is_empty() else _difficulty_enemy(summary)
		var stats: Dictionary = prepared.get("stats", {})
		var merged: Dictionary = enemy.duplicate(true)
		var merged_stats: Dictionary = merged.get("stats", {})
		merged_stats["health_multiplier"] = float(stats.get("health_multiplier", 1.0))
		merged_stats["sword_multiplier"] = float(stats.get("sword_multiplier", 1.0))
		merged["stats"] = merged_stats
		merged["name"] = str(prepared.get("name", merged.get("name", "Adapted enemy")))
		merged["id"] = str(enemy.get("id", prepared.get("id", "adapted_enemy")))
		merged["archetype"] = str(prepared.get("archetype", enemy.get("archetype", "enemy")))
		if float(merged_stats["sword_multiplier"]) < 0.99:
			merged["abilities"] = prepared.get("abilities", [])
		pending = merged
		_attach_asset(pending)
		_request_asset(pending)
	else:
		if pending.is_empty():
			pending = _difficulty_enemy(summary)
		_attach_asset(pending)
		_request_asset(pending)

func _showcase_enemy() -> Dictionary:
	return {
		"schema_version": 1,
		"id": "showcase_enemy",
		"name": "Easier enemy",
		"archetype": _current_archetype(),
		"showcase": true,
		"design": {
			"observation": "The opening wave is the easy showcase.",
			"objective": "Let the player learn the enemy.",
			"counterplay": "Step out of the orange circles, then shoot the cap.",
		},
		"stats": {"health_multiplier": 0.75},
		"abilities": [{"id": "cap_reflect", "telegraph_duration": 0.8, "duration": 1.2, "recovery": 1.5, "cooldown": 9.0}],
		"appearance": {"palette": "violet", "scale": 1.0},
	}

func _difficulty_enemy(summary: Dictionary) -> Dictionary:
	var player: Dictionary = summary.get("player", {})
	var health_ratio := float(player.get("health_ratio", 1.0))
	var fight_damage := float(player.get("fight_damage", player.get("damage_received", 0.0)))
	var ranged := float(player.get("ranged_ratio", 0.0))
	var melee := float(player.get("melee_ratio", 0.0))
	var struggling := health_ratio < 0.55 or fight_damage >= 18.0
	var winning := health_ratio >= 0.8 and fight_damage <= 8.0
	var multiplier := 1.0
	var tone := "steady"
	if struggling:
		multiplier = 0.78
		tone = "easier"
	elif winning:
		multiplier = 1.22
		tone = "harder"
	var sword_multiplier := 1.0
	var reflect := false
	if melee >= 0.55:
		sword_multiplier = 0.75 if struggling else 0.55
	elif ranged >= 0.55:
		reflect = true
	var archetype := _current_archetype()
	var name := "Adapted enemy"
	var observation := "The last fight mixed attacks, so this enemy only changes health."
	var objective := "Keep the same attack pattern."
	var counterplay := "Either weapon still works."
	if sword_multiplier < 0.99:
		name = "Melee-resistant enemy"
		observation = "The player leaned on the sword, so sword hits land lighter. Magic bullets stay full."
		objective = "Make the sword a slow answer without taking the blaster away."
		counterplay = "Use magic bullets, or accept that the sword takes more swings."
	elif reflect:
		name = "Reflecting enemy"
		observation = "The player leaned on magic bullets, so the cap turns shots back for a short glow."
		objective = "Punish spraying the blaster, and leave the sword at full damage."
		counterplay = "Stop shooting while the cap glows, then hit it with the sword during the recovery."
	var cooldown := 11.0 if struggling else 7.0
	var ability: Array = [{"id": "cap_reflect", "telegraph_duration": 0.8, "duration": 1.0, "recovery": 1.6, "cooldown": cooldown}] if reflect else [{"id": "offset_volley", "aim_lead": 0.9, "cooldown": 6.0}]
	return {
		"schema_version": 1,
		"id": tone + "_" + archetype,
		"name": name,
		"archetype": archetype,
		"design": {
			"observation": observation,
			"objective": objective,
			"counterplay": counterplay,
		},
		"stats": {"health_multiplier": multiplier, "sword_multiplier": sword_multiplier},
		"abilities": ability,
		"appearance": {"palette": "violet", "scale": 1.0},
	}

func _use_local_mock(summary: Dictionary, reason: String) -> void:
	if pending.is_empty():
		pending = _difficulty_enemy(summary)
	_attach_asset(pending)
	_request_asset(pending)
	last_response = {"source": "local-mock", "enemy": pending, "reason": reason}

func _attach_asset(enemy: Dictionary) -> void:
	var id := str(enemy.get("id", ""))
	var folder := _creatures_dir().path_join(id)
	var sprites := folder + "/sprites.png"
	if not FileAccess.file_exists(sprites):
		sprites = _newest_sheet()
	var appearance: Dictionary = enemy.get("appearance", {})
	if not sprites.is_empty() and FileAccess.file_exists(sprites):
		appearance["generated_sprites"] = sprites
		print("Nemesis: found Meshy sprite sheet ", sprites)
	enemy["appearance"] = appearance

func _valid(enemy: Dictionary) -> bool:
	if str(enemy.get("archetype", "")).is_empty():
		return false
	var abilities = enemy.get("abilities", [])
	if typeof(abilities) != TYPE_ARRAY or abilities.is_empty():
		return false
	for ability in abilities:
		if typeof(ability) != TYPE_DICTIONARY:
			return false
		if str(ability.get("id", "")) not in ["cap_reflect", "offset_volley"]:
			return false
	var design = enemy.get("design", {})
	return typeof(design) == TYPE_DICTIONARY and str(design.get("counterplay", "")) != ""

func _summary() -> Dictionary:
	var fight_shots := maxi(shots - _shots_at_design, 0)
	var fight_swings := maxi(sword_hits - _sword_at_design, 0)
	var total := maxi(fight_shots + fight_swings, 1)
	var health_ratio := 1.0
	if is_instance_valid(hero) and float(hero.get("max_health")) > 0.0:
		health_ratio = float(hero.get("health")) / float(hero.get("max_health"))
	var phase := "BUILD"
	var intensity := 0.0
	if is_instance_valid(meter):
		intensity = float(meter.get("value"))
		var phase_value = meter.get("phase")
		if phase_value == 1:
			phase = "PEAK"
		elif phase_value == 2:
			phase = "RELAX"
	return {
		"schema_version": 1,
		"encounter_id": encounter_index,
		"player": {
			"health_ratio": health_ratio,
			"ranged_ratio": float(fight_shots) / float(total),
			"melee_ratio": float(fight_swings) / float(total),
			"preferred_dash_direction": "right" if dash_right * 2 >= dashes and dashes > 0 else "left",
			"dash_count": dashes,
			"damage_received": damage,
			"fight_damage": maxf(0.0, damage - _damage_at_design),
		},
		"director": {
			"intensity": intensity,
			"phase": phase,
			"adaptation_allowed": phase == "BUILD" and intensity < 61.0,
		},
		"enemies": {
			"archetype": _current_archetype(),
		},
	}

func _sample_hero() -> void:
	var health := float(hero.get("health"))
	if last_health >= 0.0 and health < last_health:
		damage += last_health - health
	last_health = health
	var velocity: Vector3 = hero.get("velocity") if "velocity" in hero else Vector3.ZERO
	var speed := Vector2(velocity.x, velocity.z).length()
	if speed > 9.0:
		dashes += 1
		if velocity.x >= 0.0:
			dash_right += 1

func _bind_sword() -> void:
	if _sword_bound or not is_instance_valid(hero):
		return
	var sword = hero.get("sword")
	if sword is Node and (sword as Node).has_signal("hit_detected"):
		(sword as Node).hit_detected.connect(_on_sword_hit)
		_sword_bound = true

func _on_sword_hit(_target, _position) -> void:
	sword_hits += 1

func _newest_sheet() -> String:
	var root := _creatures_dir()
	var folder := DirAccess.open(root)
	if folder == null:
		return ""
	var best := ""
	var best_time := 0
	folder.list_dir_begin()
	var entry_name := folder.get_next()
	while entry_name != "":
		if folder.current_is_dir() and not entry_name.begins_with("."):
			var sheet := root + "/" + entry_name + "/sprites.png"
			if FileAccess.file_exists(sheet):
				var modified := FileAccess.get_modified_time(sheet)
				if modified >= best_time:
					best_time = modified
					best = sheet
		entry_name = folder.get_next()
	folder.list_dir_end()
	return best

func _on_node_added(node: Node) -> void:
	if _is_player_shot(node):
		shots += 1

func _build_panel() -> void:
	panel = CanvasLayer.new()
	panel.layer = 80
	panel.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(panel)
	label = Label.new()
	label.position = Vector2(24, 24)
	label.custom_minimum_size = Vector2(720, 0)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 16)
	label.add_theme_color_override("font_color", Color(0.9, 0.93, 1.0))
	label.add_theme_color_override("font_outline_color", Color(0.05, 0.06, 0.1))
	label.add_theme_constant_override("outline_size", 6)
	panel.add_child(label)

func _refresh_panel() -> void:
	if label == null or arena == null:
		if label:
			label.text = ""
		return
	var enemy: Dictionary = pending if not pending.is_empty() else last_response.get("enemy", {})
	if typeof(enemy) != TYPE_DICTIONARY:
		enemy = {}
	var design: Dictionary = enemy.get("design", {})
	var source := str(last_response.get("source", "waiting"))
	if str(last_response.get("stage", "")) == "designing":
		source = "designing"
	label.text = "NEMESIS\nShots %d   Damage %.0f\nDesign: %s\n%s\n%s\n%s\nF8 hide" % [
		shots,
		damage,
		source,
		str(design.get("observation", "Fight the first enemy.")),
		str(enemy.get("name", "No adaptation yet")) + " — " + str(design.get("counterplay", "")),
		asset_status if not asset_status.is_empty() else "Asset: idle",
	]

func _build_startup() -> void:
	startup = CanvasLayer.new()
	startup.layer = 120
	startup.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(startup)
	var shade := ColorRect.new()
	shade.color = Color(0.03, 0.05, 0.09, 0.92)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	startup.add_child(shade)
	var column := VBoxContainer.new()
	column.position = Vector2(64, 48)
	column.custom_minimum_size = Vector2(860, 0)
	column.add_theme_constant_override("separation", 16)
	startup.add_child(column)
	var title := Label.new()
	title.text = "Nemesis startup"
	title.add_theme_font_size_override("font_size", 28)
	column.add_child(title)
	startup_label = Label.new()
	startup_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	startup_label.custom_minimum_size = Vector2(840, 0)
	startup_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	startup_label.text = "Checking the local service, Meshy, and Blender…"
	column.add_child(startup_label)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	column.add_child(row)
	var recheck := Button.new()
	recheck.text = "Check again"
	recheck.custom_minimum_size = Vector2(180, 48)
	recheck.pressed.connect(_check_health)
	row.add_child(recheck)
	var proceed := Button.new()
	proceed.text = "Continue"
	proceed.custom_minimum_size = Vector2(220, 48)
	proceed.pressed.connect(_finish_startup)
	row.add_child(proceed)
	if DisplayServer.get_name() == "headless":
		_finish_startup()

func _start_command_text() -> String:
	var start_sh := _service_dir().path_join("start.sh")
	if FileAccess.file_exists(start_sh):
		return "nvm use 22\n%s" % start_sh
	return "nvm use 22\ncd %s\nnpm start" % _service_dir()

func _check_health() -> void:
	if health_http == null:
		return
	if health_busy or _http_in_flight(health_http):
		return
	health_busy = true
	if startup_label and startup and startup.visible:
		startup_label.text = "Checking the local service, Meshy, and Blender…"
	var err := health_http.request(SERVICE + "/health")
	if err != OK:
		health_busy = false
		if startup_label:
			startup_label.text = "The health check could not start (%s).\n\n%s" % [error_string(err), _service_down_text()]

func _service_down_text() -> String:
	return "The Nemesis service is not running on %s.\n\nStart it in a terminal with this exact command:\n%s\n\nThe service must be restarted after MESHY_API_KEY is added.\n\nThen press Check again. Continue still starts the fight with the existing enemies." % [
		SERVICE,
		_start_command_text(),
	]

func _meshy_missing_text() -> String:
	return "Meshy key: missing.\nMeshy shows a key only once. Create a new key at %s.\nPut this line in %s:\nMESHY_API_KEY=...\nRestart the service, then press Check again. Keep the key in that file." % [
		MESHY_KEYS_URL,
		_service_dir().path_join(".env"),
	]

func _on_health(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	health_busy = false
	if startup_label == null:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		print("Nemesis: health check failed result=", result, " code=", code)
		startup_label.text = _service_down_text()
		return
	print("Nemesis: service connected")
	var parsed = JSON.parse_string(body.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		startup_label.text = "The service answered, but the status could not be read. Press Check again."
		return
	var blender := str(parsed.get("blender", ""))
	if blender.is_empty():
		blender = "not found"
	var port_open: bool = parsed.get("blender_mcp") == true
	var port_text := "open" if port_open else "closed"
	var lines := "Service: connected (%s)\nBlender path: %s\nPort 9876: %s" % [
		str(parsed.get("mode", "mock")),
		blender,
		port_text,
	]
	if parsed.get("meshy_key") == true:
		lines += "\nMeshy key: present"
	else:
		lines += "\n\n" + _meshy_missing_text()
	if not port_open:
		lines += "\n\nPort 9876 is closed. Open Blender, press N, and start MCP for Blender if you want that addon listening. The game still generates through the local service."
	if blender == "not found":
		lines += "\n\nBlender was not found. Install Blender or set BLENDER_PATH in service/.env, then restart the service."
	lines += "\n\nMeshy builds the model, Blender bakes the sprite sheet, and Godot swaps that sheet onto the live enemies."
	startup_label.text = lines
	_finish_startup()

func _finish_startup() -> void:
	if startup:
		startup.visible = false
	if not is_in_group("nemesis_ready"):
		add_to_group("nemesis_ready")

func _request_asset(enemy: Dictionary) -> void:
	if asset_busy or asset_poll_waiting or _http_in_flight(asset_http) or not polling_asset.is_empty():
		queued_asset = enemy.duplicate(true)
		asset_status = "Asset: waiting — previous generation request is still in flight"
		return
	_begin_asset_request(enemy)

func _begin_asset_request(enemy: Dictionary) -> void:
	var id := str(enemy.get("id", ""))
	var design: Dictionary = enemy.get("design", {})
	var prompt := "Stylized fantasy game creature, %s. %s Violet mushroom cap, readable silhouette, standing, game-ready." % [
		str(enemy.get("name", "creature")),
		str(design.get("objective", "")),
	]
	asset_status = "Asset: starting — %s" % str(enemy.get("name", id))
	polling_asset = id
	queued_asset = {}
	if asset_http == null or asset_busy or _http_in_flight(asset_http):
		queued_asset = enemy.duplicate(true)
		polling_asset = ""
		asset_status = "Asset: waiting — previous generation request is still in flight"
		return
	asset_busy = true
	var err := asset_http.request(SERVICE + "/v1/assets", ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify({"id": id, "prompt": prompt}))
	if err != OK:
		asset_busy = false
		polling_asset = ""
		asset_status = "Asset: failed — could not start the request (%s). The existing enemy still plays." % error_string(err)
		_flush_queued_asset()

func _on_asset(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	asset_busy = false
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		var detail := "HTTP %d, result %d" % [code, result]
		var parsed_error = JSON.parse_string(body.get_string_from_utf8())
		if typeof(parsed_error) == TYPE_DICTIONARY and str(parsed_error.get("error", "")) != "":
			detail = str(parsed_error.get("error"))
		asset_status = "Asset: failed — %s. The existing enemy still plays." % detail
		polling_asset = ""
		_flush_queued_asset()
		return
	var parsed = JSON.parse_string(body.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		asset_status = "Asset: failed — service returned unreadable asset data. The existing enemy still plays."
		polling_asset = ""
		_flush_queued_asset()
		return
	var asset = parsed.get("asset", {})
	if typeof(asset) != TYPE_DICTIONARY or asset.is_empty():
		asset_status = "Asset: failed — service returned no asset data. The existing enemy still plays."
		polling_asset = ""
		_flush_queued_asset()
		return
	_apply_asset(asset)

func _apply_asset(asset: Dictionary) -> void:
	var status := str(asset.get("status", ""))
	var stage := str(asset.get("stage", ""))
	var reason := str(asset.get("error", ""))
	if status == "ready":
		var sprites := str(asset.get("sprites", ""))
		print("Nemesis: sprite sheet ready ", sprites)
		if not pending.is_empty():
			var appearance: Dictionary = pending.get("appearance", {})
			appearance["generated_sprites"] = sprites
			pending["appearance"] = appearance
		for variant in applied_variants:
			if is_instance_valid(variant) and variant.has_method("load_generated_sprites") and not sprites.is_empty():
				variant.load_generated_sprites(sprites)
				print("Nemesis: LIVE sprite sheet swapped onto the current enemy ", sprites)
		polling_asset = ""
		asset_status = "Asset: ready — %s" % (stage if not stage.is_empty() else "saved")
		_flush_queued_asset()
		return
	if status == "blocked" or status == "failed":
		if reason.is_empty():
			reason = stage if not stage.is_empty() else status
		asset_status = "Asset: %s — %s. The existing enemy still plays." % [status, reason]
		polling_asset = ""
		_flush_queued_asset()
		return
	if status.is_empty():
		asset_status = "Asset: failed — service returned an asset with no status. The existing enemy still plays."
		polling_asset = ""
		_flush_queued_asset()
		return
	asset_status = "Asset: %s — %s" % [status, stage if not stage.is_empty() else "working"]
	if polling_asset.is_empty() or asset_poll_waiting:
		return
	asset_poll_waiting = true
	await get_tree().create_timer(2.0).timeout
	asset_poll_waiting = false
	if polling_asset.is_empty():
		_flush_queued_asset()
		return
	_poll_asset()

func _poll_asset() -> void:
	if polling_asset.is_empty() or asset_http == null:
		return
	if asset_busy or _http_in_flight(asset_http):
		asset_status = "Asset: waiting — previous generation request is still in flight"
		_retry_poll_later()
		return
	asset_busy = true
	var err := asset_http.request(SERVICE + "/v1/assets/" + polling_asset)
	if err != OK:
		asset_busy = false
		asset_status = "Asset: failed — could not poll generation (%s). The existing enemy still plays." % error_string(err)
		polling_asset = ""
		_flush_queued_asset()

func _retry_poll_later() -> void:
	if polling_asset.is_empty() or asset_poll_waiting:
		return
	asset_poll_waiting = true
	await get_tree().create_timer(2.0).timeout
	asset_poll_waiting = false
	if polling_asset.is_empty():
		_flush_queued_asset()
		return
	_poll_asset()

func _flush_queued_asset() -> void:
	if queued_asset.is_empty() or asset_busy or asset_poll_waiting or not polling_asset.is_empty():
		return
	var next := queued_asset.duplicate(true)
	queued_asset = {}
	_begin_asset_request(next)

func _has_reflect(enemy: Dictionary) -> bool:
	for ability in enemy.get("abilities", []):
		if typeof(ability) == TYPE_DICTIONARY and str(ability.get("id", "")) == "cap_reflect":
			return true
	return false

func _announce_adapted(enemy: Dictionary) -> void:
	var stats: Dictionary = enemy.get("stats", {})
	var multiplier := float(stats.get("health_multiplier", 1.0))
	var sword_multiplier := float(stats.get("sword_multiplier", 1.0))
	var hint := "Enemies get harder or weaker with how you play."
	if sword_multiplier < 0.99:
		hint = "Sword hits land lighter. Magic bullets still hit fully."
	elif _has_reflect(enemy):
		hint = "Magic bullets bounce back while the cap glows. The sword still hits fully."
	elif multiplier < 0.98:
		hint = "You were struggling, so this enemy has less health."
	elif multiplier > 1.02:
		hint = "You were playing well, so this enemy has more health."
	print("Nemesis: helper window — Difficulty adapted enemies loaded. ", hint)
	_show_host_message("DIFFICULTY ADAPTED", "Enemies loaded. " + hint)

func _http_in_flight(client: HTTPRequest) -> bool:
	if client == null:
		return false
	match client.get_http_client_status():
		HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_REQUESTING, HTTPClient.STATUS_BODY:
			return true
		_:
			return false

func _nemesis_root() -> String:
	return root_dir.get_base_dir()

func _service_dir() -> String:
	return _nemesis_root().path_join("service")

func _creatures_dir() -> String:
	return _nemesis_root().path_join("assets/creatures")

func _is_enemy(node: Node) -> bool:
	if scan_script == null:
		return false
	return bool(scan_script.is_enemy(node, hero))

func _current_archetype() -> String:
	if scan_script == null or not is_instance_valid(arena):
		return "enemy"
	var enemies: Array = scan_script.collect(arena, hero)
	if enemies.is_empty():
		return "enemy"
	return str(scan_script.archetype_of(enemies[0]))

func _is_player_shot(node: Node) -> bool:
	if node == null:
		return false
	for group_name in ["magic_bullets", "magic_bullet", "bullets", "projectiles", "player_shots"]:
		if node.is_in_group(group_name):
			return true
	var text := str(node.name).to_lower()
	var script: Script = node.get_script()
	if script:
		text += " " + str(script.resource_path).to_lower()
	return "bullet" in text or "projectile" in text or "player_shot" in text

func _show_host_message(title: String, body: String) -> void:
	var helper := get_tree().root.find_child("HelperWindow", true, false)
	if helper and helper.has_method("show_message"):
		helper.show_message(&"nemesis_adapted", title, body, true)

func _load_script(path: String) -> GDScript:
	if not FileAccess.file_exists(path):
		push_error("Nemesis script missing: " + path)
		return null
	var script := GDScript.new()
	script.source_code = FileAccess.get_file_as_string(path)
	if script.reload() != OK:
		push_error("Nemesis script failed: " + path)
		return null
	return script
