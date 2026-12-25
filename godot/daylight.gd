extends Node3D

const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const Walker = preload("res://walker.gd")
const EMITTER = preload("res://emitter.gdshader")
const WINDOW_BEAM = preload("res://window_beam.gdshader")
const WINDOW_GLASS = preload("res://window_glass.gdshader")
const STATES := ["day", "dusk", "night"]
const SKY_SAMPLE_OFFSETS := [4, 12, 20, 28]
const SKY_SAMPLE_COUNT := 16
const MIN_SKY_SAMPLES := 4
const MIN_SKY_CELLS := 8
const MIN_SKY_TRANSMITTANCE := 0.95
const BOUNDARY_FOG_START := 1.0
const BOUNDARY_FOG_END := 17.0 # Ground extensions have at least 18 tiles of padding.
const CONTACT_PIXELS_PER_TILE := 10
const ROOM_SHADOW_LAYER := 1 << 19
const CANOPY_SHADOW_LAYER := 1 << 18
const PLAYER_FILL_LAYER := 1 << 17
const INTERIOR_LIGHT_BUDGET := 12
const EXTERIOR_LIGHT_BUDGET := 14
const PORCH_OFFSET := Vector3(0, 1.75, 0.82)
const TABLE_CANDLE_COORD := [1, 209]
# Source-sheet anchors for tiles whose shared spatial rule does not identify their fixture.
const ROOM_FIXTURES := {
	Vector2i(6, 99): ["window", Vector2i(16, 24)],
	Vector2i(6, 100): ["window", Vector2i(16, 8)],
	Vector2i(6, 82): ["window", Vector2i(24, 24)],
	Vector2i(7, 82): ["window", Vector2i(8, 24)],
	Vector2i(6, 83): ["window", Vector2i(24, 8)],
	Vector2i(7, 83): ["window", Vector2i(8, 8)],
	Vector2i(3, 88): ["window", Vector2i(15, 17)],
	Vector2i(5, 4): ["window", Vector2i(16, 17)],
	Vector2i(1, 291): ["lamp", Vector2i(15, 24)],
	Vector2i(5, 139): ["lamp", Vector2i(15, 16)],
	Vector2i(3, 22): ["lamp", Vector2i(16, 13)],
	Vector2i(TABLE_CANDLE_COORD[0], TABLE_CANDLE_COORD[1]): ["candle", Vector2i(15, 17)],
	Vector2i(4, 57): ["hearth", Vector2i(16, 27)],
	Vector2i(7, 298): ["candle", Vector2i(27, 5)],
	Vector2i(7, 299): ["candle", Vector2i(5, 5)],
}
const STREET_FIXTURES := {
	Vector2i(0, 48): ["street", Vector2i(16, 19)],
	Vector2i(0, 103): ["street", Vector2i(16, 7)],
	Vector2i(6, 82): ["street", Vector2i(20, 8)],
}
const STREET_GLASS := {
	Vector2i(6, 32): Vector4(5, 15, 27, 32),
	Vector2i(6, 33): Vector4(5, 0, 27, 10),
	Vector2i(7, 32): Vector4(10, 15, 20, 32),
	Vector2i(7, 33): Vector4(10, 0, 20, 15),
}
const SKY_GRADIENT := """
uniform vec4 sky_top : source_color;
uniform vec4 sky_horizon : source_color;
uniform vec4 sky_below : source_color;
vec3 stage_sky(vec3 ray) {
	return mix(mix(sky_horizon.rgb, sky_below.rgb, smoothstep(0.0, 0.68, -ray.y)),
		sky_top.rgb, smoothstep(0.0, 0.85, ray.y));
}
"""
static var window_gobo: ImageTexture
static var canopy_cookie: ImageTexture
static var vignette_shader: Shader
static var backdrop_shader: Shader
static var boundary_fog_shader: Shader

var black_stage: bool
var canopy: MeshInstance3D
var dust: GPUParticles3D
var panorama_name := ""
var panorama_hue := 0
var default_panorama: Dictionary
var panorama_visible := false
var panorama_meshes: Array[Dictionary] = []
var checked_underlay := false
var canopy_tick := -1

var tower: KarinTower
var world: World
var presets: Array[Dictionary] = []
var environment := Environment.new()
var vignette: ShaderMaterial
var backdrop := ShaderMaterial.new()
var boundary_fog: MeshInstance3D
var fog_material: ShaderMaterial
var painted_water: ShaderMaterial
var sun := DirectionalLight3D.new()
var player_fill: OmniLight3D
var fill_target: Node3D
var local_lights: Array[Dictionary] = []
const PortalLight = preload("res://portal_light.gd")
var portals: PortalLight
var window_lights: Array[Dictionary] = []
var pane_textures: Dictionary = {}
var fireflies: GPUParticles3D
var particles_material: StandardMaterial3D
var transition_seconds: float
var state := 0
var progress := 1.0
var elapsed := 0.0
var current: Dictionary = {}
var from: Dictionary = {}
var to: Dictionary = {}
var indoor: bool
var ice: bool
var profiled := false
var tone_loss := Vector3.ZERO


func setup(stage: World, pack: Dictionary, layout: Dictionary) -> void:
	world = stage
	indoor = layout["space"] == "interior"
	black_stage = str(stage.map["tileset"]["name"]).strip_edges() == "*黑屏"
	default_panorama = stage.map["tileset"].get("panorama", {})
	transition_seconds = float(pack["transition_seconds"])
	var atmosphere_name: String = layout.get("atmosphere", world.rules.get("atmosphere", ""))
	var atmosphere: Dictionary = pack.get("atmospheres", {}).get(atmosphere_name, {}) if not black_stage else {}
	profiled = not atmosphere.is_empty()
	var overrides: Dictionary = layout.get("environment", {})
	var tileset_name := str(stage.map["tileset"]["name"]).to_lower()
	var forest := not indoor and World.Spatial.has_word(tileset_name, ["森林", "树林", "forest", "woods"])
	var stone_cave := indoor and (world.is_cave_style() or World.Spatial.has_word(tileset_name, ["洞", "下水道", "矿", "井"]))
	var tiles: Array = world.rules.get("tiles", [])
	var ice_walls := stone_cave and tiles.any(func(rule: Dictionary) -> bool:
		return World.Spatial.has_word(str(rule.get("name", "")).to_lower(), ["冰壁", "冰洞", "ice wall"]))
	ice = ice_walls or World.Spatial.has_word(tileset_name, ["雪", "冰", "snow", "ice cave"])
	for index in range(STATES.size()):
		var key: String = STATES[index]
		var preset: Dictionary = pack["environment"][key].duplicate()
		preset["ambient"] = ["#bdcfe6", "#a4aed2", "#777ac9"][index]
		preset["sun"] = ["#ffefd0", "#ffba7c", "#8b9ae9"][index]
		preset["ambient_energy"] *= [0.85, 0.79, 1.06][index] if forest and not ice else [0.96, 0.90, 0.97][index]
		preset["sun_energy"] *= [1.73, 1.87, 0.62][index]
		preset["exposure"] = pack["environment"]["day"]["exposure"]
		preset["sun_shadow"] = [0.91, 0.89, 0.86][index] if forest else 0.87
		if indoor:
			preset["ambient"] = ["#d4d7e5", "#bdc0d9", "#8990cc"][index]
			preset["sun_energy"] *= [0.16, 0.15, 0.39][index]
			preset["ambient_energy"] *= [0.90, 0.89, 0.84][index]
			preset["fireflies"] = 0.0
		if stone_cave:
			preset["ambient"] = ["#a7bdcd", "#a1afcc", "#879cc4"][index]
			preset["ambient_energy"] *= 0.76
		if ice:
			preset["ambient"] = ["#cfecf4", "#c0dae9", "#a4c4e9"][index]
			preset["ambient_energy"] *= [1.14, 1.18, 1.38][index]
			preset["sun"] = ["#f3f6ff", "#f4e2db", "#a3c7ff"][index]
			if indoor:
				preset["sun_energy"] *= 1.43
		# Resolve sparse states after the legacy indoor/biome defaults. An explicit
		# map value wins over its tileset, including the elevation of the sun.
		var settings: Dictionary = atmosphere.get(key, {})
		preset.merge(settings, true)
		preset.merge(overrides.get(key, {}), true)
		preset["night_amount"] = [0.0, 0.42, 1.0][index]
		preset.merge({"sun_angle": 1.0, "shadow_blur": 1.0, "glow_threshold": 0.90, "player_fill": 0.0,
			"saturation": 1.0, "vignette": 0.17, "panorama_tint": "#ffffff",
			"dust_color": Color("ffc986").lerp(Color("b3dfed"), preset["night_amount"]), "dust_opacity": 0.62})
		for field in ["ambient", "sun", "sky", "fog", "water", "panorama_tint"]:
			preset[field] = Color(preset[field])
		if preset["dust_color"] is String:
			preset["dust_color"] = Color(preset["dust_color"])
		preset["sun_direction"] = XP.vec3(preset["sun_direction"])
		if not indoor and not settings.has("sun_direction") and not overrides.get(key, {}).has("sun_direction"):
			var direction: Vector3 = preset["sun_direction"]
			direction.y = -Vector2(direction.x, direction.z).length() * [0.85, 0.52, 0.82][index]
			preset["sun_direction"] = direction
		presets.append(preset)
	add_environment()
	if not black_stage:
		add_vignette()
	add_sun()
	if World.Spatial.is_karin_stage(stage.map, layout):
		for part in world.get_children():
			if part is MeshInstance3D:
				part.hide()
		tower = KarinTower.new()
		world.add_child(tower)
		tower.build(world)
	update_panorama()
	bind_world_materials()
	if black_stage:
		# Subtitle stages have a solid black tileset. Live actors still follow RGSS visibility.
		for part in world.get_children():
			if part is MeshInstance3D:
				part.hide()
		var preview := get_parent().get_node_or_null("Player") as Node3D
		if preview != null:
			preview.hide()
		set_state(0, true)
		return
	if indoor and not stone_cave:
		add_room_shadow_walls()
	for definition: Dictionary in layout.get("lights", []):
		if definition.has("event_graphic"):
			var index: int = world.map["events"].find_custom(func(e: Dictionary) -> bool:
				return int(e["id"]) == int(definition["event_id"]))
			var page := XP.default_page(world.map["events"][index]) if index >= 0 else {}
			add_source(definition.merged({"enabled": event_matches_light(definition, page)}))
		else:
			add_source(definition)
	add_fixture_lights(layout)
	if presets.any(func(p: Dictionary) -> bool: return p["player_fill"] > 0.0):
		bind_fill_receivers()
		player_fill = OmniLight3D.new()
		player_fill.name = "PlayerFill"
		player_fill.light_cull_mask = PLAYER_FILL_LAYER
		player_fill.light_color = Color("#40486c")
		player_fill.light_specular = 0.0
		player_fill.omni_range = 7.2
		player_fill.omni_attenuation = 0.5
		player_fill.hide()
		add_child(player_fill)
	var porch: Dictionary = overrides.get("porch", atmosphere.get("porch", {}))
	if not indoor and not porch.is_empty():
		add_porch_lights(porch)
	add_furniture_bounce()
	var space_scene := panorama_visible and panorama_name.to_lower().contains("starlit")
	if not indoor and not space_scene and tower == null:
		add_air(layout)
		if forest and not ice:
			add_canopy()
	if layout.has("particles") and not space_scene:
		add_fireflies(layout["particles"])
	set_state(0, true)


