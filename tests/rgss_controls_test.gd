extends SceneTree

const BridgeClient = preload("res://rgss_client.gd")
const BridgeOverlay = preload("res://rgss_overlay.gd")
const WarpUI = preload("res://hd2d_warp_ui.gd")
const XP = preload("res://xp_assets.gd")
const Meshes = preload("res://pixel_mesh.gd")

class RecordingClient extends "res://rgss_client.gd":
	var messages: Array = []

	func send(kind: String, fields: Dictionary = {}) -> void:
		messages.append([kind, fields])


class CameraPreview extends "res://main.gd":
	func _ready() -> void:
		add_child(camera)
		world = World.new()
		world.size = Vector2i(22, 24)
		world.peek_material = ShaderMaterial.new()
		world.peek_material.shader = World.SURFACE
		add_child(world)
		walker = Walker.new()
		walker.position = Vector3(1.5, 0.0, 1.5)
		walker.figure = Sprite3D.new()
		walker.figure.position.y = 0.5
		walker.add_child(walker.figure)
		add_child(walker)
		daylight = Daylight.new()
		daylight.add_child(daylight.sun)
		add_child(daylight)
		layout = {"space": "exterior"}
		shot = {"target": [3.6, 0.85, 3.9], "pitch": 32.5, "yaw": 9.0, "distance": 26.0,
			"fov": 28.0, "clear_radius": 4.2, "near_transition": 4.5, "far_transition": 7.5, "blur": 0.069}
		ready_to_walk = true
		set_process(false)
		place_camera()


func button(client: RecordingClient, code: JoyButton, pressed: bool, on_map: bool = false, device: int = 0) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = code
	event.pressed = pressed
	event.device = device
	client.joy(event, on_map)


func axis(client: RecordingClient, code: JoyAxis, value: float, device: int = 0) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = code
	event.axis_value = value
	event.device = device
	client.joy(event, true)


func keyboard(client: RecordingClient, code: Key, pressed: bool, echo: bool = false) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	event.echo = echo
	client.key(event)


func expect(condition: bool, context: String) -> bool:
	if condition:
		return true
	printerr(context)
	quit(1)
	return false


func _initialize() -> void:
	call_deferred("verify")


func verify_shared_controls() -> bool:
	var controls := preload("res://hd2d_play_controls.gd").new()
	var client := RecordingClient.new(0)
	var event := InputEventJoypadButton.new()
	event.button_index = JOY_BUTTON_START
	event.pressed = true
	controls.shortcut(event, false)
	event.button_index = JOY_BUTTON_BACK
	var chord := controls.shortcut(event, false) == "warp"
	event.pressed = false
	chord = chord and controls.shortcut(event, false) == "consumed"
	event.button_index = JOY_BUTTON_START
	chord = chord and controls.shortcut(event, false) == "consumed"
	event.pressed = true
	controls.shortcut(event, false)
	event.pressed = false
	var single := controls.shortcut(event, false) == "menu"
	axis(client, JOY_AXIS_LEFT_Y, -1.0)
	var previous := Engine.max_fps
	controls.set_focus(false, client)
	var background := not controls.allows(event) and client.held.is_empty() and Engine.max_fps == 15
	controls.set_focus(true, client)
	var foreground := controls.allows(event) and Engine.max_fps == 60
	Engine.max_fps = previous
	return expect(chord and single and background and foreground, "Controller chords, focus and render limits")


