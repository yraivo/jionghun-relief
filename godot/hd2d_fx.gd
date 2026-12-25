extends Node

const Actors = preload("res://rgss_actors.gd")
const Daylight = preload("res://daylight.gd")
const Walker = preload("res://walker.gd")
const World = preload("res://world_builder.gd")

var sky_strength := 0.0
var sky_projection := Vector3.ZERO
var receivers: Array[ShaderMaterial] = []
var figures := {}


func bind(settings: Dictionary, daylight: Daylight, walker: Walker, live: Actors) -> void:
	var world := daylight.world
	if not daylight.indoor and not daylight.black_stage and daylight.tower == null and not world.layout.get("sky_void", false) \
			and not world.rules.get("sky_void", false):
		sky_strength = clampf(settings.get("sky_motion", 0.8), 0.0, 1.0)
	set_process(sky_strength > 0.0)
	if daylight.canopy != null:
		daylight.canopy.get_active_material(0).set_shader_parameter("sky_motion", sky_strength)
	var pixel_light := clampf(settings.get("pixel_light", 1.0), 0.0, 1.0)
	var amount := Vector2(clampf(settings.get("actor_light", 0.8), 0.0, 1.0), pixel_light)
	# Narrow the randomized penumbra filter so it doesn't stipple individual
	# texels. Keep the source size, color and direction chosen by Daylight.
	daylight.sun.shadow_blur *= lerpf(1.0, 0.25, pixel_light)
	# Godot scales shadow bias with filter width. Compensate for the narrower
	# kernel to avoid diagonal self-shadow bands on walls at grazing angles.
	daylight.sun.shadow_bias *= lerpf(1.0, 2.6, pixel_light)
	daylight.sun.shadow_normal_bias *= lerpf(1.0, 2.1, pixel_light)
	var shallow: Array = settings.get("shallow_water", {}).get(str(int(world.map["tileset"]["id"])), [])
	bind_surfaces(world, pixel_light, clampf(settings.get("water_motion", 0.85), 0.0, 1.0), shallow)
	if sky_strength > 0.0:
		update_sky(daylight)
	if walker != null:
		bind_figure(walker.figure, amount)
		for node in world.get_children():
			if node is Sprite3D:
				bind_figure(node, amount)
	elif live != null:
		# A streamed map already has actors. Later event pages can create more.
		# Bind to the instance so a fade or skin change can replace its shader.
		for actor in live.get_children():
			bind_actor(actor, amount)
		live.child_entered_tree.connect(bind_actor.bind(amount))


func bind_actor(node: Node, amount: Vector2) -> void:
	if node is Actors.Actor:
		bind_figure(node.figure, amount)


func bind_figure(figure: Sprite3D, amount: Vector2) -> void:
	figure.set_instance_shader_parameter("actor_lighting", amount)
	if sky_strength > 0.0:
		figure.set_instance_shader_parameter("sky_projection", sky_projection)
		figures[figure] = true
		figure.tree_exiting.connect(func() -> void: figures.erase(figure), CONNECT_ONE_SHOT)


func _process(_delta: float) -> void:
	update_sky(get_parent() as Daylight)


func update_sky(daylight: Daylight) -> void:
	# Project elevated props onto the same moving field as the street. Only
	# upload when the sun changes, including during a day/night transition.
	var sun := daylight.sun.global_basis.z
	var light := sky_strength * (1.0 - float(daylight.current["night_amount"]))
	if daylight.panorama_visible:
		light = 0.0
	light *= smoothstep(0.0, 0.55, daylight.sun.light_energy) * smoothstep(0.0, 0.25, sun.y)
	var next := Vector3(sun.x / maxf(sun.y, 0.25), sun.z / maxf(sun.y, 0.25), light)
	if next.is_equal_approx(sky_projection):
		return
	sky_projection = next
	for material in receivers:
		material.set_shader_parameter("sky_projection", next)
	for figure: Sprite3D in figures:
		figure.set_instance_shader_parameter("sky_projection", next)


func bind_surfaces(world: World, pixel_light: float, water_motion: float, shallow: Array) -> void:
	if world.surface_materials.is_empty():
		return
	var atlas: Texture2D = world.surface_materials[0].get_shader_parameter("tiles")
	var wet_slots := shallow_slots(world, shallow) if water_motion > 0.0 and not shallow.is_empty() else null
	var seen := {}
	for node in world.get_children():
		if not node is MeshInstance3D or node.mesh == null or node.mesh.get_surface_count() == 0:
			continue
		var material: Material = node.get_active_material(0)
		# Preserve the original mesh material for panorama openings. Indoor
		# contact lighting may already have supplied a floor override.
		if (pixel_light > 0.0 or sky_strength > 0.0 or wet_slots != null) and material is StandardMaterial3D and material.albedo_texture == atlas \
				and material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
			var floor_material := ShaderMaterial.new()
			floor_material.shader = World.SURFACE
			floor_material.set_shader_parameter("tiles", atlas)
			floor_material.set_shader_parameter("pbr_normal", material.normal_texture)
			floor_material.set_shader_parameter("pbr_orm", material.ao_texture)
			floor_material.set_shader_parameter("pbr_enabled", material.normal_enabled)
			floor_material.set_shader_parameter("ground_surface", true)
			floor_material.set_shader_parameter("atlas_floor", true)
			node.material_override = floor_material
			material = floor_material
		if material is ShaderMaterial and material.shader in [World.SURFACE, World.SHADOW, World.WATER] and not seen.has(material):
			material.set_shader_parameter("pixel_light", pixel_light)
			if material.shader == World.WATER:
				material.set_shader_parameter("water_motion", water_motion)
			elif wet_slots != null and material.shader == World.SURFACE and material.get_shader_parameter("ground_surface"):
				material.set_shader_parameter("shallow_motion", water_motion)
				material.set_shader_parameter("shallow_slots", wet_slots)
			seen[material] = true
			if sky_strength > 0.0:
				receivers.append(material)


static func shallow_slots(world: World, tiles: Array) -> ImageTexture:
	# One classification byte per atlas slot. No separate geometry above the
	# painted floor, so the stair edges and the player's feet stay unobscured.
	var table := Image.create_empty(world.atlas.size.x / World.Meshes.STRIDE,
		world.atlas.size.y / World.Meshes.STRIDE, false, Image.FORMAT_R8)
	for tile: Array in tiles:
		var region: Rect2 = world.atlas.regions.get(World.XP.tile_id(tile), Rect2())
		if region.has_area():
			table.set_pixelv(World.Meshes.Atlas.slot_cell(region.position), Color.WHITE)
	return ImageTexture.create_from_image(table)