func add_vignette() -> void:
	if vignette_shader == null:
		vignette_shader = Shader.new()
		# Draw under RGSS tone and UI, with no screen read or extra pass.
		vignette_shader.code = """
shader_type canvas_item;
render_mode unshaded;
uniform float strength = 0.17;
void fragment() {
	vec2 radius = (UV - vec2(0.5)) * 2.0;
	float corners = smoothstep(0.36, 1.82, dot(radius, radius));
	COLOR = vec4(0.012, 0.017, 0.022, strength * corners);
}
"""
	vignette = ShaderMaterial.new()
	vignette.shader = vignette_shader
	var layer := CanvasLayer.new()
	layer.layer = -1
	add_child(layer)
	var corners := ColorRect.new()
	corners.mouse_filter = Control.MOUSE_FILTER_IGNORE
	corners.material = vignette
	layer.add_child(corners)
	corners.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func update_panorama() -> void:
	var setting: Dictionary = world.get_meta("rgss_panorama", default_panorama)
	var title := str(setting.get("name", ""))
	var hue := int(setting.get("hue", 0))
	if title == panorama_name and hue == panorama_hue:
		return
	panorama_name = title
	panorama_hue = hue
	var picture: Image
	if not title.is_empty() and title == title.get_file() and not black_stage and exposes_panorama(world):
		var export_directory: String = get_parent().get("export_dir")
		var dirs := [export_directory.path_join("art/panoramas")]
		for dir: String in dirs:
			for ext in [".png", ".webp", ".jpg", ".jpeg"]:
				var path := dir.path_join(title.get_basename() + ext)
				if FileAccess.file_exists(path):
					picture = Image.load_from_file(path)
					if picture != null:
						break
			if picture != null:
				break
		if picture == null:
			picture = world.assets.named_image("Panoramas", title)
	panorama_visible = picture != null
	if tower == null:
		show_panorama_openings(panorama_visible)
	environment.background_mode = Environment.BG_SKY if panorama_visible or (not indoor and not black_stage) else Environment.BG_COLOR
	if boundary_fog != null:
		boundary_fog.visible = not panorama_visible
	backdrop.set_shader_parameter("has_artwork", panorama_visible)
	if panorama_visible:
		backdrop.set_shader_parameter("artwork", ImageTexture.create_from_image(picture))
		backdrop.set_shader_parameter("image_aspect", float(picture.get_width()) / picture.get_height())
		backdrop.set_shader_parameter("hue", deg_to_rad(hue))


static func sky_shader() -> Shader:
	if backdrop_shader == null:
		backdrop_shader = Shader.new()
		backdrop_shader.code = """
shader_type sky;
render_mode disable_fog;
uniform sampler2D artwork : source_color, filter_linear_mipmap, repeat_disable;
uniform vec4 panorama_tint : source_color = vec4(1.0);
uniform bool has_artwork = false;
uniform float image_aspect = 1.0;
uniform float hue;
""" + SKY_GRADIENT + """
void sky() {
	COLOR = stage_sky(EYEDIR);
	if (has_artwork && !AT_CUBEMAP_PASS) {
		// XP paintings have no matching left/right edges. Map a single patch onto
		// the infinite sky and feather its perimeter before reaching the rear azimuth seam.
		float azimuth = atan(EYEDIR.x, -EYEDIR.z + 0.000001);
		float elevation = asin(clamp(EYEDIR.y, -1.0, 1.0));
		vec2 uv = vec2(0.5 + azimuth / clamp(image_aspect * 1.5, 1.35, 4.8), 0.33 - elevation * 0.48);
		vec2 edge = smoothstep(vec2(0.0), vec2(0.16), min(uv, 1.0 - uv));
		vec3 c = texture(artwork, uv).rgb;
		vec3 k = vec3(0.57735);
		c = max(vec3(0.0), c * cos(hue) + cross(k, c) * sin(hue) + k * dot(k, c) * (1.0 - cos(hue)));
		float pole = 1.0 - smoothstep(0.94, 1.0, abs(EYEDIR.y));
		COLOR = mix(COLOR, c * panorama_tint.rgb, edge.x * edge.y * pole);
	}
}
"""
	return backdrop_shader


static func exposes_panorama(stage: World) -> bool:
	if bool(stage.layout.get("sky_void", false)) or bool(stage.rules.get("sky_void", false)) \
			or World.Spatial.is_karin_stage(stage.map, stage.layout):
		return true
	var coverage := {}
	var masks: Array[PackedFloat32Array] = []
	var sky_cells := 0
	var layer_count := mini(3, stage.layers.size())
	for y in range(stage.size.y):
		for x in range(stage.size.x):
			masks.clear()
			var opaque := false
			for layer in range(layer_count):
				var id := int(stage.layers[layer][y][x])
				if id < 48:
					continue
				if not coverage.has(id):
					coverage[id] = tile_sky_coverage(stage, id)
				var tile: Dictionary = coverage[id]
				if tile.get("opaque", false):
					opaque = true
					break
				if tile.has("alpha"):
					masks.append(tile["alpha"])
			if not opaque and sky_samples_open(masks):
				sky_cells += 1
				if sky_cells >= MIN_SKY_CELLS:
					return true
	return false


static func tile_sky_coverage(stage: World, id: int) -> Dictionary:
	var rule := stage.rule_for(id)
	if rule.get("projection") == "void":
		return {}
	if rule["class"] == "baked_shadow" and (id >= World.XP.TILESET_START or rule.get("projection") == "overlay"):
		return {}
	var image := stage.assets.tile(id)
	if image == null:
		return {}
	if image.detect_alpha() == Image.ALPHA_NONE:
		return {"opaque": true}
	var alpha := PackedFloat32Array()
	for y: int in SKY_SAMPLE_OFFSETS:
		for x: int in SKY_SAMPLE_OFFSETS:
			alpha.append(image.get_pixel(x, y).a)
	return {"alpha": alpha}


static func sky_samples_open(masks: Array[PackedFloat32Array]) -> bool:
	var openings := 0
	for index in range(SKY_SAMPLE_COUNT):
		var transmittance := 1.0
		for alpha: PackedFloat32Array in masks:
			transmittance *= 1.0 - alpha[index]
			if transmittance <= MIN_SKY_TRANSMITTANCE:
				break
		if transmittance > MIN_SKY_TRANSMITTANCE:
			openings += 1
			if openings >= MIN_SKY_SAMPLES:
				return true
	return false


func show_panorama_openings(active: bool) -> void:
	if world.border_canopy_mesh != null:
		world.border_canopy_mesh.visible = not active and not black_stage
	if active and not checked_underlay:
		checked_underlay = true
		# XP panoramas show through transparent tiles, including enclosed holes.
		# Only the builder's artificial floor, plinth and border may obstruct them.
		for child in world.get_children():
			if not child is MeshInstance3D or not child.mesh is ArrayMesh:
				continue
			var mesh: ArrayMesh = child.mesh
			var material := mesh.surface_get_material(0)
			var is_ground: bool = material is StandardMaterial3D and material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			var is_volume: bool = material is ShaderMaterial and world.surface_materials.has(material) and material.get_shader_parameter("tiles") == null
			if (not indoor and is_ground) or (indoor and is_volume):
				prepare_panorama_mesh(child, mesh, world.volumes if is_volume else world.ground, is_volume)
	for entry in panorama_meshes:
		var instance: MeshInstance3D = entry["node"]
		instance.mesh = entry["open"] if active else entry["full"]
		instance.visible = instance.mesh != null


func update_tower_view() -> void:
	var host := get_parent()
	var actor: Node3D = host.get("walker")
	var live := actor == null
	if live:
		var actors: Node3D = host.get("live_actors")
		if actors == null:
			return
		actor = actors.get("player")
	if actor == null:
		return
	var foot := actor.global_position
	var wall_weight := smoothstep(0.1, 4.5, foot.y) * (1.0 - smoothstep(72.0, 77.0, foot.y))
	var framing: Dictionary = host.get("shot")
	var at_summit := smoothstep(71.5, Walker.TOWER_HEIGHT, foot.y)
	framing["pitch"] = lerpf(lerpf(31.0, 36.0, at_summit), 2.0, wall_weight)
	framing["yaw"] = lerpf(lerpf(4.0, 17.0, at_summit), 10.0, wall_weight)
	framing["distance"] = lerpf(20.0, 14.8, wall_weight)
	framing["fov"] = 30.0
	if not live:
		var offset: Vector3 = host.get("follow_offset")
		var target := foot + Vector3.UP * 0.80 - offset
		framing["target"] = [target.x,target.y,target.z]


func prepare_panorama_mesh(node: MeshInstance3D, mesh: ArrayMesh, batch: World.Meshes.Batch, plinth: bool) -> void:
	var indices := PackedInt32Array()
	var plinth_colors := [Color("#47342b"), Color("#685044"), Color("#413029"), Color("#31231f")]
	for i in range(0, batch.indices.size(), 3):
		var ia := batch.indices[i]
		var ib := batch.indices[i + 1]
		var ic := batch.indices[i + 2]
		var center := (batch.vertices[ia] + batch.vertices[ib] + batch.vertices[ic]) / 3.0
		if plinth:
			if center.y < 0.0 and plinth_colors.has(batch.colors[ia]):
				continue
		else:
			if center.x < 0.0 or center.z < 0.0 or center.x >= world.size.x or center.z >= world.size.y:
				continue
			if is_equal_approx(center.y, -0.012) or is_equal_approx(center.y, -0.018):
				continue
		indices.append(ia)
		indices.append(ib)
		indices.append(ic)
	if indices.size() == batch.indices.size():
		return
	var open: ArrayMesh
	if not indices.is_empty():
		var arrays := mesh.surface_get_arrays(0)
		arrays[Mesh.ARRAY_INDEX] = indices
		open = ArrayMesh.new()
		open.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		open.surface_set_material(0, mesh.surface_get_material(0))
	panorama_meshes.append({"node": node, "full": mesh, "open": open})