func verify_map_shortcut() -> bool:
	var scene := CameraPreview.new()
	root.add_child(scene)
	var client := RecordingClient.new(0)
	scene.bridge = client
	client.connected = true
	scene.warp_ui = WarpUI.new()
	scene.add_child(scene.warp_ui)
	scene.warp_layer = CanvasLayer.new()
	scene.add_child(scene.warp_layer)
	scene.warp_ui.setup(ThemeDB.fallback_font, [{"map_id": 9}, {"map_id": 3}, {"map_id": 5}], false, {})
	scene.live = {"scene": "Scene_Map", "map_id": 3}
	scene.live_view_reason = ""
	var trigger := InputEventJoypadMotion.new()
	trigger.axis = JOY_AXIS_TRIGGER_LEFT
	trigger.axis_value = 0.9
	trigger.device = 2
	var shoulder := InputEventJoypadButton.new()
	shoulder.button_index = JOY_BUTTON_RIGHT_SHOULDER
	shoulder.pressed = true
	shoulder.device = 2
	var ok := scene.map_controls_available() and not scene.route_joy_shortcut(shoulder)
	scene.warp_ui.set_debug("free_roam", true)
	scene.live["message"] = {"text": "test"}
	ok = ok and not scene.route_joy_shortcut(shoulder)
	scene.live.erase("message")
	scene.warp_ui.show()
	ok = ok and not scene.route_joy_shortcut(shoulder)
	scene.warp_ui.hide()
	scene.live["scene"] = "Scene_Menu"
	ok = ok and not scene.route_joy_shortcut(shoulder)
	scene.live["scene"] = "Scene_Map"
	ok = ok and scene.route_joy_shortcut(shoulder) and client.messages.back() == ["warp", {"map_id": 5}]
	shoulder.pressed = false
	ok = ok and not scene.route_joy_shortcut(shoulder)
	shoulder.pressed = true
	shoulder.button_index = JOY_BUTTON_LEFT_SHOULDER
	ok = ok and scene.route_joy_shortcut(shoulder) and client.messages.back() == ["warp", {"map_id": 9}]
	scene.warp_ui.set_debug("free_roam", false)
	ok = ok and not scene.route_joy_shortcut(shoulder)
	var controls := scene.play_controls
	ok = ok and controls.camera_motion(trigger, true) == "cycle"
	ok = ok and controls.camera_motion(trigger, true) == "consumed"
	trigger.axis = JOY_AXIS_TRIGGER_RIGHT
	ok = ok and controls.camera_motion(trigger, true) == "reset"
	ok = ok and controls.camera_motion(trigger, false) == "consumed"
	trigger.axis_value = 0.0
	ok = ok and controls.camera_motion(trigger, false) == "consumed"
	trigger.axis_value = 0.9
	ok = ok and controls.camera_motion(trigger, false) == ""
	trigger.axis = JOY_AXIS_RIGHT_Y
	trigger.axis_value = -1.0
	controls.camera_motion(trigger, true)
	ok = ok and controls.zoom_axis(true) == -1.0
	controls.clear_device(2, false)
	ok = ok and controls.zoom_axis(true) == 0.0
	trigger.axis_value = 0.2
	controls.camera_motion(trigger, true)
	ok = ok and controls.zoom_axis(true) == 0.0
	scene.free()
	return expect(ok, "Roaming map controls, modal guards, trigger edges and stick deadzone")


