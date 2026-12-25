extends Node3D

const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const DOWN := Vector2i(0, 1)
const LEFT := Vector2i(-1, 0)
const RIGHT := Vector2i(1, 0)
const UP := Vector2i(0, -1)
const DIRECTIONS := [DOWN, LEFT, RIGHT, UP]
const BLOCK_BITS := [1, 2, 4, 8]
const TOWER_FOOT_Z := 96.5
const TOWER_DECK_Z := 19.5
const TOWER_HEIGHT := TOWER_FOOT_Z - TOWER_DECK_Z


static func is_karin(stage: World) -> bool:
	return World.Spatial.is_karin_stage(stage.map, stage.layout)


static func on_tower_wall(point: Vector2) -> bool:
	return floori(point.x) == 11 and point.y > TOWER_DECK_Z and point.y < TOWER_FOOT_Z


static func tower_point(point: Vector3) -> Vector3:
	var ascent := clampf(TOWER_FOOT_Z - point.z, 0.0, TOWER_HEIGHT)
	return point + Vector3(0.0, ascent, ascent)


static func tower_actor_point(point: Vector3) -> Vector3:
	if point.z <= TOWER_DECK_Z or on_tower_wall(Vector2(point.x, point.z)):
		return tower_point(point)
	return point


static func place_contact(shadow: Sprite3D, wall: bool, height: float, opacity: float) -> void:
	var weight := clampf(height / 1.5, 0.0, 1.0)
	shadow.axis = Vector3.AXIS_Z if wall else Vector3.AXIS_Y
	shadow.position = Vector3(0.0, 0.62 - height, -0.045) if wall else Vector3(0.0, 0.002 - height, 0.0)
	var size := Vector3(0.50, 0.98, 1.0) if wall else Vector3(0.78, 1.0, 0.48)
	shadow.scale = size * lerpf(1.0, 0.55, weight)
	shadow.modulate.a = opacity * (1.0 - weight)

static var contact_texture: GradientTexture2D

static func contact_shadow() -> Sprite3D:
	if contact_texture == null:
		var gradient := Gradient.new()
		gradient.offsets = PackedFloat32Array([0.0, 0.38, 0.74, 1.0])
		gradient.colors = PackedColorArray([
			Color(0.035, 0.045, 0.065, 0.40), Color(0.045, 0.055, 0.07, 0.31),
			Color(0.055, 0.06, 0.08, 0.10), Color(0.055, 0.06, 0.08, 0.0)])
		contact_texture = GradientTexture2D.new()
		contact_texture.gradient = gradient
		contact_texture.width = 48
		contact_texture.height = 48
		contact_texture.fill = GradientTexture2D.FILL_RADIAL
		contact_texture.fill_from = Vector2(0.5, 0.5)
		contact_texture.fill_to = Vector2(1.0, 0.5)
	var shadow := Sprite3D.new()
	shadow.name = "ContactShadow"
	shadow.texture = contact_texture
	shadow.axis = Vector3.AXIS_Y
	shadow.pixel_size = 1.0 / 48.0
	shadow.scale = Vector3(0.78, 1.0, 0.48)
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return shadow


var world: World
var figure: Sprite3D
var passage: Array
var blocked_events: Dictionary = {}
var cell: Vector2i
var destination: Vector2i
var step_start: Vector3
var step_end: Vector3
var progress := 1.0
var travel_time := 0.0
var facing := 0
var noclip := false
var tower := false
var climbing := false
var walking_sheet: Texture2D
var climbing_sheet: Texture2D
var contact: Sprite3D
var event_figures: Dictionary = {}


func setup(stage: World, player: Dictionary, spawn: Vector2i) -> bool:
	world = stage
	tower = is_karin(stage)
	passage = stage.map["cells"]["passage_mask"]
	var texture: Texture2D = stage.assets.character(player["character_name"], int(player["character_hue"]), player.get("image_path"))
	if texture == null:
		return false
	figure = XP.sprite(texture, 2, 0, 0.98)
	walking_sheet = texture
	if tower:
		climbing_sheet = stage.assets.character("罗迪爬墙图", 0)
	XP.set_actor_material(figure, true)
	add_child(figure)
	contact = contact_shadow()
	add_child(contact)
	for event in stage.map["events"]:
		var page := XP.default_page(event)
		var sprite := stage.get_node_or_null("Event%d" % int(event["id"])) as Sprite3D
		if sprite != null and not page.get("always_on_top", false) and not stage.is_ground_event(page["character_name"]):
			if not page.get("through", false) and not sprite.material_override.get_shader_parameter("face_camera"):
				event_figures[sprite] = sprite.modulate.a
			var foot := sprite.position.y - sprite.texture.get_height() * sprite.pixel_size / 8.0 + 0.031
			var ground := stage.ground_height(Vector2(sprite.position.x, sprite.position.z))
			if absf(foot - ground) < 0.2:
				var shadow := contact_shadow()
				sprite.add_child(shadow)
				shadow.position.y = ground - sprite.position.y + 0.024
				shadow.modulate.a = sprite.modulate.a
		if tower:
			if sprite != null:
				sprite.position = tower_actor_point(sprite.position)
			if stage.glints.hints.has(int(event["id"])):
				var star: MeshInstance3D = stage.glints.hints[int(event["id"])]["star"]
				star.position = tower_actor_point(star.position)
		if not page.is_empty() and not page["through"] and (not page["character_name"].is_empty() or int(page["tile_id"]) >= XP.TILESET_START):
			blocked_events[Vector2i(event["x"], event["y"])] = true
	teleport(spawn)
	return true