static func canopy_image() -> Image:
	var mask := Image.create_empty(128, 128, false, Image.FORMAT_RGBA8)
	for y in range(128):
		for x in range(128):
			var u := x * TAU / 128.0
			var v := y * TAU / 128.0
			var cloud := sin(u + 0.67 * sin(v)) + 0.73 * cos(2.0 * v - u)
			var leaves := sin(8.0 * u + 4.0 * v + 1.5 * sin(3.0 * v)) * cos(7.0 * v - 3.0 * u)
			mask.set_pixel(x, y, Color(1, 1, 1, smoothstep(0.58, 1.12, cloud + 0.7 * leaves)))
	mask.generate_mipmaps()
	return mask


static func canopy_texture() -> ImageTexture:
	if canopy_cookie == null:
		canopy_cookie = ImageTexture.create_from_image(canopy_image())
	return canopy_cookie


func add_canopy() -> void:
	# A cutout casts the cookie through the existing directional shadow pass.
	var mask := ShaderMaterial.new()
	mask.shader = preload("res://canopy_shadow.gdshader")
	mask.set_shader_parameter("canopy", canopy_texture())
	var plane := PlaneMesh.new()
	plane.size = Vector2(world.size) + Vector2(32, 32)
	mask.set_shader_parameter("repeats", plane.size / 11.0)
	plane.material = mask
	canopy = MeshInstance3D.new()
	canopy.name = "SunCanopyCookie"
	canopy.mesh = plane
	canopy.position = Vector3(world.size.x * 0.5, 7.8, world.size.y * 0.5)
	canopy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	canopy.layers = CANOPY_SHADOW_LAYER
	add_child(canopy)


func add_air(layout: Dictionary) -> void:
	var spawn := XP.grid(layout["spawn"])
	dust = make_motes({"center": [spawn.x, 1.8, spawn.y], "extents": [6.0, 1.6, 4.8],
		"amount": 48, "size": 0.052, "color": "#f2d5a4"})
	dust.name = "AirborneDust"


func add_environment() -> void:
	var surroundings := WorldEnvironment.new()
	var resource := Sky.new()
	backdrop.shader = sky_shader()
	resource.sky_material = backdrop
	resource.radiance_size = Sky.RADIANCE_SIZE_32
	resource.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	environment.sky = resource
	environment.background_mode = Environment.BG_COLOR if indoor or black_stage else Environment.BG_SKY
	environment.background_color = Color("#1c1514")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	environment.ambient_light_sky_contribution = 0.0
	environment.tonemap_mode = Environment.TONE_MAPPER_AGX
	environment.glow_enabled = true
	environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	environment.glow_intensity = 0.39
	environment.glow_strength = 1.0
	environment.glow_bloom = 0.0
	environment.glow_hdr_scale = 0.82
	environment.glow_hdr_luminance_cap = 3.8
	environment.set_glow_level(2, 0.72)
	environment.set_glow_level(3, 0.55)
	environment.set_glow_level(4, 0.19)
	environment.set_glow_level(5, 0.05)
	environment.ssao_enabled = true
	environment.ssao_radius = 0.64 if indoor else 0.63
	environment.ssao_intensity = 2.14 if indoor else 1.65
	environment.ssao_power = 1.32
	environment.ssao_detail = 0.62
	environment.ssao_light_affect = 0.0
	environment.ssao_sharpness = 0.79
	environment.ssil_enabled = indoor and not black_stage
	environment.ssil_radius = 0.65
	environment.ssil_intensity = 0.11
	environment.fog_enabled = not indoor and not black_stage
	environment.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	environment.fog_sky_affect = 0.0
	surroundings.environment = environment
	add_child(surroundings)
	if not indoor and not black_stage:
		add_boundary_fog()


func set_fog_range(_camera_distance: float) -> void:
	# Older camera callers still notify us on zoom; fog is now fixed to world coordinates.
	pass


func add_boundary_fog() -> void:
	if boundary_fog_shader == null:
		boundary_fog_shader = Shader.new()
		boundary_fog_shader.code = """
shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, depth_test_disabled, depth_draw_never;
uniform sampler2D scene_depth : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec2 map_min;
uniform vec2 map_max;
uniform vec2 fog_range;
""" + SKY_GRADIENT + """
void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}
void fragment() {
	float depth = texture(scene_depth, SCREEN_UV).r;
	if (depth <= 0.0) {
		discard;
	}
	#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(SCREEN_UV, depth) * 2.0 - 1.0;
	#else
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, depth);
	#endif
	vec4 view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	vec3 point = (INV_VIEW_MATRIX * vec4(view.xyz / view.w, 1.0)).xyz;
	vec2 outside = point.xz - clamp(point.xz, map_min, map_max);
	float amount = smoothstep(fog_range.x, fog_range.y, length(outside));
	if (amount <= 0.0) {
		discard;
	}
	ALBEDO = stage_sky(normalize(point - CAMERA_POSITION_WORLD));
	ALPHA = amount;
}
"""
	fog_material = ShaderMaterial.new()
	fog_material.shader = boundary_fog_shader
	fog_material.render_priority = -100
	var bounds := Vector2(world.global_position.x, world.global_position.z)
	fog_material.set_shader_parameter("map_min", bounds)
	fog_material.set_shader_parameter("map_max", bounds + Vector2(world.size))
	fog_material.set_shader_parameter("fog_range", Vector2(BOUNDARY_FOG_START, BOUNDARY_FOG_END))
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	boundary_fog = MeshInstance3D.new()
	boundary_fog.name = "WorldBoundaryFog"
	boundary_fog.mesh = quad
	boundary_fog.material_override = fog_material
	boundary_fog.custom_aabb = AABB(Vector3.ONE * -4096.0, Vector3.ONE * 8192.0)
	boundary_fog.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(boundary_fog)


func add_sun() -> void:
	sun.name = "SunAndMoon"
	sun.shadow_enabled = true
	sun.shadow_caster_mask &= ~ROOM_SHADOW_LAYER
	sun.light_angular_distance = 1.0
	sun.light_specular = 0.51
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.directional_shadow_blend_splits = true
	sun.directional_shadow_max_distance = 64.0
	add_child(sun)


func bind_world_materials() -> void:
	var cave := world.is_cave_style()
	for material in world.surface_materials:
		material.set_shader_parameter("outdoor_relief", not indoor)
		material.set_shader_parameter("cave_material", 2 if ice else int(cave))
		if indoor and material.get_shader_parameter("tiles") == null:
			material.set_shader_parameter("subdue_plinth", true)
	for group: Dictionary in world.water_groups.values():
		var material: ShaderMaterial = group["material"]
		var name := str(group["rule"].get("name", "")).to_lower()
		var setting := str(world.map["tileset"]["name"]) + " " + str(world.map["name"])
		var marine := not indoor and (World.Spatial.has_word(name, ["ocean", "sea", "海面"])
			or World.Spatial.has_word(setting.to_lower(), ["港口", "海岸", "harbor", "coast"]))
		material.set_shader_parameter("open_water", 1.0 if marine else 0.0)
		if not indoor and not bool(world.layout.get("sky_void", false)) and not bool(world.rules.get("sky_void", false)):
			material.set_shader_parameter("map_size", Vector2(world.size))
			material.set_shader_parameter("fog_range", Vector2(BOUNDARY_FOG_START, BOUNDARY_FOG_END))
	if indoor and not black_stage:
		bind_contact_field(cave)
	bind_painted_pools()


func bind_contact_field(cave: bool) -> void:
	if world.surface_materials.is_empty():
		return
	var image := bake_contact_field()
	if image == null:
		return
	var field := ImageTexture.create_from_image(image)
	var materials := world.surface_materials.duplicate()
	var atlas_texture: Texture2D = materials[0].get_shader_parameter("tiles")
	# The builder's floor uses its standard atlas material. Give that batch the
	# same indirect contact data as its wall and furniture geometry.
	for node in world.get_children():
		if not node is MeshInstance3D or node.mesh == null or node.mesh.get_surface_count() == 0:
			continue
		var base := node.get_active_material(0) as StandardMaterial3D
		if (base == null or base.albedo_texture != atlas_texture
				or base.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR):
			continue
		var floor_material := ShaderMaterial.new()
		floor_material.shader = World.SURFACE
		floor_material.set_shader_parameter("tiles", base.albedo_texture)
		floor_material.set_shader_parameter("pbr_normal", base.normal_texture)
		floor_material.set_shader_parameter("pbr_orm", base.ao_texture)
		floor_material.set_shader_parameter("pbr_enabled", base.normal_enabled)
		floor_material.set_shader_parameter("ground_surface", true)
		floor_material.set_shader_parameter("cave_material", 2 if ice else int(cave))
		node.material_override = floor_material
		materials.append(floor_material)
	if world.shadow_material != null:
		materials.append(world.shadow_material)
	for material: ShaderMaterial in materials:
		material.set_shader_parameter("contact_enabled", true)
		material.set_shader_parameter("contact_field", field)
		material.set_shader_parameter("contact_origin", world.global_position)
		material.set_shader_parameter("contact_inverse_size", Vector2.ONE / Vector2(world.size))


func bake_contact_field() -> Image:
	if world.size.x <= 0 or world.size.y <= 0:
		return null
	var dimensions := world.size * CONTACT_PIXELS_PER_TILE
	var field := Image.create_empty(dimensions.x, dimensions.y, false, Image.FORMAT_RGBAH)
	# Support edges are the lower edges of the actual risers, walls and furniture
	# legs. Keep the supporting height alongside coverage so a floor contact
	# cannot reappear a storey up or on top of the furniture.
	for batch in [world.volumes, world.solid, world.ground]:
		var textured: bool = batch != world.volumes and not world.atlas.pictures.is_empty()
		for offset in range(0, batch.indices.size(), 3):
			var first: int = batch.indices[offset]
			if absf(batch.normals[first].y) > 0.65:
				continue
			for edge in range(3):
				var i: int = batch.indices[offset + edge]
				var j: int = batch.indices[offset + (edge + 1) % 3]
				var apex: int = batch.indices[offset + (edge + 2) % 3]
				var a: Vector3 = batch.vertices[i]
				var b: Vector3 = batch.vertices[j]
				var low := maxf(a.y, b.y)
				var rise: float = batch.vertices[apex].y - low
				var length := Vector2(a.x - b.x, a.z - b.z).length()
				if absf(a.y - b.y) > 0.042 or rise < 0.065 or length < 0.037:
					continue
				var center := Vector2(a.x + b.x, a.z + b.z) * 0.5
				if absf(low - world.ground_height(center)) > 0.26:
					continue
				var radius := lerpf(0.23, 0.43, smoothstep(0.16, 0.9, length))
				var amount := lerpf(0.36, 0.58, smoothstep(0.08, 0.62, rise))
				if not textured:
					paint_contact(field, a, b, radius, amount)
					continue
				# Cutout furniture sometimes touches with two feet and an empty
				# span between them. Read the actual atlas above the bottom edge.
				var slices := maxi(1, ceili(length * 8.0))
				for slice in range(slices):
					var start := float(slice) / slices
					var end := float(slice + 1) / slices
					var uv: Vector2 = batch.coords[i].lerp(batch.coords[j], (start + end) * 0.5)
					uv = uv.lerp(batch.coords[apex], minf(0.16, 0.045 / rise))
					if contact_texel_is_solid(uv):
						paint_contact(field, a.lerp(b, start), a.lerp(b, end), radius, amount)
	for cell: Vector2i in world.tabletop_cells:
		var at := Vector2(cell) + Vector2(0.5, 0.5)
		var base := Vector3(at.x, world.ground_height(at), at.y)
		paint_contact(field, base - Vector3.RIGHT * 0.29, base + Vector3.RIGHT * 0.29, 0.67, 0.23)
	return field