func verify() -> void:
	if not verify_shared_controls() or not verify_map_shortcut():
		return
	var client := RecordingClient.new(0)
	keyboard(client, KEY_F5, true)
	if not expect(client.messages.is_empty(), "F5 never enters the RGSS key stream"):
		return
	button(client, JOY_BUTTON_A, true)
	keyboard(client, KEY_ENTER, true)
	button(client, JOY_BUTTON_A, false)
	if not expect(client.held == {"C": 1} and client.messages.size() == 1, "confirm releases only after both devices"):
		return
	keyboard(client, KEY_ENTER, false)
	button(client, JOY_BUTTON_Y, true)
	button(client, JOY_BUTTON_START, true, true, 1)
	button(client, JOY_BUTTON_Y, false)
	button(client, JOY_BUTTON_X, true)
	if not expect(client.held == {"B": 1, "A": 1, "SHIFT": 1}, "menu / cancel aliases and run"):
		return
	client.clear_keys()
	axis(client, JOY_AXIS_LEFT_X, -0.23)
	if not expect(client.held.is_empty(), "stick dead zone"):
		return
	axis(client, JOY_AXIS_LEFT_X, -0.8)
	axis(client, JOY_AXIS_LEFT_Y, -0.8)
	button(client, JOY_BUTTON_DPAD_UP, true)
	axis(client, JOY_AXIS_LEFT_X, 0.8)
	axis(client, JOY_AXIS_LEFT_Y, 0.0)
	if not expect(client.held == {"UP": 1, "RIGHT": 1}, "axis reversal and D-pad overlap"):
		return
	client.joy_connection_changed(0, false)
	if not expect(client.held.is_empty(), "device removal releases every direction"):
		return
	button(client, JOY_BUTTON_LEFT_SHOULDER, true, true)
	if not expect(client.camera_peek() == 0.0 and client.held.is_empty(), "map shoulders must not peek"):
		return
	button(client, JOY_BUTTON_LEFT_SHOULDER, false, false)
	button(client, JOY_BUTTON_RIGHT_SHOULDER, true, false)
	if not expect(client.camera_peek() == 0.0 and client.held == {"R": 1}, "menu shoulder paging"):
		return
	axis(client, JOY_AXIS_RIGHT_X, 0.65, 1)
	if not expect(client.camera_peek() > 0.5, "right stick camera peek"):
		return
	var time_presses: Array[bool] = []
	client.time_cycle_requested.connect(func() -> void: time_presses.append(true))
	var previous_messages := client.messages.size()
	button(client, JOY_BUTTON_LEFT_STICK, true, true)
	button(client, JOY_BUTTON_LEFT_STICK, false, true)
	if not expect(time_presses == [true] and client.messages.size() == previous_messages, "L3 emits one local time cycle"):
		return
	button(client, JOY_BUTTON_RIGHT_STICK, true, true)
	button(client, JOY_BUTTON_RIGHT_STICK, false, true)
	if not expect(client.messages.back() == ["speed", {"scale": 1.25}], "R3 advances speed once"):
		return
	keyboard(client, KEY_BRACKETLEFT, true)
	if not expect(client.speed_scale() == 1.0, "left bracket cycles backwards"):
		return
	keyboard(client, KEY_F4, true)
	keyboard(client, KEY_F4, true, true)
	axis(client, JOY_AXIS_TRIGGER_RIGHT, 0.34)
	if not expect(client.speed_scale() == 1.25, "permanent speed and threshold"):
		return
	axis(client, JOY_AXIS_TRIGGER_RIGHT, 0.8)
	if not expect(client.speed_scale() == 1.25, "RT is camera-only"):
		return
	keyboard(client, KEY_BACKSLASH, true)
	axis(client, JOY_AXIS_TRIGGER_RIGHT, 0.0)
	if not expect(client.speed_scale() == 2.0, "keyboard temporary sprint"):
		return
	keyboard(client, KEY_BACKSLASH, false)
	if not expect(client.speed_scale() == 1.25 and client.messages.back() == ["speed", {"scale": 1.25}],
			"released sprint restores the permanent speed on the wire"):
		return
	for rate in [1.5, 1.75, 2.0, 2.25, 2.5, 1.0]:
		keyboard(client, KEY_BRACKETRIGHT, true)
		if not expect(client.messages.back() == ["speed", {"scale": rate}], "forward speed cycle at %s" % rate):
			return
		if rate >= 2.0:
			axis(client, JOY_AXIS_TRIGGER_RIGHT, 0.8, 1)
			if not expect(client.speed_scale() == rate, "RT must not change speed"):
				return
			client.joy_connection_changed(1, false)
			if not expect(client.speed_scale() == rate, "disconnect restores the high setting"):
				return
	keyboard(client, KEY_BRACKETLEFT, true)
	if not expect(client.speed_scale() == 2.5, "reverse wraps from 1.0× to 2.5×"):
		return
	var preview := CameraPreview.new()
	root.add_child(preview)
	var camera_passed := verify_unclamped_capture(preview) and verify_camera(preview)
	preview.free()
	if not camera_passed or not verify_warp_panel() or not verify_pbr() or not verify_texture_cache() or not verify_dialogue_portrait():
		return
	if not await verify_capability_handshake():
		return
	print("RGSS controls passed")
	quit()


