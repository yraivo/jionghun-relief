extends Node3D

const XP = preload("res://xp_assets.gd")
const PortalStream = preload("res://portal_stream.gd")
const World = preload("res://world_builder.gd")
const Daylight = preload("res://daylight.gd")
const Walker = preload("res://walker.gd")
const BridgeClient = preload("res://rgss_client.gd")
const BridgeActors = preload("res://rgss_actors.gd")
const BridgeOverlay = preload("res://rgss_overlay.gd")
const OpeningCheck = preload("res://rgss_verify.gd")
const BattleUI = preload("res://hd2d_battle_ui.gd")
const BattleCheck = preload("res://hd2d_battle_verify.gd")
const WarpUI = preload("res://hd2d_warp_ui.gd")
const WarpCheck = preload("res://hd2d_warp_verify.gd")
const Composites = preload("res://xp_composite_events.gd")
const Rooms = preload("res://xp_room_partition.gd")
const CAPTURE_SIZE := Vector2i(1280, 720)
const TIME_NAMES := ["Day", "Dusk", "Night"]
enum CameraMode { STANDARD, OVERHEAD, FREE }
const CAMERA_MODE_NAMES := ["标准视角", "高空俯视", "自由全视角"]
const PlayControls = preload("res://hd2d_play_controls.gd")
const CAMERA_PEEK_LIMIT := PlayControls.PEEK_DEGREES
const CAMERA_ORBIT_SPEED := 120.0
const CAMERA_DRAG_SENSITIVITY := 0.25
const CAMERA_MIN_PITCH := 20.0
const CAMERA_MAX_PITCH := 72.0
const CAMERA_MIN_ZOOM := 0.55
const CAMERA_MAX_ZOOM := 1.55
const CAMERA_ZOOM_STEP := 1.12
const CAMERA_FAR_DISTANCE := 105.0
const PEEK_PROP_TURN_FACTOR := 0.46

var world: World
var stream: PortalStream
var portals := preload("res://portal_light.gd").new()
var daylight: Daylight
var walker: Walker
var camera := Camera3D.new()
var scene_focus := preload("res://scene_focus.gd").new()
var lens := CameraAttributesPractical.new()
var hud: CanvasLayer
var status: Label
var preview_panel: PanelContainer
var preview: TextureRect
var pack: Dictionary
var player: Dictionary
var map_data: Dictionary
var layout: Dictionary
var shot: Dictionary
var map_id: int
var time_state := 0
var game_dir: String
var export_dir: String
var pack_dir: String
var capture_dir: String
var capture_mode := false
var capture_unclamped := false
var capture_camera: Dictionary = {}
var capture_room_id := 0
var ready_to_walk := false
var follow_offset := Vector3.ZERO
var bridge: BridgeClient
var live_actors: BridgeActors
var overlay: BridgeOverlay
var battle_ui: BattleUI
var opening_check: OpeningCheck
var live: Dictionary = {}
var live_epoch := -1
var live_view_reason := "connecting"
var last_packet_at := 0
var bridge_notice: Label
var force_classic := false
var current_speed := 1.0
var failed_map := 0
var retry_map_at := 0
var menu_blend := 0.0
var frozen := false
var curtain_pending := false
var classic_frame_seq := -1
var camera_mode := CameraMode.STANDARD
var free_yaw := 0.0
var pitch_offset := 0.0
var zoom_scale := 1.0
var camera_yaw_offset := 0.0
var camera_yaw_velocity := 0.0
var camera_pitch_offset := 0.0
var camera_zoom_scale := 1.0
var camera_focus_blend := 0.0
var camera_distance := -1.0
var camera_peek_axis := 0.0
var peek_recenter := false
var last_peek_key := 0
var last_peek_press := -1000
var loot_glints_enabled := true
var warp_ui: WarpUI
var warp_layer: CanvasLayer
var warp_curtain := false
var preview_maps: Array[int] = []
var play_controls := PlayControls.new()
var warp_check: WarpCheck
var composite_events: Array = []
var room_partition: Rooms
var room_point := Vector2.ZERO
var room_masked := false
var room_mask_applied := false
const ROOM_VIEW_CONFIG := "user://indoor-view.cfg"
const ROOM_VIEW_KEYS := ["soft", "clear", "focus"]
const ROOM_VIEW_NAMES := ["邻室柔焦", "相连处清晰", "聚焦当前房"]
var room_view_mode := Rooms.Context.SOFT
var room_view_config := ConfigFile.new()
var room_vignette: MeshInstance3D
var stage_vignette: CanvasLayer
var static_room_events: Dictionary = {}


func _ready() -> void:
	get_viewport().transparent_bg = false
	var project := ProjectSettings.globalize_path("res://").replace("\\", "/").trim_suffix("/")
	var workspace := project.get_base_dir() if OS.has_feature("editor") else OS.get_executable_path().get_base_dir().get_base_dir()
	var options := arguments(OS.get_cmdline_user_args())
	if options.has("invalid"):
		fail(options["invalid"])
		return
	game_dir = normalize_path(options.get("--game-dir", "input/jionghun"), workspace)
	export_dir = normalize_path(options.get("--export-dir", workspace.path_join("out/jionghun")), workspace)
	pack_dir = normalize_path(options.get("--pack-dir", workspace.path_join("packs/jionghun")), workspace)
	capture_mode = options.has("--capture-dir")
	if (options.has("--verify-opening") or options.has("--verify-menu") or options.has("--verify-battle") or options.has("--verify-warp") or options.has("--verify-smoke")) and (not options.has("--bridge-port") or not capture_mode):
		fail("Verification requires --bridge-port and --capture-dir.")
		return
	if capture_mode:
		capture_dir = normalize_path(options["--capture-dir"], workspace)
		var output := workspace.path_join("out")
		if not capture_dir.begins_with(output + "/") and capture_dir != output:
			fail("The capture directory must be under " + output)
			return
		if linked_output(workspace, capture_dir):
			fail("Capture directories must resolve inside the workspace out/ folder.")
			return
		if RenderingServer.get_current_rendering_method() != "forward_plus" or RenderingServer.get_rendering_device() == null:
			fail("Capture requires a Forward+ window and a real rendering device.")
			return
		get_window().borderless = true
		get_window().unresizable = true
		get_window().size = CAPTURE_SIZE
	pack = XP.read_json(pack_dir.path_join("pack.json"))
	player = XP.read_json(export_dir.path_join("player.json"))
	if int(pack.get("schema_version", 0)) != 1 or not player.has("character_name"):
		fail("Load a version 1 pack and export player.json with tools/export_xp_map.py.")
		return
	var composite_error := Composites.validate_declarations(pack.get("composite_events", []))
	if composite_error.is_empty():
		composite_events = pack.get("composite_events", [])
	else:
		push_warning(composite_error)
	camera.near = 0.1
	camera.far = CAMERA_FAR_DISTANCE
	camera.attributes = lens
	lens.dof_blur_far_enabled = true
	lens.dof_blur_near_enabled = true
	add_child(camera)
	camera.make_current()
	if options.has("--bridge-port"):
		var port: String = options["--bridge-port"]
		if not port.is_valid_int() or int(port) < 1 or int(port) > 65535:
			fail("Invalid RGSS bridge port: " + port)
			return
		start_live(int(port), options.has("--verify-opening"), options.has("--verify-menu"))
		if options.has("--start-warp"):
			warp_curtain = true
			overlay.close_curtain()
		setup_warp_ui(overlay.font)
		if options.has("--start-warp"):
			warp_ui.set_debug("free_roam", true)
		if options.has("--verify-warp"):
			warp_check = WarpCheck.new()
			add_child(warp_check)
			warp_check.run(self)
		if options.has("--verify-battle"):
			var battle_check := BattleCheck.new()
			add_child(battle_check)
			battle_check.setup(self, capture_dir)
		if options.has("--verify-smoke"):
			var target: String = options["--verify-smoke"]
			if not target.is_valid_int() or int(target) <= 0:
				fail("Invalid live smoke map: " + target)
				return
			await verify_live_smoke(int(target))
		return
	build_hud(not capture_mode or options.has("--hud"))
	setup_warp_ui(BridgeOverlay.interface_font(game_dir))
	var captures: Array = pack.get("captures", [])
	if capture_mode and captures.is_empty():
		fail("The pack has no capture sequence.")
		return
	var starting_map := int(captures[0]["map_id"]) if capture_mode else int(pack["start_map"])
	if not load_map(starting_map):
		fail("Unable to load the starting map.")
		return
	ready_to_walk = true
	if capture_mode:
		await capture_all()