func contact_texel_is_solid(uv: Vector2) -> bool:
	return world.atlas.opaque_at(uv * Vector2(world.atlas.size))


static func paint_contact(field: Image, a: Vector3, b: Vector3, radius: float, amount: float) -> void:
	var first := Vector2(a.x, a.z)
	var last := Vector2(b.x, b.z)
	var margin := Vector2.ONE * radius
	var low := Vector2i(((first.min(last) - margin) * CONTACT_PIXELS_PER_TILE).floor()).max(Vector2i.ZERO)
	var high := Vector2i(((first.max(last) + margin) * CONTACT_PIXELS_PER_TILE).ceil()).min(field.get_size())
	var segment := last - first
	for z in range(low.y, high.y):
		for x in range(low.x, high.x):
			var point := (Vector2(x, z) + Vector2(0.5, 0.5)) / CONTACT_PIXELS_PER_TILE
			var along := clampf((point - first).dot(segment) / segment.length_squared(), 0.0, 1.0)
			var distance := point.distance_to(first + segment * along)
			var occlusion := amount * (1.0 - smoothstep(0.025, radius, distance))
			if occlusion > field.get_pixel(x, z).r:
				field.set_pixel(x, z, Color(occlusion, occlusion * lerpf(a.y, b.y, along), 0.0, 1.0))


func add_room_shadow_walls() -> void:
	var batch := World.Meshes.Batch.new()
	for x: int in world.building_columns:
		for span: Dictionary in world.building_columns[x]:
			if not span.get("cutaway", false):
				continue
			var base := float(span["base"])
			var back := float(span["back"])
			var front := float(span["front"])
			world.box(batch, Vector3(x, base, back), Vector3(1.0, World.INDOOR_WALL_FULL, front - back), Rect2(), Color.WHITE)
	# A cutout can expose both sides of a gap between rooms. Only close edges
	# that face another floor across that gap so doorways stay open.
	for cell: Vector2i in world.diorama_floor:
		for side in World.SIDES:
			if world.diorama_floor.has(cell + side):
				continue
			var opposite_room := false
			for span in range(2, 5):
				if world.diorama_floor.has(cell + side * span):
					opposite_room = true
					break
			if not opposite_room:
				continue
			var base := world.ground_height(Vector2(cell) + Vector2(0.5, 0.5))
			var start := Vector3(cell.x + maxi(0, side.x), base, cell.y + maxi(0, side.y))
			var across := Vector3(absi(side.y), 0, absi(side.x))
			batch.quad(start, across, Vector3.UP * World.INDOOR_WALL_FULL, Rect2())
	var material := StandardMaterial3D.new()
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	var walls := batch.emit(world, material)
	if walls != null:
		walls.name = "RoomLightOccluders"
		walls.layers = ROOM_SHADOW_LAYER
		walls.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY


func bind_painted_pools() -> void:
	var sheet: String = world.map["tileset"].get("image_name", "")
	var fountain := sheet == "0-蓬莱岛"
	if not fountain and sheet != "0-浴室":
		return
	var area := Rect2i(0, 46, 3, 2) if fountain else Rect2i(0, 2, 4, 3)
	var atlas_cells := {}
	for y in range(area.position.y, area.end.y):
		for x in range(area.position.x, area.end.x):
			var id := XP.tile_id([x, y])
			var token: Variant = "upright/%d" % id if fountain else id
			if world.atlas.regions.has(token):
				var region: Rect2 = world.atlas.regions[token]
				atlas_cells[World.Meshes.Atlas.slot_cell(region.position)] = true
	if atlas_cells.is_empty():
		return
	# Use the existing horizontal faces so the highlight follows the painted
	# basins, with the tile-color mask leaving the stone and grout intact.
	var batch := world.solid if fountain else world.ground
	var overlay := World.Meshes.Batch.new()
	overlay.vertices = batch.vertices
	overlay.normals = batch.normals
	overlay.tangents = batch.tangents
	overlay.colors = batch.colors
	overlay.coords = batch.coords
	overlay.alternate = batch.alternate
	for offset in range(0, batch.indices.size(), 3):
		var first := batch.indices[offset]
		var slot := World.Meshes.Atlas.slot_cell(batch.coords[first] * Vector2(world.atlas.size))
		if batch.normals[first].y < 0.75 or not atlas_cells.has(slot):
			continue
		overlay.indices.append_array(batch.indices.slice(offset, offset + 3))
	if overlay.indices.is_empty():
		return
	painted_water = ShaderMaterial.new()
	painted_water.shader = World.WATER
	painted_water.set_shader_parameter("painted_pool", 1 if fountain else 2)
	painted_water.set_shader_parameter("tiles", world.surface_materials[0].get_shader_parameter("tiles"))
	overlay.emit(world, painted_water, Vector2i.ONE, false).name = "PaintedPoolWater"


func add_fixture_lights(layout: Dictionary) -> void:
	var calibrated: Array[Dictionary] = []
	var sheet: String = world.map["tileset"].get("image_name", "")
	var room_sheet := indoor and sheet == "0-通用房间"
	var street_sheet := not indoor and sheet == "0-杜王町"
	var fixtures := ROOM_FIXTURES if room_sheet else (STREET_FIXTURES if street_sheet else {})
	var authored: Array = layout.get("lights", [])
	var authored_emitters := {}
	for light: Dictionary in authored:
		for entry: Dictionary in light.get("emissive", []):
			authored_emitters[world.to_key(entry["cell"])] = true
	for key: Vector3i in world.surfaces:
		if key.z >= world.layers.size() or authored_emitters.has(key):
			continue
		var id := world.tile_at(key)
		if id < XP.TILESET_START:
			continue
		var coord := XP.atlas_coord(id)
		var fixture: Array = fixtures.get(coord, [])
		var glass: Vector4 = STREET_GLASS.get(coord, Vector4.ZERO) if street_sheet else Vector4.ZERO
		if fixture.is_empty() and (glass != Vector4.ZERO or world.rule_for(id).get("light", "") == "window"):
			var y := 16 if glass == Vector4.ZERO else (24 if coord.y == 32 else 9)
			fixture = ["window", Vector2i(16, y)]
		if fixture.is_empty() or (not authored.is_empty() and fixture[0] != "window"):
			continue
		if fixture[0] == "window" and absf((world.surfaces[key]["down"] as Vector3).y) < 0.12:
			continue
		var definition := anchored_fixture(key, id, fixture[0], fixture[1])
		if glass != Vector4.ZERO:
			definition["fixture_mask"] = 4
			definition["pane_bounds"] = glass / XP.TILE
		var point := XP.vec3(definition["position"])
		var nearby := calibrated.find_custom(func(other: Dictionary) -> bool:
			return (other["fixture_kind"] == fixture[0]
				and point.distance_squared_to(XP.vec3(other["position"])) < 0.72))
		if nearby == -1:
			calibrated.append(definition)
		elif fixture[0] == "window":
			# Adjacent atlas pieces of the same window share a single projected light.
			var shared := calibrated[nearby]
			shared["panes"].append(definition)
			var blend: float = 1.0 / (1 + shared["panes"].size())
			var middle := XP.vec3(shared["position"]).lerp(point, blend)
			shared["position"] = [middle.x, middle.y, middle.z]
			var offset := XP.vec3(shared["beam_origin"]).lerp(XP.vec3(definition["beam_origin"]), blend)
			shared["beam_origin"] = [offset.x, offset.y, offset.z]
	for definition in calibrated:
		add_source(definition)
	if room_sheet and authored.is_empty():
		add_table_candles()
	for automatic in world.auto_lights:
		var p := XP.vec3(automatic["position"])
		if not automatic.has("event_id") and calibrated.any(func(other: Dictionary) -> bool:
				var delta := p - XP.vec3(other["position"])
				return Vector2(delta.x, delta.z).length_squared() < 0.42 and absf(delta.y) < 1.25):
			continue
		var definition := automatic.duplicate()
		if indoor and definition["kind"] == "omni":
			# Warm-colored upholstery and flowerpots match the legacy color heuristic.
			# In calibrated sheets use only positively identified fixtures or events.
			if (room_sheet or sheet == "0-浴室") and not definition.has("event_id"):
				var entries: Array = definition.get("emissive", [])
				if entries.is_empty():
					continue
				var key := world.to_key(entries[0]["cell"])
				if not world.rule_for(world.tile_at(key)).has("light"):
					continue
			definition["range"] = minf(3.2, float(definition["range"]))
			definition["energy"] = [1.12, 1.40, 1.83]
			if definition.has("emissive"):
				definition["emission"] = [0.43, 0.62, 0.91]
		add_source(definition)
	# An enclosed booth with no emissive artwork still gets a little bounced fill.
	# It has no beam or visible emitter and is anchored over the occupied floor.
	if indoor and local_lights.is_empty() and not world.is_cave_style() and world.diorama_floor.size() <= 55:
		var cell := XP.grid(layout["spawn"])
		if world.diorama_floor.has(cell):
			var p := Vector2(cell) + Vector2(0.5, 0.5)
			add_source({"kind": "omni", "position": [p.x, world.ground_height(p) + 1.92, p.y],
				"range": 3.25, "color": "#ffbf8b", "energy": [0.79, 0.97, 1.30], "attenuation": 1.25})


# Use only mounted door graphics, with the same page and visibility checks as
# other event fixtures. No prop, marker, or new shadow caster is added.
func add_porch_lights(porch: Dictionary) -> void:
	for event: Dictionary in world.map["events"]:
		var cell := Vector2i(event["x"], event["y"])
		for page: Dictionary in event["pages"]:
			var graphic: String = page["character_name"]
			if graphic not in porch["graphics"]:
				continue
			var mount := world.fixture_placement(cell, graphic)
			if mount.is_empty():
				continue
			var at := XP.vec3(mount["position"]) + PORCH_OFFSET
			var source := {"kind": "spot", "position": [at.x, at.y, at.z],
				"direction": [0, -1, -0.28], "angle": 57.0, "attenuation": 0.77,
				"range": porch["range"], "energy": porch["energy"], "color": porch["color"],
				"event_id": event["id"], "event_graphic": graphic, "fixture_kind": "porch"}
			source["enabled"] = event_matches_light(source, XP.default_page(event))
			add_source(source)
			break