func verify_warp_panel() -> bool:
	var catalog := [{"map_id": 116, "name": "罗曼民居", "tileset_id": 1, "tileset_name": "室内"}]
	var panel := WarpUI.new()
	root.add_child(panel)
	panel.setup(ThemeDB.fallback_font, catalog, false, {})
	var event := InputEventKey.new()
	event.physical_keycode = KEY_DOWN
	event.pressed = true
	var unfocused := not panel.search.has_focus() and panel.route(event)
	event.pressed = false
	unfocused = unfocused and panel.route(event)
	event.physical_keycode = KEY_A
	if not expect(unfocused and not panel.route(event), "Unfocused panel routes arrows and leaves text editing to the search box"):
		panel.free()
		return false
	panel.filter_maps("友引镇")
	var empty := panel.landmark_ids.is_empty() and panel.results.is_empty() and panel.table.position.y < 251.0
	panel.free()
	if not expect(empty, "packs without landmarks show only their own map names and a higher results table"):
		return false

	panel = WarpUI.new()
	root.add_child(panel)
	panel.setup(ThemeDB.fallback_font, catalog, false, {"116": "地标"})
	panel.filter_maps("地标")
	var matched := panel.landmark_ids == [116] and panel.results == catalog
	var requests: Array = []
	panel.debug_changed.connect(func(key: String, enabled: bool, seq: int) -> void: requests.append([key, enabled, seq]))
	for step in range(3):
		panel.toggle_debug("noclip")
	panel.sync_debug({"noclip": true, "ack_seq": 1})
	var ignored_first := panel.pending.has("noclip") and not bool(panel.states["noclip"]) and panel.debug_enabled("noclip")
	panel.sync_debug({"noclip": false, "ack_seq": 2})
	var ignored_second := panel.pending.has("noclip") and panel.debug_enabled("noclip")
	panel.sync_debug({"noclip": true, "ack_seq": 3})
	var acknowledged := panel.pending.is_empty() and bool(panel.states["noclip"])
	panel.toggle_debug("free_roam")
	panel.toggle_debug("noclip")
	panel.sync_debug({"noclip": true, "free_roam": true, "ack_seq": 4})
	var independent := not panel.pending.has("free_roam") and panel.pending.has("noclip") and not panel.debug_enabled("noclip")
	panel.pending["noclip"]["deadline"] = Time.get_ticks_msec()
	panel.retry_debug()
	panel.sync_debug({"noclip": true, "ack_seq": 4})
	var retried: bool = panel.pending.has("noclip") and not panel.debug_enabled("noclip") and requests.back() == ["noclip", false, 5]
	panel.sync_debug({"noclip": false, "ack_seq": 5})
	var late_ack := panel.pending.is_empty() and not bool(panel.states["noclip"])
	panel.sync_debug({"noclip": true, "ack_seq": 4})
	var rejected_older := not bool(panel.states["noclip"])
	panel.free()
	return (expect(matched, "landmarks are searched using the configured integer map ID")
		and expect(requests.slice(0, 3) == [["noclip", true, 1], ["noclip", false, 2], ["noclip", true, 3]], "debug request sequences increase on every toggle")
		and expect(ignored_first and ignored_second and acknowledged and independent and retried and late_ack and rejected_older,
			"timed-out debug intents retry and older acknowledgements cannot overwrite them"))