static func arguments(args: PackedStringArray) -> Dictionary:
	var parsed: Dictionary = {}
	var index := 0
	while index < args.size():
		var flag := args[index]
		index += 1
		if flag in ["--hud", "--verify-opening", "--verify-menu", "--verify-battle", "--verify-warp", "--start-warp"]:
			parsed[flag] = true
		elif flag in ["--game-dir", "--export-dir", "--pack-dir", "--capture-dir", "--bridge-port", "--verify-smoke"] and index < args.size() and not args[index].begins_with("--") and not args[index].is_empty():
			parsed[flag] = args[index]
			index += 1
		else:
			return {"invalid": "Unknown or incomplete argument: " + flag}
	return parsed


static func normalize_path(path: String, base: String) -> String:
	path = path.replace("\\", "/")
	if not path.is_absolute_path():
		path = base.path_join(path)
	return path.simplify_path().trim_suffix("/")


static func linked_output(workspace: String, destination: String) -> bool:
	var directory := workspace
	for part in destination.trim_prefix(workspace + "/").split("/"):
		var parent := DirAccess.open(directory)
		if parent != null and parent.is_link(part):
			return true
		directory = directory.path_join(part)
	return false


func fail(message: String) -> void:
	printerr(message)
	get_tree().quit(1)


func load_map(id: int) -> bool:
	if bridge != null and is_classic_map(id):
		return false
	var stage: World
	var prepared := stream != null and stream.ready_for(id)
	var next_daylight: Daylight
	if prepared:
		stage = stream.stage
		next_daylight = stream.lamps
		live_actors = stream.actors
		stream.release()
	else:
		var plan := PortalStream.read_plan(id, export_dir, pack_dir, pack, bridge != null)
		if plan.is_empty():
			return false
		stage = World.new()
		stage.name = "Map%03d" % id
		stage.build(game_dir, plan["data"], plan["tileset"], plan["config"], bridge != null)
	var avatar: Walker
	if bridge == null:
		avatar = Walker.new()
		avatar.name = "Player"
		avatar.noclip = warp_ui != null and warp_ui.states["noclip"]
		if not avatar.setup(stage, player, XP.grid(stage.layout["spawn"])):
			avatar.free()
			stage.free()
			return false
	if world != null:
		for node in [daylight, walker, world]:
			if node != null:
				remove_child(node)
				node.queue_free()
	world = stage
	walker = avatar
	map_data = stage.map
	layout = stage.layout
	map_id = id
	add_child(world)
	if bridge == null:
		add_child(walker)
	elif not prepared:
		live_actors = BridgeActors.new()
		live_actors.name = "RGSSActors"
		world.add_child(live_actors)
		live_actors.setup(world, composite_events)
	daylight = next_daylight if prepared else Daylight.new()
	daylight.name = "Daylight"
	add_child(daylight)
	if not prepared:
		daylight.setup(world, pack, layout)
	portals.setup(world, daylight, pack, pack_dir, export_dir, bridge == null)
	daylight.portals = portals
	if bridge != null:
		live_actors.portals = portals
	daylight.set_state(time_state, true)
	var effects := preload("res://hd2d_fx.gd").new()
	daylight.add_child(effects)
	effects.bind(pack.get("material_fx", {}), daylight, walker, live_actors)
	scene_focus.bind(pack.get("scene_focus", {}), daylight)
	setup_rooms()
	shot = pack["camera"].duplicate()
	shot.merge(layout["camera"], true)
	camera_distance = -1.0
	follow_offset = Vector3.ZERO
	if bridge == null:
		place_camera()
		preview.texture = null
		if preview_panel.visible:
			load_preview()
		update_status()
	return true


func setup_rooms() -> void:
	room_partition = null
	room_masked = false
	room_mask_applied = false
	static_room_events.clear()
	stage_vignette = null
	if room_vignette != null:
		room_vignette.hide()
	var profile: Dictionary = pack.get("room_camera", {}).duplicate()
	profile.merge(profile.get("maps", {}).get(str(map_id), {}), true)
	if not profile.get("enabled", false) or layout["space"] != "interior" or daylight.black_stage or Walker.is_karin(world):
		return
	room_partition = Rooms.new()
	room_partition.setup(world, profile)
	if room_partition.rooms.is_empty():
		room_partition = null
		return
	if bridge == null:
		static_room_events = Composites.default_event_states(map_data["events"])
	for child in daylight.get_children():
		if child is CanvasLayer and child.layer == -1:
			stage_vignette = child
			break
	if room_vignette == null:
		room_vignette = make_room_vignette()
		camera.add_child(room_vignette)