# A few soft overhead pools model ambient task lighting in a furnished
# interior. These never emit from sprites or register as game fixtures.
func add_furniture_bounce() -> void:
	if world.room_geometry == null or not world.layout.get("lights", []).is_empty():
		return
	var points: Array[Vector2] = []
	for item: Dictionary in world.room_tables:
		var middle := Vector2(item.cell) + Vector2(item.parts.size()*0.5, 1.5)
		if item.counter:
			points.push_front(middle)
		else:
			points.append(middle)
	for item: Dictionary in world.room_cabinets:
		if item.kind == "cutaway":
			continue
		points.append(Vector2(item.key.x + 0.5*item.width, item.key.y + (1.2 if item.kind=="worktop" else 2.6)))
	var accepted: Array[Vector2] = []
	for spot in points:
		if accepted.size() == 4 or local_lights.size() >= INTERIOR_LIGHT_BUDGET:
			break
		if accepted.any(func(other: Vector2) -> bool: return spot.distance_to(other) < 4.4):
			continue
		var center := Vector3(spot.x,world.ground_height(spot)+3.12,spot.y)
		if local_lights.any(func(other: Dictionary) -> bool:
				var diff := to_local(world.to_global(center)) - (other.light as Light3D).position
				return diff.x*diff.x + diff.z*diff.z < 4.0):
			continue
		add_source({"kind":"spot", "position":[center.x-0.7,center.y,center.z+0.86],
			"direction":[0.7,-2.4,-0.86], "angle":53.0, "range":6.0, "attenuation":0.69,
			"color":"#ffcb88", "energy":[2.2,3.1,3.65]})
		var light: Light3D = local_lights.back().light
		light.shadow_enabled = false
		light.light_specular = 0.17
		accepted.append(spot)


func add_table_candles() -> void:
	var candle_id := XP.tile_id(TABLE_CANDLE_COORD)
	for cell: Vector2i in world.tabletop_cells:
		var support: Dictionary = world.tabletop_cells[cell]
		for layer in range(int(support["layer"]) + 1, world.layers.size()):
			var key := Vector3i(cell.x, cell.y, layer)
			if world.tile_at(key) != candle_id or world.surfaces.has(key):
				continue
			var floor_y := world.ground_height(Vector2(cell) + Vector2(0.5, 0.5))
			var top := Vector3(cell.x, floor_y + float(support["height"]) +
				World.LAYER_GAP * (layer - int(support["layer"])) + 0.003, cell.y)
			var p := top + Vector3(0.47, 0.29, 0.53)
			add_source({"kind": "omni", "position": [p.x, p.y, p.z], "color": "#ffc587",
				"range": 3.1, "energy": [0.68, 1.0, 1.35], "attenuation": 0.93,
				"emission": [0.85, 1.05, 1.25], "pane_tile": candle_id, "fixture_mask": 2,
				"tabletop": top, "flicker": 0.06})


func anchored_fixture(key: Vector3i, id: int, kind: String, pixel: Vector2i) -> Dictionary:
	var surface: Dictionary = world.surfaces[key]
	var origin: Vector3 = surface["top"] + surface["across"] * (pixel.x / 32.0) + surface["down"] * (pixel.y / 32.0)
	var front := (surface["down"] as Vector3).cross(surface["across"]).normalized()
	var window := kind == "window"
	var hearth := kind == "hearth"
	var street := kind == "street"
	var p := origin + front * (0.19 if window else 0.24) + Vector3.UP * (0.04 if window else 0.14)
	var definition := world.inferred_light(kind, p)
	definition["fixture_kind"] = kind
	definition["position"] = [p.x, p.y, p.z]
	definition["emissive"] = [{"cell": [key.x, key.y, key.z], "rects": [[0, 0, 32, 32]]}]
	definition["pane_tile"] = id
	definition["fixture_mask"] = (1 if indoor else 0) if window else 2
	if window:
		var direction := front + Vector3.DOWN * 0.76
		var beam_start := origin + front * 0.075
		definition["color"] = "#ffbc7c"
		definition["energy"] = [2.55, 2.25, 2.70] if indoor else [0.0, 1.05, 2.08]
		definition["emission"] = [0.29, 0.77, 1.26] if indoor else [0.0, 0.66, 1.30]
		definition["range"] = 4.3 if indoor else 4.5
		definition["angle"] = 41.0
		definition["direction"] = [direction.x, direction.y, direction.z]
		definition["beam_origin"] = [beam_start.x, beam_start.y, beam_start.z]
		definition["panes"] = []
	elif street:
		definition["color"] = "#ffc584"
		definition["range"] = 4.85
		definition["energy"] = [0.04, 1.16, 3.32]
		definition["emission"] = [0.0, 0.59, 1.29]
		definition["fixture_mask"] = 3
		definition["shadow"] = true
		definition["pane_bounds"] = Vector4(0.01, 0.03, 0.99, 0.65)
	else:
		definition["energy"] = [1.12, 1.48, 1.94]
		definition["emission"] = [0.54, 0.73, 1.08]
		definition["range"] = 3.3 if hearth else 3.05
		definition["flicker"] = 0.085 if hearth else 0.035
		if kind == "candle":
			definition["range"] = 2.55
			definition["pane_bounds"] = Vector4(0.0, 0.0, 1.0, 0.68)
			definition["flicker"] = 0.065
		if hearth:
			# The original hearth art is unlit. Keep the reflected fire inside the opening.
			definition.erase("pane_tile")
			definition["emissive"][0]["rects"] = [[8, 23, 16, 9]]
			definition["flame"] = true
	return definition


func add_source(definition: Dictionary) -> void:
	if (indoor and definition["kind"] == "omni" and definition.has("cell")
			and world.map["tileset"].get("image_name", "") == "0-通用房间"):
		var key := world.to_key(definition["cell"])
		var table: Dictionary = world.tabletop_cells.get(Vector2i(key.x, key.y), {})
		if not table.is_empty() and key.z > int(table["layer"]) and world.tile_at(key) == XP.tile_id(TABLE_CANDLE_COORD):
			# The upper flame and seats share a pool that extends beyond the table edge.
			definition = definition.merged({"range": maxf(definition["range"], 3.1), "attenuation": 0.93}, true)
	var light: Light3D
	if definition["kind"] == "spot":
		var spot := SpotLight3D.new()
		spot.spot_range = float(definition["range"])
		spot.spot_angle = float(definition["angle"])
		spot.spot_attenuation = float(definition.get("attenuation", 0.91))
		light = spot
	else:
		var omni := OmniLight3D.new()
		omni.omni_range = float(definition["range"])
		omni.omni_attenuation = float(definition.get("attenuation", 1.02 if indoor else 1.23))
		light = omni
	light.position = to_local(world.to_global(XP.vec3(definition["position"])))
	light.light_color = Color(definition["color"])
	light.light_volumetric_fog_energy = float(definition.get("fog", 0.0))
	light.light_size = 0.17 if indoor else 0.20
	light.light_specular = 0.33
	light.shadow_enabled = indoor or definition.get("shadow", false)
	light.shadow_caster_mask &= ~CANOPY_SHADOW_LAYER
	light.distance_fade_enabled = true
	light.distance_fade_begin = 56.0
	light.distance_fade_length = 16.0
	light.distance_fade_shadow = 56.0
	light.shadow_bias = 0.018
	light.shadow_normal_bias = 0.24
	add_child(light)
	var beam: MeshInstance3D
	var window_states: Array[Dictionary] = []
	if light is SpotLight3D:
		var direction := XP.vec3(definition["direction"]).normalized()
		var global_direction := (world.global_basis * direction).normalized()
		var up := Vector3.FORWARD if absf(global_direction.dot(Vector3.UP)) > 0.98 else Vector3.UP
		light.look_at(light.global_position + global_direction, up)
		if definition.get("gobo", false):
			light.light_projector = gobo_texture()
			# Forward+ projects the cookie through the positional shadow atlas.
			light.shadow_enabled = true
		if definition.get("beam", false) and not definition.has("event_id"):
			var origin := XP.vec3(definition.get("beam_origin", definition["position"]))
			if indoor and definition.get("gobo", false) and presets.any(func(p: Dictionary) -> bool: return p.has("window")):
				# Confine the projected frame to the central rays. A broad cone
				# puts almost all its light directly under the sill at sunset.
				light.spot_angle = minf(light.spot_angle, 22.5)
				light.spot_attenuation = 0.38
				# Keep the authored arrays intact for reloads.
				definition = definition.duplicate()
				definition["energy"] = definition["energy"].duplicate()
				definition["emission"] = definition.get("emission", [0, 0, 0]).duplicate()
				window_states = project_window(definition, origin, direction)
			var reach := beam_reach(origin, direction, light.spot_range) if window_states.is_empty() else float(window_states[0].reach)
			if reach >= 0.4 or window_states.any(func(p: Dictionary) -> bool: return p.reach >= 0.4):
				beam = make_beam(origin, direction, light.light_color, reach)
	var emitter: Node3D
	var materials: Array[ShaderMaterial] = []
	if definition.has("emissive") or definition.has("tabletop"):
		emitter = Node3D.new()
		emitter.name = "FixtureEmission"
		world.add_child(emitter)
		for part: Dictionary in [definition] + definition.get("panes", []):
			var mesh := source_emitter(part, light.light_color)
			if mesh != null:
				materials.append(mesh.get_active_material(0))
				mesh.reparent(emitter, false)
	if not window_states.is_empty():
		window_lights.append({"light": light, "materials": materials, "beam": beam,
			"states": window_states, "current": window_states[0]})
	local_lights.append({"light": light, "materials": materials, "emitter": emitter, "definition": definition,
		"beam": beam, "enabled": definition.get("enabled", true), "energy": 0.0, "emission": 0.0})


func source_emitter(definition: Dictionary, color: Color) -> MeshInstance3D:
	var material := ShaderMaterial.new()
	material.shader = WINDOW_GLASS if definition.has("pane_tile") else EMITTER
	material.set_shader_parameter("tint", color)
	var flame: bool = definition.get("flame", false)
	if definition.has("pane_tile"):
		var id: int = definition["pane_tile"]
		if not pane_textures.has(id):
			var pane := world.assets.tile(id)
			if pane == null:
				return null
			pane_textures[id] = ImageTexture.create_from_image(pane)
		material.set_shader_parameter("pane", pane_textures[id])
		material.set_shader_parameter("fixture_mask", definition.get("fixture_mask", 0))
		material.set_shader_parameter("pane_bounds", definition.get("pane_bounds", Vector4(0, 0, 1, 1)))
	else:
		material.set_shader_parameter("flame", flame)
	if definition.has("tabletop"):
		var batch := World.Meshes.Batch.new()
		batch.quad(definition["tabletop"], Vector3.RIGHT, Vector3.BACK, Rect2(Vector2.ZERO, Vector2.ONE))
		return batch.emit(world, material, Vector2i.ONE, false)
	return world.emitter_mesh(definition["emissive"], material, flame)