func verify_capability_handshake() -> bool:
	var server := TCPServer.new()
	if not expect(server.listen(0, "127.0.0.1") == OK, "start a local bridge listener"):
		return false
	var client := BridgeClient.new(server.get_local_port())
	var capabilities := {"native_menu": false, "native_battle": false, "jionghun_rules": false}
	client.send_capabilities(capabilities)
	var panel := WarpUI.new()
	root.add_child(panel)
	panel.setup(ThemeDB.fallback_font, [], false, {})
	panel.debug_changed.connect(func(key: String, enabled: bool, seq: int) -> void:
		client.send("debug", {"key": key, "enabled": enabled, "req_seq": seq}))
	client.session_started.connect(panel.replay_debug)
	panel.set_debug("noclip", true)
	panel.set_debug("free_roam", false)
	for attempt in range(2):
		var peer: StreamPeerTCP
		var data := PackedByteArray()
		var deadline := Time.get_ticks_msec() + 3000
		while data.count(10) < 5 and Time.get_ticks_msec() < deadline:
			client.poll()
			if server.is_connection_available():
				peer = server.take_connection()
			if peer != null:
				peer.poll()
				var available := peer.get_available_bytes()
				if available > 0:
					data.append_array(peer.get_data(available)[1])
			await process_frame
		var lines := data.get_string_from_utf8().split("\n", false)
		var hello: Variant = JSON.parse_string(lines[0]) if not lines.is_empty() else null
		if not expect(lines.size() == 5 and hello is Dictionary and hello.get("kind") == "capabilities"
				and int(hello.get("v", 0)) == BridgeClient.VERSION and hello.get("capabilities") == capabilities
				and JSON.parse_string(lines[1])["kind"] == "view", "connection %d sends capabilities before view: %s" % [attempt + 1, lines]):
			return false
		var noclip: Dictionary = JSON.parse_string(lines[3])
		var roam: Dictionary = JSON.parse_string(lines[4])
		if not expect(noclip["key"] == "noclip" and noclip["enabled"] and roam["key"] == "free_roam" and not roam["enabled"]
				and int(noclip["req_seq"]) == 3 + attempt * 2 and int(roam["req_seq"]) == 4 + attempt * 2,
				"connection %d replays the current debug intents in sequence" % [attempt + 1]):
			return false
		client.disconnected()
		peer.disconnect_from_host()
	panel.free()
	server.stop()
	return true


func verify_pbr() -> bool:
	var args := OS.get_cmdline_user_args()
	var assets := XP.new("", {"used_tiles": [], "tileset": {"id": 41, "image_width": 32, "image_height": 32}})
	assets.pbr_dir = args[0].replace("\\", "/").path_join("pbr_%d" % OS.get_process_id()) if not args.is_empty() else "res://"
	if not args.is_empty():
		DirAccess.make_dir_recursive_absolute(assets.pbr_dir)
	var atlas := Meshes.Atlas.new()
	var tile := Image.create_empty(32, 32, false, Image.FORMAT_RGBA8)
	atlas.insert(XP.TILESET_START, tile)
	atlas.texture()
	var material := ShaderMaterial.new()
	material.shader = preload("res://hd2d_surface.gdshader")
	var standard := StandardMaterial3D.new()
	atlas.bind_pbr(assets, [material, standard])
	if not expect(atlas.normal_atlas_tex == null and atlas.orm_atlas_tex == null and not standard.normal_enabled
			and not standard.ao_enabled and not material.get_shader_parameter("pbr_enabled"), "unmatched tile regions upload no PBR textures"):
		return false
	if args.is_empty():
		return true
	var normal_path := assets.pbr_dir.path_join("tileset_041_normal.png")
	tile.fill(Meshes.PBR_NORMAL)
	if not expect(tile.save_png(normal_path) == OK, "write a synthetic normal sheet"):
		return false
	assets.pbr_sheets.clear()
	atlas.bind_pbr(assets, [material, standard])
	return expect(atlas.normal_atlas_tex != null and atlas.normal_atlas_tex.get_size() == Vector2(atlas.size)
		and atlas.orm_atlas_tex != null and atlas.orm_atlas_tex.get_size() == Vector2.ONE
		and standard.normal_enabled and material.get_shader_parameter("pbr_enabled"), "a single PBR channel uses a 1×1 neutral substitute")


func verify_texture_cache() -> bool:
	var image := Image.create_empty(2, 2, false, Image.FORMAT_RGBA8)
	var load_image := func() -> Image: return image
	for capacity in [XP.ART_TEXTURE_LIMIT, XP.SMALL_TEXTURE_LIMIT]:
		var cache := XP.TextureCache.new(capacity)
		var active := cache.fetch("active", load_image)
		for index in range(120):
			cache.fetch(index, load_image)
			if not expect(cache.fetch("active", load_image) == active, "a frequently accessed texture stays resident"):
				return false
		if not expect(cache.entries.size() == capacity and not cache.entries.has(0) and cache.entries.has(119),
				"texture cache evicts its least recently used entries at the configured cap"):
			return false
	return true


