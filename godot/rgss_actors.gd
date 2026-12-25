extends Node3D

const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const Composites = preload("res://xp_composite_events.gd")

const Walker = preload("res://walker.gd")
const FAR_EVENT_RADIUS_SQ := 24.0 * 24.0

class Actor extends Node3D:
	var figure := Sprite3D.new()
	var state: Dictionary
	var skin := ""
	var sheet: Image
	var from: Vector3
	var to: Vector3
	var initialized := false
	var layout: Dictionary
	var base_cell := Vector2i(-1, -1)
	var frame_used_top: Dictionary = {}
	var contact: Sprite3D
	var start_jump := 0.0
	var end_jump := 0.0
	var current_jump := 0.0
	var motion_elapsed := 0.0
	var culled := false
	var on_wall := false
	var material_state := ""
	var billboard := false
	var bed_pose := false
	var flat := false
	var aerial_pose: Dictionary = {}
	var composite_root: Actor
	var composite_members: Array[Actor] = []
	var composite_bounds := AABB()

	func _ready() -> void:
		figure.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		figure.shaded = true
		figure.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
		add_child(figure)

	func prepare_skin(stage: World, graphic: String, tile: int, hue: int) -> void:
		var identity := "%s/%d/%d" % [graphic, hue, tile]
		if identity != skin:
			skin = identity
			frame_used_top.clear()
			sheet = null
			figure.texture = null
			figure.hframes = 1
			figure.vframes = 1
			if tile >= XP.TILESET_START:
				sheet = stage.assets.tile(tile)
				if sheet != null:
					figure.texture = ImageTexture.create_from_image(sheet)
			elif not graphic.is_empty():
				figure.texture = stage.assets.character(graphic, hue)
				if figure.texture != null:
					sheet = stage.assets.named_image("Characters", graphic)
					figure.hframes = 4
					figure.vframes = 4


	func sample(stage: World, next: Dictionary, snap: bool, pixels := Vector2.ZERO, layer := 0, pose: Dictionary = {}) -> void:
		state = next
		bed_pose = not pose.is_empty()
		var graphic: String = state["character_name"]
		var tile := int(state["tile_id"])
		var deck := state.has("page_index") and stage.is_event_deck(tile)
		var fixed := false
		var mounted := false
		var wall_step := 0.0
		if composite_root == null:
			var foot := Vector2(state["grid_x"], state["grid_y"]) + Vector2(0.5, 0.5)
			var grounded := stage.actor_surface_point(foot) + Vector3.UP * 0.024
			if deck:
				grounded.y = stage.event_deck_height(Vector2i(foot.floor()))
			var placement := layout
			if placement.is_empty() and foot == Vector2(base_cell) + Vector2(0.5, 0.5):
				placement = stage.fixture_placement(base_cell, graphic)
			fixed = placement.has("position") and foot == Vector2(base_cell) + Vector2(0.5, 0.5)
			if fixed:
				grounded = XP.vec3(placement["position"])
				wall_step = float(placement.get("wall_step", 0.0))
				mounted = wall_step > 0.0 or absf(grounded.y - stage.ground_height(foot)) > 0.2
			if Walker.is_karin(stage):
				on_wall = Walker.on_tower_wall(foot)
				grounded = Walker.tower_actor_point(grounded)
			end_jump = maxf(0.0, float(state["jump_height"]) / XP.TILE)
			start_jump = end_jump if snap or not initialized else current_jump
			to = grounded + Vector3.UP * end_jump
			from = to if snap or not initialized else position
			position = from
			initialized = true
		else:
			align_to_root()
		prepare_skin(stage, graphic, tile, int(state["character_hue"]))
		var was_flat := flat
		flat = deck or (state.has("page_index") and tile < XP.TILESET_START and composite_root == null and stage.is_ground_event(graphic))
		if was_flat and not flat and not culled:
			figure.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
		var top := bool(state["always_on_top"]) and not flat
		var lift := 0.0
		if not aerial_pose.is_empty() and state.get("page_index") == aerial_pose["page_index"] \
				and graphic == aerial_pose["character_name"] and state.get("through", false):
			lift = float(aerial_pose["height"])
		var opacity := float(state["opacity"]) / 255.0
		figure.visible = figure.texture != null and opacity > 0.0 and not state["transparent"]
		if tile >= XP.TILESET_START and stage.rules_by_id.get(tile, {}).get("projection") == "void":
			figure.visible = false
		if state.has("page_index") and state["page_index"] == null:
			figure.visible = false
		var grid_cell := Vector2i(roundi(float(state["grid_x"])), roundi(float(state["grid_y"])))
		if state.has("page_index") and stage.layout["space"] == "interior" and stage.cutout.has(grid_cell) and not fixed and not deck:
			figure.visible = false
		figure.modulate.a = opacity
		figure.no_depth_test = top
		figure.render_priority = (10 if top else 0) + mini(layer, 9)
		figure.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD if opacity >= 1.0 and not top else SpriteBase3D.ALPHA_CUT_DISABLED
		figure.alpha_scissor_threshold = 0.5
		billboard = not composite_members.is_empty() or (not on_wall and not fixed and tile < XP.TILESET_START)
		if composite_root != null:
			billboard = composite_root.billboard
		if bed_pose or flat:
			billboard = false
		# Opaque spans must write depth or the lens focuses on the panorama through them.
		var mode := "top" if top else ("opaque" if opacity >= 1.0 and (deck or not flat) else "translucent")
		var appearance := "%s/%s/%s" % [skin, billboard, mode]
		if material_state != appearance and figure.texture != null:
			XP.set_actor_material(figure, billboard, mode)
			material_state = appearance
		var pixel_size := float(layout.get("scale", 1.0)) / XP.TILE if composite_root == null else composite_root.figure.pixel_size
		figure.pixel_size = pixel_size
		if figure.texture != null:
			XP.place_actor_figure(figure, Vector3.ZERO, pixel_size, pixels)
			if wall_step > 0.0:
				stage.fit_wall_event(figure, wall_step)
			else:
				figure.scale.y = 1.0
			figure.position.y += lift
			figure.rotation.x = deg_to_rad(float(pose.get("pitch", 0.0)))
			if flat:
				stage.place_ground_event(figure)
			elif bed_pose:
				figure.position = XP.vec3(pose["offset"])
			figure.material_override.render_priority = figure.render_priority
			if figure.hframes == 4:
				var row := maxi(0, [2, 4, 6, 8].find(int(state["direction"])))
				figure.frame_coords = Vector2i(clampi(int(state["pattern"]), 0, 3), row)

		var ground_character := figure.visible and not top and not bed_pose and not graphic.is_empty() and tile < XP.TILESET_START
		if flat or mounted or lift > 0.0 or composite_root != null:
			ground_character = false
		if ground_character and contact == null:
			contact = Walker.contact_shadow()
			add_child(contact)
		if contact != null:
			contact.visible = ground_character
		update_contact(start_jump)

	func fade_event(fade: float) -> void:
		if state.is_empty() or figure.texture == null or flat or figure.no_depth_test:
			return
		var alpha := float(state["opacity"]) / 255.0 * (1.0 - fade)
		if not is_equal_approx(figure.modulate.a, alpha):
			var mode := "translucent" if alpha < 1.0 else "opaque"
			var appearance := "%s/%s/%s" % [skin, billboard, mode]
			if material_state != appearance:
				XP.set_actor_material(figure, billboard, mode)
				material_state = appearance
			figure.modulate.a = alpha

	func align_to_root() -> void:
		position = composite_root.position
		if culled != composite_root.culled:
			set_distance_culled(composite_root.culled)

	func set_distance_culled(value: bool) -> void:
		culled = value
		figure.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if culled or flat else GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED

	func update_contact(height: float) -> void:
		current_jump = height
		if contact == null or not contact.visible:
			return
		Walker.place_contact(contact, on_wall, height, figure.modulate.a)

	func interpolate(weight: float) -> void:
		position = from.lerp(to, weight)
		if end_jump != current_jump:
			update_contact(lerpf(start_jump, end_jump, weight))

	func frame_size() -> Vector2i:
		@warning_ignore("integer_division")
		return Vector2i(figure.texture.get_width() / figure.hframes, figure.texture.get_height() / figure.vframes)

	func own_head() -> Vector3:
		if figure.texture == null:
			return global_position + Vector3.UP
		var size := frame_size()
		if not frame_used_top.has(figure.frame):
			var top := 0
			if sheet != null:
				top = sheet.get_region(Rect2i(figure.frame_coords * size, size)).get_used_rect().position.y
			frame_used_top[figure.frame] = top
		if bed_pose:
			return figure.to_global(Vector3.UP * (size.y * 0.5 - float(frame_used_top[figure.frame])) * figure.pixel_size)
		var head_y := figure.position.y + (size.y * 0.5 - float(frame_used_top[figure.frame])) * figure.pixel_size
		var anchor := global_position + Vector3.UP * head_y
		if not is_zero_approx(figure.offset.x):
			var right := Vector3.RIGHT
			var camera := get_viewport().get_camera_3d()
			if billboard and camera != null:
				var yaw_right := Vector3.UP.cross(camera.global_basis.z).normalized()
				if not yaw_right.is_zero_approx():
					right = yaw_right
			anchor += right * figure.offset.x * figure.pixel_size
		return anchor

	func head() -> Vector3:
		if composite_root != null:
			return composite_root.head()
		var top := own_head()
		for member in composite_members:
			if member.figure.visible:
				var candidate := member.own_head()
				if candidate.y > top.y:
					top = candidate
		return top