static func gobo_texture() -> ImageTexture:
	if window_gobo != null:
		return window_gobo
	var image := Image.create_empty(96, 96, true, Image.FORMAT_RGBA8)
	for y in range(96):
		for x in range(96):
			var uv := (Vector2(x, y) + Vector2(0.5, 0.5)) / 96.0
			var half_width := lerpf(0.21, 0.34, uv.y)
			var frame := (1.0 - smoothstep(half_width - 0.075, half_width, absf(uv.x - 0.5)))
			frame *= smoothstep(0.13, 0.25, uv.y) * (1.0 - smoothstep(0.75, 0.90, uv.y))
			var upright := smoothstep(0.017, 0.038, absf(uv.x - 0.5))
			var crossbar := smoothstep(0.023, 0.055, absf(uv.y - 0.49))
			var light := frame * lerpf(0.12, 1.0, upright * crossbar)
			image.set_pixel(x, y, Color(light, light, light, 1.0))
	image.generate_mipmaps()
	window_gobo = ImageTexture.create_from_image(image)
	return window_gobo


func project_window(definition: Dictionary, origin: Vector3, axis: Vector3) -> Array[Dictionary]:
	# Sideways shift is relative to the pane, so even a rotated window shines inward.
	var front := Vector3(axis.x, 0, axis.z).normalized()
	var side := Vector3.UP.cross(front)
	var projections: Array[Dictionary] = []
	for index in presets.size():
		var pane: Dictionary = presets[index].get("window", {})
		var direction := axis
		if pane.has("direction") and not front.is_zero_approx():
			var ray := XP.vec3(pane["direction"])
			direction = (front * ray.z + side * ray.x + Vector3.UP * ray.y).normalized()
		var distance := float(pane.get("range", definition["range"]))
		definition["energy"][index] *= float(pane.get("power", 1.0))
		definition["emission"][index] *= float(pane.get("emission", 1.0))
		projections.append({"direction": direction, "range": distance,
			"color": Color(pane.get("color", definition["color"])),
			"reach": beam_reach(origin, direction, distance)})
	return projections


func update_windows(weight: float) -> void:
	for item in window_lights:
		var start: Dictionary = item.start
		var target: Dictionary = item.states[state]
		var direction: Vector3 = start.direction.lerp(target.direction, weight).normalized()
		var tint: Color = start.color.lerp(target.color, weight)
		var distance := lerpf(start.range, target.range, weight)
		var reach := lerpf(start.reach, target.reach, weight)
		item.current = {"direction": direction, "color": tint, "range": distance, "reach": reach}
		var spot: SpotLight3D = item.light
		spot.look_at(spot.global_position + world.global_basis * direction)
		spot.light_color = tint
		spot.spot_range = distance
		for material: ShaderMaterial in item.materials:
			material.set_shader_parameter("tint", tint)
		var beam: MeshInstance3D = item.beam
		if beam != null:
			beam.basis = beam_basis(direction, reach)
			beam.material_override.set_shader_parameter("tint", tint)


func beam_reach(origin: Vector3, direction: Vector3, distance: float) -> float:
	var reach := distance * 0.62
	if indoor:
		# End the shaft at the supporting floor or the first opening into the void.
		var entered := false
		for step in range(1, ceili(reach / 0.14) + 1):
			var span := step * 0.14
			var p := origin + direction * span
			var cell := Vector2i(floori(p.x), floori(p.z))
			if not world.diorama_floor.has(cell) and not entered and span < 0.55:
				continue
			if not world.diorama_floor.has(cell) or p.y <= world.ground_height(Vector2(p.x, p.z)) + 0.10:
				reach = span - 0.14
				break
			var blocked: bool = world.building_columns.get(cell.x, []).any(func(wall: Dictionary) -> bool:
				return (wall.get("cutaway", false) and p.z > float(wall["back"]) + 0.03
					and p.z < float(wall["front"]) - 0.02 and p.y <= float(wall["base"]) + World.INDOOR_WALL_FULL))
			if blocked:
				reach = span - 0.14
				break
			entered = true
		if not entered:
			return 0.0
	return reach if reach >= 0.4 else 0.0


static func beam_basis(direction: Vector3, reach: float) -> Basis:
	var wing := direction.cross(Vector3.UP).normalized()
	if wing.length_squared() < 0.01:
		wing = Vector3.RIGHT
	return Basis(wing, direction.cross(wing), direction * maxf(0.001, reach))


func make_beam(origin: Vector3, direction: Vector3, color: Color, reach: float) -> MeshInstance3D:
	var beam := MeshInstance3D.new()
	beam.transform = Transform3D(beam_basis(direction, reach), origin)
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for index in range(4):
		var uv := Vector2(index % 2, 1 if index >= 2 else 0)
		mesh.set_uv(uv)
		mesh.add_vertex(Vector3((uv.x * 2.0 - 1.0) * lerpf(0.19, 0.47, uv.y), 0.0, uv.y))
	beam.mesh = mesh.commit()
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := ShaderMaterial.new()
	material.shader = WINDOW_BEAM
	material.set_shader_parameter("tint", color)
	beam.material_override = material
	world.add_child(beam)
	return beam


static func event_matches_light(definition: Dictionary, state: Dictionary) -> bool:
	return state.get("page_index") != null and not state.get("transparent", false) \
		and state.get("character_name", "") == definition["event_graphic"] and float(state.get("opacity", 0)) > 0 \
		and (not definition.has("event_direction") or state.get("direction") == definition["event_direction"])


func update_event_lights(events: Dictionary) -> void:
	for item in local_lights:
		var definition: Dictionary = item["definition"]
		if not definition.has("event_id"):
			continue
		var actor: Node3D = events.get(int(definition["event_id"]))
		var available: bool = actor != null and actor.state.get("page_index") != null and not actor.state["transparent"]
		if available:
			var graphic: String = actor.state["character_name"]
			if definition.has("event_graphic"):
				available = event_matches_light(definition, actor.state)
			else:
				available = definition.get("event_named", false) or not World.Spatial.emitter_kind(graphic).is_empty()
			var offset := PORCH_OFFSET if definition.get("fixture_kind") == "porch" else Vector3(0, 0.98, 0.13)
			item["light"].position = to_local(actor.global_position + offset)
		item["enabled"] = available


func add_fireflies(definition: Dictionary) -> void:
	fireflies = make_motes(definition)
	fireflies.name = "Fireflies"
	particles_material = (fireflies.draw_pass_1 as QuadMesh).material


func make_motes(definition: Dictionary) -> GPUParticles3D:
	var particles := GPUParticles3D.new()
	particles.position = XP.vec3(definition["center"])
	var spread := XP.vec3(definition["extents"])
	particles.amount = int(definition["amount"])
	particles.lifetime = 4.5
	particles.preprocess = 2.0
	particles.visibility_aabb = AABB(-spread - Vector3.ONE * 2.0, spread * 2.0 + Vector3.ONE * 4.0)
	particles.use_fixed_seed = true
	particles.seed = 719
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var motion := ParticleProcessMaterial.new()
	motion.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	motion.emission_box_extents = spread
	motion.gravity = Vector3(0, 0.025, 0)
	motion.direction = Vector3(0.45, 0.54, 0.15)
	motion.spread = 130
	motion.initial_velocity_min = 0.045
	motion.initial_velocity_max = 0.28
	motion.scale_min = 0.38
	motion.scale_max = 1.2
	var lifetime := Curve.new()
	lifetime.add_point(Vector2(0, 0))
	lifetime.add_point(Vector2(0.24, 0.95))
	lifetime.add_point(Vector2(0.63, 0.56))
	lifetime.add_point(Vector2(1, 0))
	var scale_curve := CurveTexture.new()
	scale_curve.curve = lifetime
	motion.scale_curve = scale_curve
	particles.process_material = motion
	var radial := GradientTexture2D.new()
	var gradient := Gradient.new()
	gradient.set_color(0, Color.WHITE)
	gradient.add_point(0.28, Color(1, 1, 1, 0.75))
	gradient.set_color(2, Color(1, 1, 1, 0))
	radial.gradient = gradient
	radial.fill = GradientTexture2D.FILL_RADIAL
	radial.fill_from = Vector2(0.5, 0.5)
	radial.fill_to = Vector2(1.0, 0.5)
	radial.width = 16
	radial.height = 16
	var material := StandardMaterial3D.new()
	material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	material.albedo_texture = radial
	material.albedo_color = Color(definition["color"])
	material.emission_enabled = true
	material.emission = Color(definition["color"])
	material.emission_energy_multiplier = 0.71
	var mote := QuadMesh.new()
	mote.size = Vector2.ONE * float(definition.get("size", 0.083))
	mote.material = material
	particles.draw_pass_1 = mote
	add_child(particles)
	return particles


func set_state(index: int, immediate: bool = false) -> void:
	if portals != null:
		portals.begin_transition()
	var previous := state
	state = index
	from = current.duplicate()
	to = presets[index]
	progress = 1.0 if immediate else 0.0
	if from.is_empty():
		from = presets[previous]
	for item in window_lights:
		item.start = item.current
	for item in local_lights:
		item["from_energy"] = item["energy"]
		item["from_emission"] = item["emission"]
	apply_state(progress)


func advance(delta: float) -> void:
	elapsed += delta
	if tower != null:
		update_tower_view()
	update_panorama()
	if profiled:
		var loss := screen_light_loss()
		if loss != tone_loss:
			tone_loss = loss
			apply_lighting()
	if progress < 1.0:
		progress = minf(progress + delta / maxf(transition_seconds, 0.001), 1.0)
		apply_state(smoothstep(0.0, 1.0, progress))
	else:
		animate_weather(1.0)
	if dust != null:
		var camera := get_viewport().get_camera_3d()
		if camera != null:
			var forward := -camera.global_basis.z
			var focus := camera.global_position + forward * (camera.global_position.y / maxf(0.15, -forward.y))
			dust.position = Vector3(focus.x, world.ground_height(Vector2(focus.x, focus.z)) + 1.8, focus.z)
	if canopy != null and canopy.visible and int(elapsed * 8.0) != canopy_tick:
		canopy_tick = int(elapsed * 8.0)
		canopy.position.x = world.size.x * 0.5 + sin(elapsed * 0.15) * 0.64
		canopy.position.z = world.size.y * 0.5 + sin(elapsed * 0.10) * 0.48