func fade_event(sprite: Sprite3D, fade: float) -> void:
	var opacity: float = event_figures[sprite]
	var alpha := opacity * (1.0 - fade)
	if not is_equal_approx(sprite.modulate.a, alpha):
		if is_equal_approx(sprite.modulate.a, opacity) or fade == 0.0:
			XP.set_actor_material(sprite, false, "translucent" if fade > 0.0 else "opaque")
		sprite.modulate.a = alpha


func teleport(to: Vector2i, offset: Vector2 = Vector2.ZERO) -> void:
	# A panorama can be visible through all three XP layers. Preview and warp
	# starts in that empty space should land on the closest usable painted tile.
	if not noclip and not str(world.map["tileset"].get("panorama", {}).get("name", "")).is_empty() and not painted_cell(to):
		var nearest := to
		var distance := INF
		for y in world.size.y:
			for x in world.size.x:
				var candidate := Vector2i(x, y)
				var d := to.distance_squared_to(candidate)
				if d < distance and (int(passage[y][x]) & 15) != 15 and painted_cell(candidate):
					distance = d
					nearest = candidate
		to = nearest
	cell = to
	destination = to
	progress = 1.0
	position = cell_position(to, offset)
	set_pose(Vector2(to) + offset + Vector2(0.5, 0.5), 0)


func set_pose(logical: Vector2, frame: int) -> void:
	var wall := tower and on_tower_wall(logical)
	if wall != climbing:
		climbing = wall
		figure.texture = climbing_sheet if wall else walking_sheet
		XP.set_actor_material(figure, not wall)
		place_contact(contact, wall, 0.0, 1.0)
	figure.frame_coords = Vector2i(frame, 3 if climbing else facing)


func painted_cell(at: Vector2i) -> bool:
	for layer in world.layers.size():
		var id := world.tile_at(Vector3i(at.x, at.y, layer))
		if id >= 48 and world.assets.tile_info.get(id, {}).get("drawable", true):
			return true
	return false


func cell_position(to: Vector2i, offset: Vector2 = Vector2.ZERO) -> Vector3:
	var point := Vector2(to) + Vector2(0.5, 0.5) + offset
	var foot := world.actor_surface_point(point) + Vector3.UP * 0.024
	return tower_actor_point(foot) if tower else foot


func can_step(direction: int) -> bool:
	var to: Vector2i = cell + DIRECTIONS[direction]
	if not Rect2i(Vector2i.ZERO, world.size).has_point(to):
		return false
	if noclip:
		return true
	if tower:
		# The RGSS climb uses a forced route through the base and concealed
		# landing. Let the standalone preview traverse the same central tiles.
		if to.x == 11 and cell.x == 11 and mini(to.y, cell.y) >= 17 and maxi(to.y, cell.y) <= 97:
			return true
		if on_tower_wall(Vector2(cell) + Vector2(0.5, 0.5)) or not painted_cell(to):
			return false
	if blocked_events.has(to):
		return false
	return (int(passage[cell.y][cell.x]) & BLOCK_BITS[direction]) == 0 and (int(passage[to.y][to.x]) & BLOCK_BITS[3 - direction]) == 0


func read_direction() -> int:
	if Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		return 0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		return 1
	if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		return 2
	if Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		return 3
	return -1


func walk(delta: float) -> void:
	if progress >= 1.0:
		var direction := read_direction()
		if direction < 0:
			travel_time = 0.0
			set_pose(Vector2(cell) + Vector2(0.5, 0.5), 0)
			return
		facing = direction
		if not can_step(direction):
			travel_time = 0.0
			set_pose(Vector2(cell) + Vector2(0.5, 0.5), 0)
			return
		destination = cell + DIRECTIONS[direction]
		step_start = position
		step_end = cell_position(destination)
		progress = 0.0
	var running := Input.is_key_pressed(KEY_SHIFT)
	progress = minf(1.0, progress + delta * (8.1 if running else 4.3))
	travel_time += delta * (13.0 if running else 8.5)
	position = step_start.lerp(step_end, progress)
	set_pose(Vector2(cell).lerp(Vector2(destination), progress) + Vector2(0.5, 0.5), int(travel_time) % 4)
	if progress == 1.0:
		cell = destination