var stage: World
var player: Actor
var events: Dictionary = {}
var event_states: Dictionary = {}
const PortalLight = preload("res://portal_light.gd")
var portals: PortalLight
var complete_events: Array = []
var moving: Dictionary = {}
var cull_after := 0.0
var placements: Dictionary = {}
var aerial_events: Dictionary = {}
var initial_cells: Dictionary = {}
var elapsed := 0.0
var interval := 0.025
var composite_declarations: Array = []
var composite_groups: Dictionary = {}
var player_bed_pose: Dictionary


func setup(world: World, declarations: Array = []) -> void:
	stage = world
	player_bed_pose = world.layout.get("player_bed_pose", {})
	composite_declarations = declarations
	for placement in world.layout.get("event_positions", []):
		placements[int(placement["id"])] = placement
	for aerial: Dictionary in world.layout.get("aerial_events", []):
		aerial_events[int(aerial["id"])] = aerial
	for event in world.map["events"]:
		initial_cells[int(event["id"])] = Vector2i(event["x"], event["y"])
	player = Actor.new()
	player.name = "Player"
	player.layout = {"scale": 0.98}
	add_child(player)


func add_event(id: int) -> void:
	var actor := Actor.new()
	actor.name = "Event%d" % id
	actor.layout = placements.get(id, {})
	actor.aerial_pose = aerial_events.get(id, {})
	actor.base_cell = initial_cells.get(id, Vector2i(-1, -1))
	events[id] = actor
	add_child(actor)