# Live frames update the overlay after daylight. Still captures prepare it first.
# Read the same authored RGB offset without changing RGSS tone, gray or fades.
func screen_light_loss() -> Vector3:
	var host := get_parent()
	var live: Variant = host.get("live")
	var tone := Vector4.ZERO
	if live is Dictionary and live.has("screen"):
		var values: Array = live["screen"]["tone"]
		tone = Vector4(values[0], values[1], values[2], values[3]) / 255.0
	else:
		var overlay: Variant = host.get("overlay")
		if overlay != null and overlay.screen_tone.visible:
			tone = overlay.tone_material.get_shader_parameter("tone")
	return Vector3(-tone.x, -tone.y, -tone.z).max(Vector3.ZERO)


func apply_lighting() -> void:
	var ambient: Color = current["ambient"]
	var key: Color = current["sun"]
	var energy := float(current["ambient_energy"])
	var sun_energy := float(current["sun_energy"])
	if tone_loss != Vector3.ZERO:
		# Leave headroom for subtractive XP night scenes. Cap compensation so
		# a deliberate fade can continue all the way to black.
		var peak := tone_loss[tone_loss.max_axis_index()]
		var blend := clampf(peak / 0.43, 0.0, 1.0)
		var light := Vector3.ONE - (Vector3.ONE * peak - tone_loss) * 0.75
		var fill := Color(light.x, light.y, light.z)
		ambient = ambient.lerp(fill, blend * 0.94)
		key = key.lerp(fill, blend * 0.72)
		energy = lerpf(energy, 1.20 if indoor else 0.97, blend * (0.4 + 0.6 * blend))
		sun_energy = lerpf(sun_energy, 0.66 if indoor else 1.54, blend)
	environment.ambient_light_color = ambient
	environment.ambient_light_energy = energy
	sun.light_color = key
	sun.light_energy = sun_energy


func apply_state(weight: float) -> void:
	if portals != null:
		portals.set_hour(state, weight)
	for field in ["ambient", "sun", "sky", "fog", "water", "sun_direction", "dust_color", "panorama_tint"]:
		current[field] = from[field].lerp(to[field], weight)
	for field in ["ambient_energy", "sun_energy", "fog_density", "exposure", "shadow", "fireflies",
			"night_amount", "sun_shadow", "sun_angle", "shadow_blur", "glow_threshold", "player_fill",
			"saturation", "vignette", "dust_opacity"]:
		current[field] = lerpf(float(from[field]), float(to[field]), weight)
	if vignette != null:
		vignette.set_shader_parameter("strength", current["vignette"])
	update_windows(weight)
	apply_lighting()
	environment.tonemap_exposure = current["exposure"]
	environment.glow_hdr_threshold = current["glow_threshold"]
	environment.adjustment_saturation = current["saturation"]
	environment.adjustment_enabled = not is_equal_approx(environment.adjustment_saturation, 1.0)
	environment.fog_light_color = current["fog"]
	environment.background_color = Color.BLACK if black_stage else Color("#120f12")
	# At the audit camera's 55-tile distance, aerial veiling stays below 7%.
	environment.fog_density = clampf(float(current["fog_density"]) * 0.18, 0.0, 0.00125)
	var sky_color: Color = current["sky"]
	backdrop.set_shader_parameter("panorama_tint", current["panorama_tint"])
	var horizon := sky_color.lerp(current["fog"], 0.28)
	var below := horizon.darkened(0.24)
	for material in [backdrop, fog_material]:
		if material != null:
			material.set_shader_parameter("sky_top", sky_color)
			material.set_shader_parameter("sky_horizon", horizon)
			material.set_shader_parameter("sky_below", below)
	for group: Dictionary in world.water_groups.values():
		var material: ShaderMaterial = group["material"]
		material.set_shader_parameter("sky_horizon", horizon)
		material.set_shader_parameter("sky_below", below)
	sun.shadow_opacity = current["sun_shadow"]
	sun.light_angular_distance = current["sun_angle"]
	sun.shadow_blur = current["shadow_blur"]
	var direction: Vector3 = current["sun_direction"]
	# At grazing angles a shadow texel covers more of the receiving plane.
	# Prefer a normal offset so that feet still meet their cast shadows.
	var grazing := 1.0 - smoothstep(0.36, 0.72, absf(direction.normalized().y))
	sun.shadow_bias = lerpf(0.035, 0.065, grazing)
	sun.shadow_normal_bias = lerpf(0.65, 1.15, grazing)
	sun.look_at(sun.position + direction)
	if canopy != null:
		canopy.visible = float(current["night_amount"]) < 0.76
	if dust != null:
		var material := (dust.draw_pass_1 as QuadMesh).material as StandardMaterial3D
		var tint: Color = current["dust_color"]
		material.albedo_color = Color(tint, current["dust_opacity"])
		material.emission = tint
	if fireflies != null:
		fireflies.amount_ratio = current["fireflies"]
		fireflies.emitting = float(current["fireflies"]) > 0.015
		particles_material.albedo_color.a = current["fireflies"]
	animate_weather(weight)


func animate_weather(weight: float) -> void:
	var painted_shadow := float(current["shadow"]) * 0.60
	if painted_water != null:
		painted_water.set_shader_parameter("reflection_tint", current["water"])
	if tower != null:
		tower.foothills.update_weather(painted_shadow, current["water"], elapsed)
	else:
		world.update_weather(painted_shadow, current["water"], elapsed)
	for index in range(local_lights.size()):
		var item := local_lights[index]
		var definition: Dictionary = item["definition"]
		var pulse := 1.0 + float(definition.get("flicker", 0)) * (sin(elapsed * 4.2 + index) * 0.68 + sin(elapsed * 7.7 + index) * 0.32)
		item["energy"] = lerpf(float(item["from_energy"]), float(definition["energy"][state]), weight)
		item["emission"] = lerpf(float(item["from_emission"]), float(definition.get("emission", [0, 0, 0])[state]), weight)
		item["light"].light_energy = item["energy"] * pulse
		if item["emitter"] != null:
			item["emitter"].visible = item["enabled"] and item["emission"] > 0.005
			for material: ShaderMaterial in item["materials"]:
				material.set_shader_parameter("energy", item["emission"] * pulse)
		if item["beam"] != null:
			item["beam"].material_override.set_shader_parameter("energy", item["energy"] * pulse)
	update_light_budget()


func bind_fill_receivers() -> void:
	# Include painted ground shadows and slopes so crossing a tile boundary
	# doesn't switch the fill off. Leave roofs, foliage and water alone.
	for node in world.get_children():
		if not node is MeshInstance3D or node.mesh == null or node.mesh.get_surface_count() == 0:
			continue
		var material := node.get_active_material(0) as Material
		if material == null:
			continue
		if material == world.shadow_material or material == world.overlay_material \
				or (material is StandardMaterial3D and material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR) \
				or (material is ShaderMaterial and material.shader == World.SURFACE and material.get_shader_parameter("ground_surface")):
			node.layers |= PLAYER_FILL_LAYER


func update_player_fill() -> void:
	var energy := float(current["player_fill"])
	if energy <= 0.005:
		player_fill.hide()
		return
	# Portal preloading builds the lights before the live actor exists.
	if not is_instance_valid(fill_target):
		fill_target = world.get_node_or_null("RGSSActors/Player") as Node3D
		if fill_target == null:
			fill_target = get_parent().get_node_or_null("Player") as Node3D
	var figure := fill_target.get("figure") as Sprite3D if fill_target != null else null
	player_fill.visible = figure != null and figure.is_visible_in_tree()
	if player_fill.visible:
		# The visibility pass temporarily clears all layers to hide the sprite.
		if figure.layers != 0 and not (figure.layers & PLAYER_FILL_LAYER):
			figure.layers |= PLAYER_FILL_LAYER
		player_fill.global_position = fill_target.global_position + Vector3(0.0, 0.94, 0.28)
		player_fill.light_energy = energy * figure.modulate.a


func update_light_budget() -> void:
	var camera := get_viewport().get_camera_3d()
	var budget := INTERIOR_LIGHT_BUDGET if indoor else EXTERIOR_LIGHT_BUDGET
	if player_fill != null:
		update_player_fill()
		if player_fill.visible:
			budget -= 1
	var candidates: Array[Vector2] = []
	for index in range(local_lights.size()):
		var item := local_lights[index]
		if not item["enabled"] or item["energy"] <= 0.005:
			continue
		var light: Light3D = item["light"]
		var rank := 0.0
		if camera != null:
			rank = camera.global_position.distance_to(light.global_position)
			if not camera.is_position_in_frustum(light.global_position):
				rank += 8.0
			# Keep sources at the cutoff stable as the camera moves past a wall.
			if light.visible:
				rank -= 0.7
		if item["definition"].get("fixture_kind") == "street":
			rank -= 4.0
		candidates.append(Vector2(rank, index))
	candidates.sort_custom(func(a: Vector2, b: Vector2) -> bool:
		return a.x < b.x if not is_equal_approx(a.x, b.x) else a.y < b.y)
	var selected := {}
	for index in range(mini(budget, candidates.size())):
		selected[int(candidates[index].y)] = true
	for index in range(local_lights.size()):
		var item := local_lights[index]
		item["light"].visible = selected.has(index)
		if item["beam"] != null:
			item["beam"].visible = item["light"].visible and item["energy"] > 0.14