func verify_dialogue_portrait() -> bool:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return true
	var game := args[0].path_join("portrait_fixture")
	var folder := game.path_join("Graphics/heads")
	if not expect(DirAccess.make_dir_recursive_absolute(folder) == OK, "create a synthetic portrait folder"):
		return false
	var face := Image.create_empty(12, 16, false, Image.FORMAT_RGBA8)
	face.fill(Color.SALMON)
	if not expect(face.save_png(folder.path_join("portrait_file.png")) == OK, "write a synthetic portrait"):
		return false
	var overlay := BridgeOverlay.new()
	root.add_child(overlay)
	overlay.setup(game)
	overlay.update_message({"id": 1, "speaker": "Speaker", "text": "Dialogue", "opacity": 255,
		"portrait": {"path": "Graphics/heads/portrait_file"}, "choices": [], "number": null, "choice_index": 0}, Vector2.INF)
	var shown := overlay.speaker.text == "Speaker" and overlay.portrait_frame.visible and overlay.portrait_art.texture != null
	overlay.update_message({}, Vector2.INF)
	var cleared := overlay.portrait_art.texture == null
	overlay.free()
	return expect(shown and cleared, "dialogue shows the independent speaker and extensionless portrait and releases it on close")


func verify_unclamped_capture(preview: CameraPreview) -> bool:
	var default_shot := preview.shot.duplicate()
	var target := Vector3(0.5, 0.85, -0.2)
	preview.capture_camera = {"target": [target.x, target.y, target.z], "pitch": 20.0}
	preview.capture_unclamped = true
	preview.place_camera()
	var aim := preview.camera.position - preview.camera.basis.z * 26.0
	var grid_aim := aim.is_equal_approx(target) and is_equal_approx(preview.camera.basis.z.y, sin(deg_to_rad(20.0)))
	preview.capture_unclamped = false
	preview.place_camera()
	var bounded := not (preview.camera.position - preview.camera.basis.z * 26.0).is_equal_approx(target)
	preview.capture_camera = {}
	preview.shot = default_shot
	return expect(grid_aim and bounded, "unclamped shots preserve the corner target and pitch, while ordinary shots stay bounded")


func camera_key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func tap_camera_key(code: Key) -> void:
	camera_key(code, true)
	camera_key(code, false)


func mouse_button(code: MouseButton, pressed: bool, factor: float = 1.0) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = code
	event.pressed = pressed
	event.factor = factor
	root.push_input(event, true)