func prepare_events(hero: Dictionary) -> void:
	if not hero.is_empty():
		player.prepare_skin(stage, hero["character_name"], int(hero["tile_id"]), int(hero["character_hue"]))
	# Reserve nodes and cache common sheets. Only apply() sets live state.
	for event: Dictionary in stage.map["events"]:
		add_event(int(event["id"]))
		var page := XP.default_page(event)
		var graphic := str(page.get("character_name", ""))
		if not graphic.is_empty() and stage.assets.named_image("Characters", graphic) != null:
			events[int(event["id"])].prepare_skin(stage, graphic, int(page.get("tile_id", 0)), int(page.get("character_hue", 0)))


func apply(snapshot: Dictionary, snap: bool) -> void:
	interval = 1.0 / maxf(1.0, float(snapshot["fps"]))
	elapsed = interval if snap else 0.0
	var state: Dictionary = snapshot["player"]
	player.sample(stage, state, snap, Vector2.ZERO, 0,
		player_bed_pose if in_bed_pose(state, snapshot.get("interpreter", {})) else {})
	if snapshot.has("panorama"):
		stage.set_meta("rgss_panorama", snapshot["panorama"])
	# A slow export may have missed the first full packet. Do not sample
	# reserved nodes absent from the delta. RGSS re-sends all events on ack.
	var full: bool = snapshot.get("events_full", true) or (snap and event_states.is_empty())
	var removed: Array = snapshot.get("removed_events", []).duplicate()
	var changed: Array = snapshot["events"]
	var dirty := {}
	for data in changed:
		var id := int(data["id"])
		dirty[id] = true
		event_states[id] = data
		if not events.has(id):
			add_event(id)
	if full:
		for id in events:
			if not dirty.has(id):
				removed.append(id)
	for value in removed:
		var id := int(value)
		var actor: Actor = events.get(id)
		if actor != null:
			remove_child(actor)
			actor.queue_free()
		events.erase(id)
		event_states.erase(id)
		moving.erase(id)
		dirty.erase(id)
	if snap:
		for id in events:
			dirty[id] = true
	update_composites(dirty, snap)
	# Other consumers (including the navigation verifier) still see a complete snapshot.
	if full or not changed.is_empty() or not removed.is_empty():
		complete_events = event_states.values()
	if portals != null and not portals.gates.is_empty():
		portals.sync(event_states, dirty, full or not removed.is_empty(), snapshot.get("debug", {}).get("free_roam", false))
	snapshot["events"] = complete_events