# The XP map paints altitude along rows. Rebuild its three connected surfaces
# from the source tiles instead of rotating the scene's individual tile quads.
class KarinTower extends Node3D:
	const FOOT_ART := [1216, 1222, 1243, 1239, 1230, 1224, 1232, 1251, 1238, 1227, 1270, 1240, 1246, 1262]
	const TOP := Walker.TOWER_HEIGHT
	const BASE_ROW := Walker.TOWER_FOOT_Z
	const FRONT := 96.42
	const CLOUD_IDS := [1256, 1257, 1258, 1259, 1260, 1264, 1265, 1266, 1267, 1268, 1272, 1273, 1274]
	var source: World
	var foothills: World

	func build(stage: World) -> void:
		source = stage
		name = "KarinTower"
		build_foothills()
		build_shaft()
		build_deck()
		build_clouds()

	func build_foothills() -> void:
		const FIRST := 77
		var data := source.map.duplicate()
		var cells: Dictionary = source.map["cells"].duplicate()
		data["cells"] = cells
		data["height"] = source.size.y - FIRST
		data["events"] = [] # Event actors belong to RGSS or the preview world.
		for key in ["passage_mask", "occlusion_priority"]:
			cells[key] = cells[key].slice(FIRST)
		var layers := []
		for layer in source.layers.size():
			var rows: Array = source.layers[layer].slice(FIRST, source.size.y, 1, true)
			for y in mini(20, rows.size()):
				for x in range(10, 13):
					if int(rows[y][x]) in FOOT_ART:
						rows[y][x] = 0
				# Only the old tower's painted ground shadow is replaced by its real shadow.
				if layer > 0 and y + FIRST >= 94:
					for x in range(12, 14):
						if int(rows[y][x]) in [392, 412, 420]:
							rows[y][x] = 0
			layers.append(rows)
		cells["tile_ids"] = layers
		foothills = World.new()
		var rules := source.rules.duplicate()
		# Only the elevated deck and shaft float in sky. The separately built
		# foothills need the same opaque substrate and border as an outdoor map.
		rules["sky_void"] = false
		foothills.build(source.assets.game_dir, data, rules, {"space": "exterior"}, true)
		foothills.position.z = FIRST
		add_child(foothills)

	func material_for(image: Image) -> StandardMaterial3D:
		var img := image.duplicate() as Image
		img.generate_mipmaps()
		var material := StandardMaterial3D.new()
		material.albedo_texture = ImageTexture.create_from_image(img)
		material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		material.roughness = 0.96
		return material

	func batch() -> SurfaceTool:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		return st

	func finish(st: SurfaceTool, material: Material, label: String) -> void:
		st.generate_normals()
		var node := MeshInstance3D.new()
		node.name = label
		node.mesh = st.commit()
		node.material_override = material
		add_child(node)

	func quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, uv := Rect2(0, 0, 1, 1)) -> void:
		var corners := [a, b, c, a, c, d]
		var tex := [uv.position, Vector2(uv.end.x, uv.position.y), uv.end, uv.position, uv.end, Vector2(uv.position.x, uv.end.y)]
		for i in 6:
			st.set_uv(tex[i])
			st.add_vertex(corners[i])

	func block(st: SurfaceTool, center: Vector3, size: Vector3, angle := 0.0) -> void:
		var x := Vector3.RIGHT.rotated(Vector3.UP, angle) * size.x * 0.5
		var z := Vector3.BACK.rotated(Vector3.UP, angle) * size.z * 0.5
		var u := Vector3.UP * size.y * 0.5
		var ring := [center - x + z, center + x + z, center + x - z, center - x - z]
		for i in 4:
			var a: Vector3 = ring[i]
			var b: Vector3 = ring[(i + 1) % 4]
			quad(st, a + u, b + u, b - u, a - u, Rect2(0, 0, a.distance_to(b), size.y))
		quad(st, center - x - z + u, center + x - z + u, center + x + z + u, center - x + z + u)

	func build_shaft() -> void:
		var image := Image.create_empty(96, 32, false, Image.FORMAT_RGBA8)
		var ids := [1216, 1243, 1222]
		for i in 3:
			image.blit_rect(source.assets.tile(ids[i]), Rect2i(0, 0, 32, 32), Vector2i(i * 32, 0))
		image.blend_rect(source.assets.tile(1262), Rect2i(0, 0, 32, 32), Vector2i(32, 0))
		var ring := PackedVector2Array([Vector2(9.95, FRONT - 0.89), Vector2(11.0, FRONT), Vector2(12.0, FRONT), Vector2(13.05, FRONT - 0.89), Vector2(13.05, FRONT - 2.1), Vector2(12, FRONT - 2.95), Vector2(11, FRONT - 2.95), Vector2(9.95, FRONT - 2.1)])
		var st := batch()
		for i in ring.size():
			var a := ring[i]
			var b := ring[(i + 1) % ring.size()]
			var col := i if i<3 else 2
			quad(st, Vector3(a.x, TOP, a.y), Vector3(b.x, TOP, b.y), Vector3(b.x, -0.08, b.y), Vector3(a.x, -0.08, a.y), Rect2(col / 3.0, 0, 1.0 / 3.0, 77.08))
		finish(st, material_for(image), "FacetedShaftAndVine")

	func build_deck() -> void:
		var rim := PackedVector2Array([Vector2(8, 8.7), Vector2(15, 8.7), Vector2(18.6, 12), Vector2(18.6, 16.8), Vector2(15, 20.2), Vector2(8, 20.2), Vector2(4.4, 16.8), Vector2(4.4, 12)])
		var floor_batch := batch()
		var wall := batch()
		var trim := batch()
		var pillars := batch()
		var paving := Image.create_empty(16 * 32, 13 * 32, false, Image.FORMAT_RGBA8)
		for y in range(8, 21):
			for x in range(4, 20):
				var id := source.tile_at(Vector3i(x, y, 0))
				var tex := source.assets.tile(id if id in [1187, 1201, 1197] else 1187)
				paving.blit_rect(tex, Rect2i(0, 0, 32, 32), Vector2i(x - 4, y - 8) * 32)
				if x == 11 and y in [17, 18]:
					continue # Recess and steps at the original map transfer opening.
				var cell := PackedVector2Array([Vector2(x, y), Vector2(x + 1, y), Vector2(x + 1, y + 1), Vector2(x, y + 1)])
				for polygon: PackedVector2Array in Geometry2D.intersect_polygons(rim, cell):
					var indices := Geometry2D.triangulate_polygon(polygon)
					for idx in indices:
						var p := polygon[idx]
						floor_batch.set_uv((p - Vector2(4, 8)) / Vector2(16, 13))
						floor_batch.add_vertex(Vector3(p.x, TOP, p.y + TOP))
		# Connected walls, fascia and parapets share each corner. Nothing here is
		# a row of billboard tiles. Keep the opening readable from the south.
		for i in rim.size():
			var a := rim[i] + Vector2(0, TOP)
			var b := rim[(i + 1) % rim.size()] + Vector2(0, TOP)
			var la := a.lerp(Vector2(11.5, TOP + 14.5), 0.08)
			var lb := b.lerp(Vector2(11.5, TOP + 14.5), 0.08)
			quad(wall, Vector3(b.x, TOP, b.y), Vector3(a.x, TOP, a.y), Vector3(la.x, TOP - 2.65, la.y), Vector3(lb.x, TOP - 2.65, lb.y), Rect2(0, 0, a.distance_to(b), 2.65))
			var bottom := Vector3(11.5, TOP - 2.65, TOP + 14.5)
			for vertex: Vector3 in [Vector3(la.x, TOP - 2.65, la.y), Vector3(lb.x, TOP - 2.65, lb.y), bottom]:
				wall.set_uv(Vector2(vertex.x, vertex.z))
				wall.add_vertex(vertex)
			var line := b - a
			var yaw := -line.angle()
			var center := (a + b) / 2.0
			block(trim, Vector3(center.x, TOP - 0.09, center.y), Vector3(line.length(), 0.18, 0.30), yaw)
			block(wall, Vector3(center.x, TOP + 0.18, center.y), Vector3(line.length(), 0.36, 0.24), yaw)
			var count := maxi(1, roundi(line.length() / 1.65))
			for k in count:
				var peak := a.lerp(b, float(k) / count)
				block(trim, Vector3(peak.x, TOP + 0.44, peak.y), Vector3(0.41, 0.24, 0.32), yaw)
		for p: Vector2 in [Vector2(8.5, 9.5), Vector2(14.5, 9.5), Vector2(5.5, 13.5), Vector2(17.5, 13.5), Vector2(5.5, 17.5), Vector2(17.5, 17.5), Vector2(8.5, 19.8), Vector2(14.5, 19.8)]:
			var foot := Vector3(p.x, TOP, p.y + TOP)
			block(trim, foot + Vector3.UP * 0.13, Vector3(0.83, 0.26, 0.83))
			block(pillars, foot + Vector3.UP * 1.00, Vector3(0.53, 1.5, 0.53))
			block(trim, foot + Vector3.UP * 1.83, Vector3(0.76, 0.2, 0.76))
		# The collectible's event sprite is supplied by the original game.
		block(trim, Vector3(11.5, TOP + 0.28, TOP + 13.5), Vector3(0.83, 0.56, 0.83))
		for j in 6:
			var step_top := TOP - 0.08 - float(j) * 0.13
			block(trim, Vector3(11.5, step_top - 0.08, TOP + 17 + (j + 0.5) / 3.0), Vector3(1.0, 0.16, 0.34))
		finish(floor_batch, material_for(paving), "SummitPaving")
		finish(wall, material_for(source.assets.tile(1243)), "ContinuousCornice")
		finish(trim, material_for(source.assets.tile(1187)), "StoneCaps")
		finish(pillars, material_for(source.assets.tile(1289).get_region(Rect2i(10, 3, 12, 26))), "PillarsAndStairs")

	func build_clouds() -> void:
		# XP also uses partial clouds clipped against a map border or the painted
		# tower. Assemble a complete silhouette before placing it in open 3D sky.
		var patterns: Array[ImageTexture] = []
		for width in [3, 4, 5]:
			var shape := Image.create_empty(width * 32, 96, false, Image.FORMAT_RGBA8)
			for y in 3:
				for x in width:
					var col := 0 if x == 0 else (2 if x == width - 1 else 1)
					var id := 1256 + y * 8 + col
					shape.blit_rect(source.assets.tile(id), Rect2i(0, 0, 32, 32), Vector2i(x, y) * 32)
			patterns.append(ImageTexture.create_from_image(shape))
		var tiles := {}
		for layer in source.layers.size():
			for y in range(0, 77):
				for x in source.size.x:
					var id := source.tile_at(Vector3i(x, y, layer))
					if id in CLOUD_IDS: tiles[Vector2i(x, y)] = id
		while not tiles.is_empty():
			var start: Vector2i = tiles.keys()[0]
			var pending: Array[Vector2i] = [start]
			var bounds := Rect2i(start, Vector2i.ONE)
			while not pending.is_empty():
				var p: Vector2i = pending.pop_back()
				if not tiles.has(p):
					continue
				tiles.erase(p)
				bounds = bounds.merge(Rect2i(p, Vector2i.ONE))
				for side: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
					if tiles.has(p + side):
						pending.append(p + side)
			var cloud := Sprite3D.new()
			cloud.texture = patterns[clampi(bounds.size.x - 3, 0, 2)]
			cloud.pixel_size = 1.0 / 32
			cloud.scale = Vector3.ONE * clampf(bounds.size.y / 3.0, 0.75, 1.45)
			cloud.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
			cloud.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
			cloud.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var center := Vector2(bounds.position) + Vector2(bounds.size) * 0.5
			var behind := lerpf(17.0, 6.0, smoothstep(21.0, 34.0, center.y)) + fposmod(center.x * 1.41 + center.y * 0.63, 9.0)
			cloud.position = Vector3(center.x, BASE_ROW - center.y, FRONT - behind)
			cloud.modulate = Color(0.83, 0.89, 0.95, 0.76)
			add_child(cloud)