static func make_room_vignette() -> MeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	var shader := Shader.new()
	# Reverse-Z places this gradient behind the diorama and every character.
	shader.code = """
shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_draw_never;

void vertex() {
	POSITION = vec4(VERTEX.xy, 0.00001, 1.0);
}

void fragment() {
	vec2 inset = (SCREEN_UV - vec2(0.5)) * vec2(1.75, 2.0);
	ALBEDO = vec3(0.006, 0.003, 0.003);
	ALPHA = 0.32 * smoothstep(0.32, 1.18, dot(inset, inset));
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.render_priority = Material.RENDER_PRIORITY_MIN
	var instance := MeshInstance3D.new()
	instance.name = "RoomVignette"
	instance.mesh = quad
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.position.z = -1.0
	instance.hide()
	return instance


func is_classic_map(id: int) -> bool:
	return pack.get("classic_only_maps", []).any(func(value: Variant) -> bool: return int(value) == id)


func _process(delta: float) -> void:
	if bridge != null:
		set_camera_peek_input(bridge.camera_peek())
	elif ready_to_walk and not capture_mode:
		set_camera_peek_input(preview_camera_axis())
	advance_camera_peek(delta)
	if bridge != null:
		process_live(delta)
		# Minimized windows still process RGSS, but Godot skips presentation
		# and frame_post_draw. Keep unattended readbacks alive without swapping
		# buffers or waking a minimized player's GPU.
		if capture_mode and not DisplayServer.window_can_draw():
			RenderingServer.force_draw.call_deferred(false)
		return
	if not ready_to_walk:
		return
	if not capture_mode and not warp_ui.visible:
		walker.walk(delta)
		var origin := walker.cell_position(XP.grid(layout["spawn"]))
		var motion: Vector3 = walker.position - origin
		var desired := Vector3(motion.x, motion.y, motion.z)
		follow_offset = follow_offset.lerp(desired, 1.0 - exp(-delta * 15.0))
	daylight.advance(delta)
	place_camera(delta)
	world.update_glints(loot_glints_enabled and bool(shot.get("loot_glints", true)))
	update_room_visibility()
	update_status()


func place_camera(delta := 0.0) -> void:
	# Tower framing updates the shot during daylight.advance(). Apply any capture overrides last.
	if not capture_camera.is_empty():
		shot.merge(capture_camera, true)
	var foot: Vector3
	var head: Vector3
	var visible: bool
	if bridge != null:
		foot = live_actors.player.global_position
		head = live_actors.player.head()
		visible = live_actors.player.figure.visible and not live_actors.player.bed_pose
	else:
		foot = walker.position
		head = foot + Vector3.UP * (walker.figure.position.y * 2.0 + 0.031)
		visible = walker.figure.visible
	var focus := foot.lerp(head, 0.54)
	var target := follow_offset if bridge != null else XP.vec3(shot["target"]) + follow_offset
	target = target.lerp(focus, camera_focus_blend)
	var pitch := deg_to_rad(float(shot["pitch"]) + camera_pitch_offset)
	var peek_yaw := deg_to_rad(camera_yaw_offset)
	var yaw := deg_to_rad(float(shot["yaw"])) + peek_yaw
	var distance_value := float(shot["distance"]) * camera_zoom_scale
	var fov := float(shot["fov"])
	var exterior: bool = layout["space"] == "exterior"
	room_masked = room_partition != null and camera_mode == CameraMode.STANDARD and not capture_unclamped \
		and not daylight.panorama_visible
	if room_masked:
		room_point = Vector2(foot.x, foot.z)
		if bridge != null:
			var state := live_actors.player.state
			room_point = Vector2(state["grid_x"], state["grid_y"]) + Vector2(0.5, 0.5)
		var states := static_room_events if bridge == null else live_actors.event_states
		room_partition.select_room(room_point, delta, capture_room_id, states)
		pitch = deg_to_rad(float(capture_camera.get("pitch", room_partition.tuning.get("pitch", 32.0))) + camera_pitch_offset)
		fov = float(capture_camera.get("fov", room_partition.tuning.get("fov", 27.5)))
		var viewport := get_viewport().get_visible_rect().size
		var frame := room_partition.frame_room(foot, head, pitch, deg_to_rad(float(shot["yaw"])), deg_to_rad(fov),
			viewport.x / maxf(viewport.y, 1.0), camera_zoom_scale, delta, yaw)
		target = XP.vec3(capture_camera["target"]) if capture_camera.has("target") else frame["target"]
		distance_value = float(capture_camera["distance"]) if capture_camera.has("distance") else frame["distance"]
	elif room_partition != null:
		room_partition.reset()
	if exterior and camera_mode == CameraMode.STANDARD:
		# Keep the original view near center. At the extended limits look over ledges.
		pitch += deg_to_rad(16.0) * smoothstep(28.0, CAMERA_PEEK_LIMIT, absf(camera_yaw_offset))
	if exterior and not capture_unclamped:
		var bounded := frame_exterior(target, pitch, yaw, distance_value, deg_to_rad(fov))
		target = bounded[0]
		pitch = bounded[1]
	if camera_mode == CameraMode.FREE:
		pitch = clampf(pitch, deg_to_rad(CAMERA_MIN_PITCH), deg_to_rad(CAMERA_MAX_PITCH))
	else:
		pitch = minf(pitch, deg_to_rad(89.0))
	var direction := Vector3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
	camera.fov = fov
	camera.position = target + direction * distance_value
	camera.look_at(target)
	if not is_equal_approx(camera_distance, distance_value):
		camera_distance = distance_value
		camera.far = maxf(CAMERA_FAR_DISTANCE, distance_value + 20.0)
		daylight.set_fog_range(distance_value)
	var depth := (camera.position - focus).dot(camera.basis.z)
	scene_focus.update(daylight, foot, yaw, pitch, distance_value * tan(deg_to_rad(fov) * 0.5), visible)
	var clear_context := room_masked and room_partition.has_context and room_view_mode == Rooms.Context.CLEAR
	lens.dof_blur_near_enabled = not clear_context
	lens.dof_blur_far_enabled = not clear_context
	var clear_radius := lerpf(float(shot["clear_radius"]), 2.1, menu_blend)
	lens.dof_blur_near_distance = maxf(0.2, depth - clear_radius)
	lens.dof_blur_far_distance = depth + clear_radius
	lens.dof_blur_near_transition = float(shot["near_transition"])
	lens.dof_blur_far_transition = float(shot["far_transition"]) * (0.73 if exterior else 1.0)
	lens.dof_blur_amount = lerpf(float(shot["blur"]) * (1.14 if exterior else 1.0), 0.126, menu_blend)
	var screen := camera.unproject_position(focus)
	var height := camera.unproject_position(head).distance_to(camera.unproject_position(foot))
	var reveal := visible and not bool(layout.get("opaque_occlusion", false))
	var radius := clampf(height * 1.15, 36.0, 105.0) if reveal else 0.0
	world.update_occlusion(screen, depth, radius)
	if daylight.tower != null:
		daylight.tower.foothills.update_occlusion(screen, depth, radius)
	if exterior or (not room_masked and not str(map_data.get("panorama_name", "")).is_empty()):
		if bridge == null:
			for sprite in walker.event_figures:
				walker.fade_event(sprite, event_occlusion(sprite, foot, focus) if reveal else 0.0)
		else:
			for actor: BridgeActors.Actor in live_actors.events.values():
				var can_fade: bool = reveal and not actor.flat and not actor.culled and actor.figure.hframes == 4 \
					and not actor.state.get("through", false) and actor.composite_root == null and actor.composite_members.is_empty()
				actor.fade_event(event_occlusion(actor.figure, foot, focus) if can_fade else 0.0)
	# World.update_peek applies the standard peek's partial turn to the batch.
	var full_facing := maxf(camera_focus_blend, smoothstep(CAMERA_PEEK_LIMIT, CAMERA_PEEK_LIMIT + 2.0, absf(camera_yaw_offset)))
	var prop_yaw := lerp_angle(peek_yaw * PEEK_PROP_TURN_FACTOR, yaw, full_facing)
	world.update_peek(prop_yaw / PEEK_PROP_TURN_FACTOR)


func event_occlusion(sprite: Sprite3D, foot: Vector3, focus: Vector3) -> float:
	if not sprite.visible or sprite.texture == null or sprite.no_depth_test:
		return 0.0
	var center := sprite.global_position
	var offset := center - focus
	if offset.length_squared() >= 16.0:
		return 0.0
	# Test camera-side depth on the floor, then overlap in the camera plane.
	var forward := Vector2(camera.basis.z.x, camera.basis.z.z).normalized()
	if Vector2(center.x - foot.x, center.z - foot.z).dot(forward) < -0.02:
		return 0.0
	var half_size := sprite.get_item_rect().size * sprite.pixel_size * 0.5
	# Multi-cell vehicles and set pieces need their full silhouette.
	if half_size.x > 1.0 or half_size.y > 1.25:
		return 0.0
	var dx := absf(offset.dot(camera.basis.x))
	var dy := absf(offset.dot(camera.basis.y))
	var top := half_size.y * camera.basis.y.y
	return 0.72 * (1.0 - smoothstep(0.12, half_size.x + 0.1, dx)) \
		* (1.0 - smoothstep(top * 0.6, top + 0.2, dy))


func update_room_visibility() -> void:
	if room_partition == null or (not room_masked and not room_mask_applied):
		return
	room_mask_applied = room_masked
	var states := static_room_events if bridge == null else live_actors.event_states
	var context := room_view_mode if room_partition.has_context else Rooms.Context.SOFT
	var peek := room_partition.update_peek(room_point, states, context) if room_masked else {}
	if room_masked:
		room_partition.bind_geometry(world, daylight.local_lights)
	room_partition.apply_geometry_mask(room_masked, peek,
		room_masked and room_partition.has_context and context == Rooms.Context.SOFT)
	if stage_vignette != null:
		stage_vignette.visible = not room_masked
	room_vignette.visible = room_masked
	for id in states:
		var actor: BridgeActors.Actor
		var sprite: Sprite3D
		var placement: Dictionary = states[id]
		if bridge == null:
			sprite = world.get_node_or_null("Event%d" % id) as Sprite3D
		else:
			actor = live_actors.events[id]
			sprite = actor.figure
			if actor.composite_root != null:
				placement = actor.composite_root.state
		var cell := Vector2i(roundi(float(placement["grid_x"])), roundi(float(placement["grid_y"])))
		var weight := room_partition.visibility(cell, room_masked, peek)
		if room_masked and room_partition.cutaway_door(cell, id):
			weight = 0.0
		if actor != null:
			actor.visible = weight > 0.001
		if sprite != null:
			if actor == null:
				sprite.visible = weight > 0.001
			sprite.transparency = 1.0 - weight
		if weight < 0.999 and world.glints.hints.has(id):
			world.glints.hints[id]["star"].hide()
	for item in daylight.local_lights:
		mask_room_light(item, peek)
	portals.mask_rooms(room_partition, room_masked, peek)


func mask_room_light(item: Dictionary, peek: Dictionary) -> void:
	var light: Light3D = item["light"]
	var definition: Dictionary = item["definition"]
	var cell := room_partition.geometry_cell(light.position)
	if not definition.has("event_id"):
		var source: Array = definition.get("cell", [])
		if source.is_empty() and definition.has("emissive"):
			source = definition["emissive"][0]["cell"]
		if source.size() >= 2:
			cell = Vector2i(source[0], source[1])
	var weight := room_partition.visibility(cell, room_masked, peek)
	light.visible = light.visible and weight > 0.001
	light.light_energy *= weight
	var emitter: Node3D = item["emitter"]
	if emitter != null:
		emitter.visible = emitter.visible and weight > 0.001
		for material: ShaderMaterial in item["materials"]:
			var energy := float(material.get_shader_parameter("energy"))
			material.set_shader_parameter("energy", energy * weight)
	var beam: MeshInstance3D = item["beam"]
	if beam != null:
		beam.visible = beam.visible and weight > 0.001
		beam.transparency = 1.0 - weight


func frame_exterior(target: Vector3, pitch: float, yaw: float, distance_value: float, fov: float) -> Array:
	var wide_orbit := smoothstep(CAMERA_PEEK_LIMIT, CAMERA_PEEK_LIMIT + 7.0, absf(camera_yaw_offset))
	var clamp_weight := (1.0 - camera_focus_blend) * (1.0 - wide_orbit)
	if is_zero_approx(clamp_weight):
		return [target, pitch]
	var viewport_size := get_viewport().get_visible_rect().size
	var half_height := tan(fov * 0.5)
	var half_width := half_height * viewport_size.x / maxf(viewport_size.y, 1.0)
	var horizontal := Vector3(sin(yaw), 0, cos(yaw))
	var right := Vector3.UP.cross(horizontal)
	var extent := Vector2(world.size)
	var lower := Vector2(-7.5, -8.0)
	var upper := extent + Vector2(6.5, 5.5)
	var plane_y := maxf(0.0, target.y - 0.85)
	for pass_index in range(2):
		var backwards := horizontal * cos(pitch) + Vector3.UP * sin(pitch)
		var up := backwards.cross(right)
		var eye := target + backwards * distance_value
		var low := Vector2.INF
		var high := -Vector2.INF
		for side in [-1.0, 1.0]:
			for height in [-1.0, 1.0]:
				var ray: Vector3 = -backwards + right * half_width * side + up * half_height * height
				var hit: Vector3 = eye + ray * (maxf(0.1, eye.y - plane_y) / maxf(0.1, -ray.y))
				low = low.min(Vector2(hit.x, hit.z))
				high = high.max(Vector2(hit.x, hit.z))
		var inward := (lower - low).max(Vector2.ZERO)
		var outward := (high - upper).max(Vector2.ZERO)
		if pass_index == 0:
			var excess := inward + outward
			pitch += deg_to_rad(minf(7.5, maxf(excess.x, excess.y) * 0.42)) * clamp_weight
		else:
			var pull := (inward - outward).limit_length(2.5) * (0.80 * clamp_weight)
			target.x += pull.x
			target.z += pull.y
	return [target, pitch]


func set_camera_peek_input(axis: float) -> void:
	camera_peek_axis = clampf(axis, -1.0, 1.0)


func preview_camera_axis() -> float:
	var axis := 0.0
	for device in Input.get_connected_joypads():
		var stick := Input.get_joy_axis(device, JOY_AXIS_RIGHT_X)
		if absf(stick) > BridgeClient.STICK_DEAD_ZONE:
			axis += signf(stick) * inverse_lerp(BridgeClient.STICK_DEAD_ZONE, 1.0, absf(stick))
	return axis


func advance_camera_peek(delta: float) -> void:
	var zoom := play_controls.zoom_axis(map_controls_available() and (bridge == null or live_view_reason.is_empty()))
	if not is_zero_approx(zoom):
		zoom_scale = clampf(zoom_scale * exp(zoom * minf(delta, 0.1) * 0.86), CAMERA_MIN_ZOOM, CAMERA_MAX_ZOOM)
	var convergence := 16.0
	var decay := exp(-convergence * delta)
	var blend := 1.0 - decay
	camera_pitch_offset = lerpf(camera_pitch_offset, pitch_offset, blend)
	camera_zoom_scale = lerpf(camera_zoom_scale, zoom_scale, blend)
	camera_focus_blend = lerpf(camera_focus_blend, 0.0 if camera_mode == CameraMode.STANDARD else 1.0, blend)
	var keyboard := float(Input.is_physical_key_pressed(KEY_E)) - float(Input.is_physical_key_pressed(KEY_Q))
	var axis := clampf(keyboard + camera_peek_axis, -1.0, 1.0)
	if is_zero_approx(axis):
		peek_recenter = false
	if not play_controls.active or peek_recenter or (bridge != null and not live_view_reason.is_empty()):
		axis = 0.0
	if capture_mode and bridge == null:
		axis = clampf(float(shot.get("peek", 0.0)) / CAMERA_PEEK_LIMIT, -1.0, 1.0)
	if warp_ui != null and warp_ui.visible:
		axis = 0.0
	if camera_mode == CameraMode.FREE:
		var turn := axis * CAMERA_ORBIT_SPEED * delta
		var drag := wrapf(free_yaw - camera_yaw_offset, -180.0, 180.0)
		free_yaw = wrapf(free_yaw + turn, -180.0, 180.0)
		camera_yaw_offset = wrapf(camera_yaw_offset + turn + drag * blend, -180.0, 180.0)
		return
	var target := axis * CAMERA_PEEK_LIMIT
	var displacement := camera_yaw_offset - target
	var motion := camera_yaw_velocity + convergence * displacement
	# A return from free orbit eases back into the peek range.
	var limit := maxf(CAMERA_PEEK_LIMIT, absf(camera_yaw_offset))
	camera_yaw_offset = clampf(target + (displacement + motion * delta) * decay, -limit, limit)
	camera_yaw_velocity = (camera_yaw_velocity - convergence * motion * delta) * decay


func set_camera_mode(mode: CameraMode) -> void:
	camera_mode = mode
	camera_yaw_velocity = 0.0
	peek_recenter = mode == CameraMode.STANDARD
	last_peek_key = KEY_NONE
	free_yaw = camera_yaw_offset if mode == CameraMode.FREE else 0.0
	match mode:
		CameraMode.STANDARD:
			pitch_offset = 0.0
			zoom_scale = 1.0
		CameraMode.OVERHEAD:
			pitch_offset = 24.0
			zoom_scale = 1.12
		CameraMode.FREE:
			pitch_offset = camera_pitch_offset
	if overlay != null:
		overlay.show_camera(CAMERA_MODE_NAMES[mode])


func cycle_camera_mode() -> void:
	set_camera_mode(posmod(camera_mode + 1, CAMERA_MODE_NAMES.size()) as CameraMode)


func start_live(port: int, verify: bool, verify_menu: bool) -> void:
	get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	if not capture_mode:
		get_window().min_size = Vector2i(640, 480)
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED if capture_mode else DisplayServer.VSYNC_ENABLED)
	Engine.max_fps = 0
	get_window().title = "囧魂"
	stream = PortalStream.new()
	stream.setup(game_dir, export_dir, pack_dir, pack)
	add_child(stream)
	bridge = BridgeClient.new(port)
	var capabilities: Variant = pack.get("capabilities", {})
	if capabilities is Dictionary:
		bridge.send_capabilities(capabilities)
	bridge.time_cycle_requested.connect(cycle_time)
	if capture_mode:
		get_window().focus_exited.connect(bridge.clear_keys)
	else:
		play_controls.attach(get_window(), bridge)
	Input.joy_connection_changed.connect(bridge.joy_connection_changed)
	overlay = BridgeOverlay.new()
	add_child(overlay)
	overlay.setup(game_dir)
	# Keep a stalled bridge visible even above the transfer curtain and warp UI.
	var notices := CanvasLayer.new()
	notices.layer = 31
	add_child(notices)
	bridge_notice = Label.new()
	overlay.label_style(bridge_notice, 20, BridgeOverlay.INK)
	bridge_notice.add_theme_stylebox_override("normal", overlay.speed_badge.get_theme_stylebox("panel"))
	bridge_notice.hide()
	notices.add_child(bridge_notice)
	bridge_notice.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	bridge_notice.grow_horizontal = Control.GROW_DIRECTION_BOTH
	bridge_notice.position.y = 24
	last_packet_at = Time.get_ticks_msec()
	battle_ui = BattleUI.new()
	add_child(battle_ui)
	battle_ui.setup(game_dir, export_dir, overlay.font)
	if verify or verify_menu:
		opening_check = OpeningCheck.new()
		add_child(opening_check)
		opening_check.setup(self, capture_dir, verify_menu)


func process_live(delta: float) -> void:
	var pending_id := int(live.get("map_id", 0))
	var hint := int(live.get("nearby_map", 0))
	if pending_id != map_id:
		hint = pending_id if live.has("player") and live.get("classic") != "map" and not is_classic_map(pending_id) else 0
	stream.poll(hint, time_state, live.get("player", {}))
	for packet in bridge.poll():
		last_packet_at = Time.get_ticks_msec()
		var metadata: Dictionary = packet["state"]
		if warp_check != null:
			warp_check.observe(metadata)
		if opening_check != null:
			opening_check.observe_packet(metadata)
		var frames: Array[Image] = []
		var protected_map := hd_map_view(metadata)
		var windows: Array = metadata.get("windows", [])
		if (not protected_map or not windows.is_empty()) and (force_classic or not metadata.get("curtain", false)) \
				and (force_classic or not metadata.get("battle") is Dictionary):
			frames = BridgeClient.decode_frames(metadata, packet["pixels"])
		match metadata["kind"]:
			"curtain":
				warp_curtain = warp_curtain or bool(metadata.get("warp", false))
				if not force_classic or warp_curtain:
					curtain_pending = true
					frozen = false
					overlay.finish_transition()
					overlay.close_curtain()
			"freeze":
				if not frames.is_empty():
					overlay.set_classic_frame(frames[0])
					frozen = true
			"transition":
				if not frames.is_empty():
					overlay.start_transition(frames, metadata)
					frozen = true
			"state":
				curtain_pending = false
				warp_curtain = false
				overlay.set_windows(windows, frames[0] if not windows.is_empty() and not frames.is_empty() else null)
				if not protected_map and not frames.is_empty() and windows.is_empty():
					overlay.set_classic_frame(frames[0])
					classic_frame_seq = int(metadata["seq"])
				elif frozen and metadata.get("classic") != "transition":
					overlay.finish_transition()
				frozen = not protected_map and metadata.get("classic") == "transition"
				apply_live(metadata)
				var battle_ack := battle_ui.observe(metadata)
				if battle_ack > 0:
					bridge.send("battle_ack", {"id": battle_ack})
				var received := overlay.enqueue_toasts(metadata.get("toasts", []))
				if received > 0:
					bridge.send("toast_ack", {"id": received})
	var silence := Time.get_ticks_msec() - last_packet_at
	bridge_notice.visible = silence >= 5000
	if bridge_notice.visible:
		bridge_notice.text = ("原版游戏已 %d 秒未响应，正在等待恢复…" % floori(silence / 1000.0)
			if bridge.connected else "与原版游戏的连接已中断，正在重新连接…")
	var reason: Variant = live.get("classic")
	if not bridge.connected:
		curtain_pending = false
		battle_ui.observe({})
	else:
		warp_ui.retry_debug()
	var menu_state: Variant = live.get("menu") if bridge.connected else null
	var in_battle := live.get("battle") is Dictionary
	var native_battle := battle_ui.show_native(bridge.connected and in_battle and (reason == null or not force_classic))
	if world != null:
		world.visible = not in_battle
	var have_world := bridge.connected and live_actors != null and map_id == int(live.get("map_id", 0))
	var protected_map := hd_map_view(live)
	var hold_curtain: bool = warp_curtain or (not force_classic and (curtain_pending or live.get("curtain", false) or (protected_map and (
		not have_world or reason != null or not live.has("player")))))
	if hold_curtain:
		live_view_reason = "loading"
	elif native_battle or protected_map or (have_world and live.get("scene") == "Scene_Map" and reason == null):
		live_view_reason = ""
	elif frozen:
		live_view_reason = "transition"
	elif not bridge.connected:
		live_view_reason = "connecting"
	elif menu_state is Dictionary:
		live_view_reason = "menu"
	elif reason != null:
		live_view_reason = str(reason)
	else:
		live_view_reason = "connecting" if live.is_empty() else "map"
	var menu := live_view_reason == "menu"
	var menu_world: bool = menu and have_world and menu_state.get("backdrop", false)
	menu_blend = lerpf(menu_blend, 1.0 if menu_world else 0.0, 1.0 - exp(-delta * 19.0))
	var rate := float(live.get("fps", 40)) / 40.0 if in_battle else float(live.get("speed", 1.0))
	if native_battle:
		overlay.menu_ui.update_view({}, rate, false)
		overlay.show_classic(false, false, false, false)
	else:
		if live_view_reason.is_empty():
			compose_live(delta)
		elif menu_world:
			camera.h_offset = 0.0
			daylight.advance(delta)
			place_camera(delta)
			update_room_visibility()
		elif not menu and not hold_curtain:
			overlay.advance_classic()
		overlay.show_classic(not protected_map and not live_view_reason.is_empty() and not menu and not hold_curtain,
			menu, menu_world, not hold_curtain)
		overlay.menu_ui.update_view(menu_state if menu else {}, rate, menu_world)
	overlay.update_curtain(hold_curtain, native_battle or protected_map, delta)
	overlay.update_badges(rate, delta, rate != current_speed)
	overlay.update_toasts(delta)
	current_speed = rate
	if opening_check != null:
		opening_check.observe_view()


func hd_map_view(metadata: Dictionary) -> bool:
	return (not force_classic and metadata.get("scene") == "Scene_Map" and metadata.get("classic") not in ["bridge", "map"]
		and not is_classic_map(int(metadata.get("map_id", 0))))


func apply_live(metadata: Dictionary) -> void:
	if int(metadata["map_id"]) != int(live.get("map_id", 0)):
		overlay.clear_map_pictures()
	live = metadata
	warp_ui.sync_debug(metadata.get("debug", {}))
	var current := warp_map_id()
	if warp_ui.visible and warp_ui.current != current:
		warp_ui.current = current
		warp_ui.queue_redraw()
	if metadata["scene"] != "Scene_Map" or not metadata.has("player"):
		return
	var id := int(metadata["map_id"])
	if failed_map != id:
		failed_map = 0
	if is_classic_map(id) or metadata.get("classic") == "map":
		bridge.report_rendered_map(0)
		return
	var changed_map := map_id != id
	var fast_arrival := changed_map and not force_classic and stream.ready_for(id) and bool(metadata.get("arrival_ready", false))
	if changed_map:
		if hd_map_view(metadata):
			overlay.close_curtain()
		bridge.report_rendered_map(0)
		if (failed_map == id and Time.get_ticks_msec() < retry_map_at) or not FileAccess.file_exists(export_dir.path_join("map_%03d/map.json" % id)):
			return
		# An unexpected portal or debug warp may beat the prediction. Keep
		# polling the bridge instead of blocking a frame on a cold build.
		if map_id > 0 and not stream.ready_for(id) and stream.failed != id:
			return
		if not load_map(id):
			failed_map = id
			retry_map_at = Time.get_ticks_msec() + 500
			return
		failed_map = 0
	if live_actors == null or map_id != id:
		return
	var epoch := int(metadata["epoch"])
	var snap := changed_map or epoch != live_epoch
	if room_partition != null and not snap and not live_actors.player.state.is_empty():
		var previous := live_actors.player.state
		var next: Dictionary = metadata["player"]
		var travel := Vector2(float(next["grid_x"]) - float(previous["grid_x"]), float(next["grid_y"]) - float(previous["grid_y"]))
		snap = travel.length_squared() > Rooms.TELEPORT_DISTANCE * Rooms.TELEPORT_DISTANCE
	live_actors.apply(metadata, snap)
	if snap:
		follow_offset = live_follow_position()
		if room_partition != null:
			room_partition.reset()
	live_epoch = epoch
	# A fully populated post-transfer snapshot can be displayed on this
	# frame. The normal acknowledgement still establishes the next delta base.
	if fast_arrival:
		metadata["classic"] = null
		metadata["curtain"] = false
		overlay.close_curtain(true)
	bridge.report_rendered_map(id)


func live_follow_position() -> Vector3:
	var actor := live_actors.player
	var position := actor.position
	var point := Vector2(position.x, position.z)
	var extent := Vector2(world.size)
	var inset := extent * 0.11
	inset = inset.min(Vector2(1.45, 1.8))
	var aim := point.clamp(inset, extent - inset)
	return Vector3(aim.x, position.y + maxf(0.54, actor.figure.position.y), aim.y)


func compose_live(delta: float) -> void:
	live_actors.advance(delta)
	follow_offset = follow_offset.lerp(live_follow_position(), 1.0 - exp(-delta * 17.0))
	daylight.update_event_lights(live_actors.events)
	daylight.advance(delta)
	var screen: Dictionary = live["screen"]
	camera.h_offset = float(screen["shake"]) * 0.035
	place_camera(delta)
	world.update_glints(loot_glints_enabled, live_actors.events)
	update_room_visibility()
	overlay.update_screen(screen, delta)
	overlay.update_pictures(live["pictures"])
	var message: Variant = live.get("message")
	var anchor := Vector2.INF
	if message is Dictionary and message.get("target") is Dictionary:
		var actor := live_actors.speaker(message["target"])
		if actor != null and actor.figure.is_visible_in_tree():
			var head := actor.head()
			if not camera.is_position_behind(head):
				anchor = camera.unproject_position(head)
	overlay.update_message(message if message is Dictionary else {}, anchor)
	overlay.update_windows()


func setup_warp_ui(font: Font) -> void:
	setup_room_view_control()
	var entries: Array = XP.read_json(export_dir.path_join("maps_index.json"), true).get("maps", [])
	portals.index_maps(entries)
	if bridge == null or entries.is_empty():
		var by_id := {}
		for entry: Dictionary in entries:
			by_id[int(entry["map_id"])] = entry
		var exported: Array = []
		for folder in DirAccess.get_directories_at(export_dir):
			if not folder.begins_with("map_") or not folder.trim_prefix("map_").is_valid_int():
				continue
			var id := int(folder.trim_prefix("map_"))
			var path := export_dir.path_join(folder).path_join("map.json")
			if not FileAccess.file_exists(path):
				continue
			var entry: Dictionary = by_id.get(id, {})
			if entry.is_empty():
				var data := XP.read_json(path, true)
				if data.is_empty():
					continue
				var tileset: Dictionary = data.get("tileset", {})
				entry = {
					"map_id": id, "name": data.get("name", ""), "tileset_id": tileset.get("id", 0),
					"tileset_name": tileset.get("name", ""), "classic_only": is_classic_map(id),
				}
			exported.append(entry)
			if bridge == null:
				preview_maps.append(id)
		entries = exported
		entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["map_id"]) < int(b["map_id"]))
		preview_maps.sort()
	warp_layer = CanvasLayer.new()
	warp_layer.layer = 30
	add_child(warp_layer)
	var copy := BackBufferCopy.new()
	copy.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	warp_layer.add_child(copy)
	var glass := ColorRect.new()
	var material := ShaderMaterial.new()
	material.shader = BridgeOverlay.MENU_BACKDROP
	glass.material = material
	glass.mouse_filter = Control.MOUSE_FILTER_IGNORE
	warp_layer.add_child(glass)
	glass.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	warp_ui = WarpUI.new()
	warp_layer.add_child(warp_ui)
	warp_ui.setup(font, entries, bridge == null, pack.get("landmarks", {}))
	warp_ui.travel_requested.connect(travel_to_map)
	warp_ui.close_requested.connect(close_warp)
	warp_ui.debug_changed.connect(update_warp_debug)
	if bridge != null:
		bridge.session_started.connect(warp_ui.replay_debug)
	Input.joy_connection_changed.connect(play_controls.clear_device)
	warp_layer.hide()


func toggle_warp() -> void:
	if warp_ui.visible:
		close_warp()
		return
	if bridge != null:
		bridge.clear_keys()
	play_controls.cancel_singles()
	warp_layer.show()
	warp_ui.open(warp_map_id())


func warp_map_id() -> int:
	if bridge == null:
		return map_id
	return 0 if live.get("scene") == "Scene_Title" else int(live.get("map_id", 0))


func close_warp() -> void:
	warp_ui.dismiss()
	warp_layer.hide()


func travel_to_map(destination: int) -> void:
	if bridge != null and bridge.connected:
		if not warp_ui.intent.has("free_roam"):
			warp_ui.set_debug("free_roam", true)
		bridge.send("warp", {"map_id": destination})
	elif bridge != null:
		warp_ui.message = "正在连接游戏，请稍后重试"
		warp_ui.queue_redraw()
		return
	elif not load_map(destination):
		warp_ui.message = "无法读取地图 %03d" % destination
		warp_ui.queue_redraw()
		return
	close_warp()


func update_warp_debug(key: String, enabled: bool, req_seq: int) -> void:
	if bridge != null:
		bridge.send("debug", {"key": key, "enabled": enabled, "req_seq": req_seq})
	elif key == "noclip" and walker != null:
		walker.noclip = enabled


func map_controls_available() -> bool:
	if not play_controls.active or warp_ui == null or warp_ui.visible:
		return false
	if bridge == null:
		return ready_to_walk and not capture_mode
	return bridge.connected and live.get("scene") == "Scene_Map" and live_view_reason in ["", "manual", "map"] \
		and not live.get("message") is Dictionary and not live.get("battle") is Dictionary \
		and not live.get("menu") is Dictionary and not warp_curtain and not curtain_pending


func step_map(direction: int) -> bool:
	if not map_controls_available() or not warp_ui.debug_enabled("free_roam"):
		return false
	# Use the full F6 catalog even if the previous search was filtered.
	var ids := warp_ui.by_id.keys()
	ids.sort()
	var at := ids.find(warp_map_id())
	if at < 0 or ids.size() < 2:
		return false
	if bridge != null:
		bridge.clear_keys()
	travel_to_map(ids[posmod(at + direction, ids.size())])
	return true


func route_joy_shortcut(event: InputEventJoypadButton) -> bool:
	# Only explicit free roam can change maps. Menus keep L/R paging.
	if event.pressed:
		if event.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			return step_map(1)
		if event.button_index == JOY_BUTTON_LEFT_SHOULDER:
			return step_map(-1)
	match play_controls.shortcut(event, warp_ui.visible):
		"":
			return false
		"warp":
			toggle_warp()
		"classic":
			if bridge != null:
				toggle_classic()
		"menu":
			if bridge != null:
				bridge.set_buttons("start_shortcut", ["B"])
				bridge.set_buttons("start_shortcut", [])
	return true


func setup_room_view_control() -> void:
	room_view_config.load(ROOM_VIEW_CONFIG)
	var saved: Variant = room_view_config.get_value("indoor", "neighbor_view", "soft")
	room_view_mode = maxi(0, ROOM_VIEW_KEYS.find(saved)) as Rooms.Context


func room_control_available() -> bool:
	return room_masked and room_partition.has_context and not warp_ui.visible and (bridge == null or (
		live_view_reason.is_empty() and live.get("scene") == "Scene_Map" and live.get("message") == null
		and not overlay.black_curtain.visible))


func cycle_room_view() -> void:
	room_view_mode = ((int(room_view_mode) + 1) % ROOM_VIEW_KEYS.size()) as Rooms.Context
	room_view_config.set_value("indoor", "neighbor_view", ROOM_VIEW_KEYS[room_view_mode])
	if room_view_config.save(ROOM_VIEW_CONFIG) != OK:
		push_warning("Could not save the indoor view preference.")
	if overlay != null:
		overlay.show_camera(ROOM_VIEW_NAMES[room_view_mode])


func _input(event: InputEvent) -> void:
	if not play_controls.allows(event):
		return
	if event is InputEventKey and warp_ui != null and room_control_available() \
			and (event.physical_keycode == KEY_H or event.keycode == KEY_H):
		if event.pressed and not event.echo:
			cycle_room_view()
		get_viewport().set_input_as_handled()
		return
	if warp_ui != null:
		if event is InputEventKey and (event.physical_keycode == KEY_F6 or event.keycode == KEY_F6):
			if event.pressed and not event.echo:
				toggle_warp()
			get_viewport().set_input_as_handled()
			return
		if event is InputEventJoypadMotion:
			var camera_enabled := map_controls_available() and (bridge == null or live_view_reason.is_empty())
			var action := play_controls.camera_motion(event, camera_enabled)
			if not action.is_empty():
				if action == "cycle":
					cycle_camera_mode()
				elif action == "reset":
					set_camera_mode(CameraMode.STANDARD)
				get_viewport().set_input_as_handled()
				return
		if event is InputEventJoypadButton and route_joy_shortcut(event):
			get_viewport().set_input_as_handled()
			return
		if warp_ui.visible:
			# Panel shortcuts reach _input before the focused LineEdit's GUI input.
			if warp_ui.route(event):
				get_viewport().set_input_as_handled()
			return
	if bridge != null and (event is InputEventJoypadButton or event is InputEventJoypadMotion):
		if bridge.joy(event, live_view_reason.is_empty() and live.get("scene") == "Scene_Map"):
			get_viewport().set_input_as_handled()
		return
	var camera_active: bool = (ready_to_walk and not capture_mode) or (bridge != null and live_view_reason.is_empty() and live.get("scene") == "Scene_Map")
	if camera_active and camera_input(event):
		if bridge != null and event is InputEventKey and not event.pressed and bridge.active_keys.has("key/%d" % event.physical_keycode):
			bridge.key(event)
		get_viewport().set_input_as_handled()
		return
	if bridge == null or not event is InputEventKey:
		return
	match event.physical_keycode:
		KEY_F3:
			if event.pressed and not event.echo:
				toggle_classic()
			get_viewport().set_input_as_handled()
		KEY_F7:
			if event.pressed and not event.echo:
				bridge.send("unstick", {"req_seq": warp_ui.request_unstick()})
			get_viewport().set_input_as_handled()
		KEY_N, KEY_TAB:
			if event.pressed and not event.echo:
				cycle_time()
			get_viewport().set_input_as_handled()
		_:
			if bridge.key(event):
				get_viewport().set_input_as_handled()


func toggle_classic() -> void:
	force_classic = not force_classic
	bridge.request_classic(force_classic)
	if hd_map_view(live):
		overlay.close_curtain()


func cycle_time() -> void:
	time_state = (time_state + 1) % TIME_NAMES.size()
	if daylight != null:
		daylight.set_state(time_state)
	if overlay != null:
		overlay.show_time(time_state)


func camera_input(event: InputEvent) -> bool:
	if event is InputEventKey:
		return camera_key(event)
	if event is InputEventMouseMotion and (event.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0:
		if not event.relative.is_zero_approx():
			if camera_mode != CameraMode.FREE:
				set_camera_mode(CameraMode.FREE)
			free_yaw = wrapf(free_yaw - event.relative.x * CAMERA_DRAG_SENSITIVITY, -180.0, 180.0)
			var base_pitch := float(shot["pitch"])
			pitch_offset = clampf(pitch_offset + event.relative.y * CAMERA_DRAG_SENSITIVITY,
				CAMERA_MIN_PITCH - base_pitch, CAMERA_MAX_PITCH - base_pitch)
		return true
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_MIDDLE:
				if event.pressed:
					cycle_camera_mode()
				return true
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					var steps: float = event.factor if event.factor > 0.0 else 1.0
					var direction := -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
					zoom_scale = clampf(zoom_scale * pow(CAMERA_ZOOM_STEP, steps * direction), CAMERA_MIN_ZOOM, CAMERA_MAX_ZOOM)
				return true
	return false


func camera_key(event: InputEventKey) -> bool:
	var key := event.physical_keycode if event.physical_keycode != KEY_NONE else event.keycode
	if key not in [KEY_C, KEY_Q, KEY_E, KEY_R, KEY_V]:
		return false
	if not event.pressed or event.echo:
		return true
	match key:
		KEY_C:
			cycle_camera_mode()
		KEY_Q, KEY_E:
			if camera_mode != CameraMode.FREE:
				var now := Time.get_ticks_msec()
				peek_recenter = key == last_peek_key and now - last_peek_press < 285
				last_peek_key = key
				last_peek_press = now
		KEY_R:
			set_camera_mode(CameraMode.STANDARD)
		KEY_V:
			loot_glints_enabled = not loot_glints_enabled
	return true


func _unhandled_key_input(event: InputEvent) -> void:
	if capture_mode or not ready_to_walk or warp_ui.visible or not event is InputEventKey or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_N, KEY_TAB:
			cycle_time()
		KEY_F2:
			preview_panel.visible = not preview_panel.visible
			if preview_panel.visible and preview.texture == null:
				load_preview()
		KEY_PAGEUP, KEY_PAGEDOWN:
			if not preview_maps.is_empty():
				var at := preview_maps.find(map_id)
				var step := -1 if event.physical_keycode == KEY_PAGEUP else 1
				travel_to_map(preview_maps[posmod(at + step, preview_maps.size())])
		_:
			var index := int(event.physical_keycode) - KEY_1
			var preview_maps: Array = pack.get("maps", [])
			if index >= 0 and index < preview_maps.size() and int(preview_maps[index]) != map_id:
				load_map(int(preview_maps[index]))


func build_hud(show_hud: bool) -> void:
	hud = CanvasLayer.new()
	status = Label.new()
	preview_panel = PanelContainer.new()
	preview = TextureRect.new()
	hud.layer = 10
	hud.visible = show_hud
	add_child(hud)
	var canvas := Control.new()
	canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(canvas)
	canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := PanelContainer.new()
	panel.position = Vector2(22, 20)
	panel.add_theme_stylebox_override("panel", panel_style())
	canvas.add_child(panel)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 4)
	panel.add_child(rows)
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei UI", "Microsoft YaHei", "Noto Sans CJK SC"])
	status.add_theme_font_override("font", font)
	status.add_theme_font_size_override("font_size", 16)
	rows.add_child(status)
	preview_panel.add_theme_stylebox_override("panel", panel_style())
	canvas.add_child(preview_panel)
	preview_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	preview_panel.offset_left = -326
	preview_panel.offset_right = -22
	preview_panel.offset_top = 20
	preview_panel.offset_bottom = 259
	preview_panel.visible = false
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	preview_panel.add_child(preview)


func panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.061, 0.09, 0.11, 0.89)
	style.border_color = Color(0.78, 0.84, 0.85, 0.30)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.content_margin_left = 13
	style.content_margin_right = 13
	style.content_margin_top = 8
	style.content_margin_bottom = 9
	return style


func update_status() -> void:
	status.text = "%s   ·   (%d, %d)   ·   %s   ·   %s" % [map_data["name"], walker.cell.x, walker.cell.y,
		TIME_NAMES[time_state], CAMERA_MODE_NAMES[camera_mode]]


func load_preview() -> void:
	var source := Image.new()
	var path := export_dir.path_join("map_%03d/composite_f0.png" % map_id)
	if source.load(path) == OK:
		preview.texture = ImageTexture.create_from_image(source)


func capture_all() -> void:
	var result := DirAccess.make_dir_recursive_absolute(capture_dir)
	if result != OK:
		fail("Cannot create capture directory: " + capture_dir)
		return
	var output := DirAccess.open(capture_dir)
	if output == null:
		fail("Cannot open capture directory: " + capture_dir)
		return
	for capture in pack["captures"]:
		var filename: String = capture["file"]
		if filename != filename.validate_filename() or not filename.ends_with(".png") or output.is_link(filename):
			fail("Invalid capture file: " + filename)
			return
		var id := int(capture["map_id"])
		follow_offset = Vector3.ZERO
		capture_unclamped = bool(capture.get("unclamped_camera", false))
		capture_room_id = 0 if capture_unclamped else int(capture.get("room_id", 0))
		capture_camera = capture.get("camera", {}).duplicate()
		time_state = Daylight.STATES.find(capture["state"])
		if time_state < 0 or (map_id != id and not load_map(id)):
			fail("Unable to load capture " + filename)
			return
		daylight.set_state(time_state, true)
		var karin := Walker.is_karin(world)
		# Panoramic Karin captures default to the summit instead of the climb.
		var default_cell: Array = [11, 18] if karin else layout["spawn"]
		var cell := XP.grid(capture.get("cell", default_cell))
		if room_partition != null:
			room_partition.reset()
		if capture_room_id != 0:
			if room_partition == null or not room_partition.rooms.has(capture_room_id):
				fail("Unknown room %d on map %03d for %s" % [capture_room_id, id, filename])
				return
			if not capture.has("cell") or room_partition.floor_rooms.get(cell) != capture_room_id:
				cell = room_partition.rooms[capture_room_id]["anchor"]
		walker.teleport(cell)
		shot = pack["camera"].duplicate()
		shot.merge(layout["camera"], true)
		if capture.has("cell") and not capture_camera.has("target") and not karin:
			shot["target"] = [walker.position.x, walker.position.y + 0.85, walker.position.z - 0.7]
		if capture.get("pose") == "occlusion":
			var test: Dictionary = layout["occlusion_capture"]
			var offset := Vector2(test["offset"][0], test["offset"][1])
			walker.teleport(XP.grid(test["cell"]), offset)
			capture_camera.merge(test["camera"], true)
		if capture.has("yaw"):
			capture_camera["yaw"] = capture["yaw"]
		daylight.advance(0.0)
		place_camera()
		world.update_glints(loot_glints_enabled and bool(shot.get("loot_glints", true)))
		update_room_visibility()
		if room_masked:
			print("Map %03d room %d camera distance %.2f, fov %.1f, yaw %.1f"
				% [id, room_partition.active_room, camera_distance, camera.fov, float(shot["yaw"])])
		if not await save_frame(filename, int(capture.get("settle_frames", 48))):
			return
	get_tree().quit(0)


func verify_live_smoke(target: int) -> void:
	var first_seq := -1
	while true:
		if (map_id == target and live.get("scene") == "Scene_Map" and live.has("player")
				and live_view_reason.is_empty() and not overlay.black_curtain.visible):
			var seq := int(live["seq"])
			if first_seq < 0:
				first_seq = seq
			elif seq >= first_seq + 12:
				break
		else:
			first_seq = -1
		await get_tree().process_frame
	if not await save_frame("live_map.png", 8):
		return
	if map_id != target or live.get("scene") != "Scene_Map" or not live_view_reason.is_empty():
		fail("Live smoke view changed during capture.")
		return
	var report := FileAccess.open(capture_dir.path_join("smoke_verification.json"), FileAccess.WRITE)
	if report == null:
		fail("Cannot write live smoke report.")
		return
	report.store_string(JSON.stringify({
		"passed": true, "game_id": pack["game_id"], "map_id": target, "seq": int(live["seq"]),
		"renderer": RenderingServer.get_current_rendering_method(),
	}, "  ") + "\n")
	report.close()
	get_tree().quit()


func save_frame(filename: String, settle_frames: int = 48, directory: String = "") -> bool:
	for frame in range(settle_frames):
		await RenderingServer.frame_post_draw
	var image: Image
	for attempt in range(24):
		image = get_viewport().get_texture().get_image()
		if image != null and not image.is_empty() and image.get_size() == CAPTURE_SIZE:
			break
		await RenderingServer.frame_post_draw
	if image == null or image.is_empty() or image.get_size() != CAPTURE_SIZE:
		var actual := "empty" if image == null or image.is_empty() else str(image.get_size())
		fail("The viewport rendered %s instead of 1280 × 720 for %s" % [actual, filename])
		return false
	image.convert(Image.FORMAT_RGB8)
	var path := (capture_dir if directory.is_empty() else directory).path_join(filename)
	var stage := path + ".tmp-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	if image.save_png(stage) != OK or DirAccess.rename_absolute(stage, path) != OK:
		if FileAccess.file_exists(stage):
			DirAccess.remove_absolute(stage)
		fail("Could not write " + path)
		return false
	print("Saved %s (%d × %d)" % [path, image.get_width(), image.get_height()])
	return true