func in_bed_pose(state: Dictionary, interpreter: Dictionary) -> bool:
	if player_bed_pose.is_empty():
		return false
	var ordinary: bool = state["direction"] == player_bed_pose["direction"] \
		and state["character_name"] == player_bed_pose["character_name"]
	var down: Dictionary = player_bed_pose.get("alternate", {})
	var alternate: bool = not down.is_empty() and state["character_name"] == down["character_name"] \
		and state["direction"] == down["direction"] and state["pattern"] == down["pattern"]
	var cell := Vector2(XP.grid(player_bed_pose["cell"]))
	return Vector2(state["grid_x"], state["grid_y"]) == cell and state["jump_height"] == 0 \
		and (ordinary or alternate) \
		and interpreter.get("event_id") == player_bed_pose["event_id"] \
		and interpreter.get("page_index") == player_bed_pose["page_index"] \
		and int(interpreter.get("command_index", -1)) in range(0, int(player_bed_pose["last_command"]) + 1)


func update_composites(dirty: Dictionary, snap: bool) -> void:
	var next := Composites.resolve_live_events(int(stage.map.get("map_id", 0)), composite_declarations, event_states)
	var detached := {}
	for id in composite_groups:
		if next.has(id):
			continue
		if events.has(id):
			events[id].composite_members.clear()
			events[id].composite_bounds = AABB()
			events[id].figure.custom_aabb = AABB()
			dirty[id] = true
		for part: Dictionary in composite_groups[id]["members"]:
			var member := int(part["event_id"])
			if events.has(member):
				events[member].composite_root = null
				events[member].figure.custom_aabb = AABB()
				dirty[member] = true
				detached[member] = true
	for id in next:
		if composite_groups.has(id):
			continue
		var root: Actor = events[id]
		dirty[id] = true
		for part: Dictionary in next[id]["members"]:
			var member: Actor = events[int(part["event_id"])]
			member.composite_root = root
			root.composite_members.append(member)
			dirty[int(part["event_id"])] = true
			moving.erase(int(part["event_id"]))
	composite_groups = next

	# Independent events and roots sample support and advance their own clock.
	for id in dirty:
		var actor: Actor = events[id]
		if actor.composite_root != null:
			continue
		actor.sample(stage, event_states[id], snap or actor.culled or detached.has(id))
		if not actor.culled and actor.from != actor.to:
			actor.motion_elapsed = 0.0
			moving[id] = actor
		else:
			moving.erase(id)
	for id in composite_groups:
		var root: Actor = events[id]
		var figures: Array[Sprite3D] = [root.figure]
		var needs_bounds := dirty.has(id)
		var layer := 0
		for part: Dictionary in composite_groups[id]["members"]:
			var member_id := int(part["event_id"])
			var member: Actor = events[member_id]
			layer += 1
			if dirty.has(member_id) or dirty.has(id):
				var pixels: Array = part["pixel_offset"]
				member.sample(stage, event_states[member_id], false, Vector2(pixels[0], pixels[1]), layer)
				needs_bounds = true
			figures.append(member.figure)
		if needs_bounds:
			root.composite_bounds = Composites.set_bounds(figures)


func refresh_visibility() -> void:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var ray := -camera.global_basis.z
	var center := player.global_position
	if ray.y < -0.01:
		center = camera.global_position + ray * ((center.y - camera.global_position.y) / ray.y)
	for id in events:
		var actor: Actor = events[id]
		if actor.composite_root != null:
			continue
		var foot := actor.to
		var distant := foot.distance_squared_to(center) > FAR_EVENT_RADIUS_SQ
		var culled := distant and not camera.is_position_in_frustum(foot) and not camera.is_position_in_frustum(foot + Vector3.UP)
		if distant and not actor.composite_members.is_empty():
			var bounds := actor.composite_bounds
			var midpoint := foot + bounds.get_center()
			culled = camera.get_frustum().any(func(plane: Plane) -> bool:
				return plane.distance_to(midpoint) > plane.normal.abs().dot(bounds.size * 0.5))
		if actor.culled != culled:
			actor.set_distance_culled(culled)
			if culled:
				actor.interpolate(1.0)
				moving.erase(id)


func advance(delta: float) -> void:
	elapsed = minf(interval, elapsed + delta)
	var weight := elapsed / interval
	player.interpolate(weight)
	for id in moving.keys():
		var actor: Actor = moving[id]
		actor.motion_elapsed = minf(interval, actor.motion_elapsed + delta)
		actor.interpolate(actor.motion_elapsed / interval)
		if actor.motion_elapsed >= interval:
			moving.erase(id)
	cull_after -= delta
	if cull_after <= 0.0:
		refresh_visibility()
		cull_after = 0.15
	for id in composite_groups:
		for member: Actor in events[id].composite_members:
			member.align_to_root()


func speaker(target: Dictionary) -> Actor:
	if target.get("kind") == "player":
		return player
	return events.get(int(target.get("event_id", -1)))