func drag_camera(relative: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.button_mask = MOUSE_BUTTON_MASK_RIGHT
	event.relative = relative
	root.push_input(event, true)


func verify_camera(preview: CameraPreview) -> bool:
	var mode := CameraPreview.CameraMode
	preview.set_camera_peek_input(-1.0)
	preview.advance_camera_peek(0.12)
	if not expect(preview.camera_mode == mode.STANDARD and preview.camera_yaw_offset < 0.0
			and preview.camera_yaw_offset > -42.0, "standard peek eases in"):
		return false
	preview.advance_camera_peek(1.0)
	preview.place_camera()
	if not expect(is_equal_approx(preview.camera_yaw_offset, -42.0) and is_equal_approx(
			float(preview.world.peek_material.get_shader_parameter("peek_yaw")), deg_to_rad(-42.0 * 0.46)),
			"standard peek reaches -42 degrees with partial prop rotation"):
		return false
	preview.set_camera_peek_input(0.0)
	preview.advance_camera_peek(1.5)
	if not expect(absf(preview.camera_yaw_offset) < 0.001, "standard peek recenters on release"):
		return false

	var focus := preview.walker.position + Vector3.UP * 1.031 * 0.54
	tap_camera_key(KEY_C)
	preview.advance_camera_peek(1.5)
	preview.place_camera()
	if not expect(preview.camera_mode == mode.OVERHEAD and is_equal_approx(preview.camera.basis.z.y, sin(deg_to_rad(56.5)))
			and is_equal_approx(preview.camera.position.distance_to(focus), 26.0 * 1.12), "C selects overhead pitch and distance"):
		return false
	tap_camera_key(KEY_C)
	if not expect(preview.camera_mode == mode.FREE, "C selects free orbit"):
		return false
	camera_key(KEY_E, true)
	for expected: float in [120.0, -120.0, 0.0]:
		preview.advance_camera_peek(1.0)
		if not expect(is_equal_approx(preview.camera_yaw_offset, expected), "held E orbits through the full yaw range"):
			return false
	preview.advance_camera_peek(1.5)
	camera_key(KEY_E, false)
	preview.advance_camera_peek(1.5)
	preview.place_camera()
	var facing := atan2(preview.camera.basis.z.x, preview.camera.basis.z.z)
	var prop_yaw := float(preview.world.peek_material.get_shader_parameter("peek_yaw"))
	var aim := preview.camera.position - preview.camera.basis.z * (26.0 * 1.12)
	if not expect(is_equal_approx(preview.camera_yaw_offset, -180.0) and aim.is_equal_approx(focus)
			and absf(angle_difference(facing, prop_yaw)) < 0.001, "free orbit holds at 180 degrees with centered framing and facing props"):
		return false
	tap_camera_key(KEY_C)
	if not expect(preview.camera_mode == mode.STANDARD, "C cycles back to standard"):
		return false
	mouse_button(MOUSE_BUTTON_WHEEL_UP, true, 20.0)
	preview.advance_camera_peek(0.04)
	if not expect(preview.zoom_scale == 0.55 and preview.camera_zoom_scale > 0.55,
			"standard wheel zoom eases toward the 0.55× limit"):
		return false
	preview.advance_camera_peek(1.5)
	if not expect(is_equal_approx(preview.camera_zoom_scale, 0.55), "standard wheel zoom reaches 0.55×"):
		return false

	mouse_button(MOUSE_BUTTON_MIDDLE, true)
	mouse_button(MOUSE_BUTTON_MIDDLE, false)
	if not expect(preview.camera_mode == mode.OVERHEAD, "middle mouse cycles once per click"):
		return false
	mouse_button(MOUSE_BUTTON_WHEEL_DOWN, true, 20.0)
	drag_camera(Vector2(-600.0, 900.0))
	preview.advance_camera_peek(1.5)
	preview.place_camera()
	var pitch := rad_to_deg(asin(preview.camera.basis.z.y))
	var distance := preview.camera.position.distance_to(focus)
	if not expect(preview.camera_mode == mode.FREE and is_equal_approx(preview.camera_yaw_offset, 150.0)
			and is_equal_approx(pitch, 72.0) and is_equal_approx(distance, 26.0 * 1.55),
			"right drag enters free view with yaw, pitch and zoom (got mode %d, yaw %.3f, pitch %.3f, distance %.3f)"
			% [preview.camera_mode, preview.camera_yaw_offset, pitch, distance]):
		return false
	drag_camera(Vector2(0.0, -900.0))
	preview.advance_camera_peek(1.5)
	preview.place_camera()
	if not expect(is_equal_approx(preview.camera.basis.z.y, sin(deg_to_rad(20.0))), "free pitch stops at 20 degrees"):
		return false
	tap_camera_key(KEY_R)
	preview.advance_camera_peek(0.04)
	if not expect(preview.camera_mode == mode.STANDARD and preview.free_yaw == 0.0 and preview.pitch_offset == 0.0
			and preview.zoom_scale == 1.0 and preview.camera_yaw_offset > 28.0 and preview.camera_yaw_offset < 150.0,
			"R resets the preset and eases yaw back from free orbit"):
		return false
	preview.advance_camera_peek(1.5)
	if not expect(absf(preview.camera_yaw_offset) < 0.001 and absf(preview.camera_pitch_offset) < 0.001
			and is_equal_approx(preview.camera_zoom_scale, 1.0), "reset restores default yaw, pitch, and distance"):
		return false

	preview.shot.merge({"pitch": 80.0, "distance": 80.0}, true)
	tap_camera_key(KEY_C)
	mouse_button(MOUSE_BUTTON_WHEEL_DOWN, true, 20.0)
	preview.advance_camera_peek(1.5)
	preview.place_camera()
	return expect(is_equal_approx(preview.camera.basis.z.y, sin(deg_to_rad(89.0)))
		and preview.camera.position.distance_to(focus) < preview.camera.far,
		"overhead on a steep, wide shot stays upright with the player inside the far plane")
