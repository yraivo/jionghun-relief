extends Node3D

const XP = preload("res://xp_assets.gd")
const Composites = preload("res://xp_composite_events.gd")
const ARCH_NORTH_LIP_DEPTH := 0.54
const Meshes = preload("res://pixel_mesh.gd")
const Spatial = preload("res://xp_spatial_rules.gd")
const WATER = preload("res://water.gdshader")
const SHADOW = preload("res://baked_shadow.gdshader")
const SURFACE = preload("res://hd2d_surface.gdshader")
const Glints = preload("res://hd2d_glint.gd")
const SUBDIVISIONS := 4
const SUBCELL := 1.0 / SUBDIVISIONS
const PIXELS_PER_SUBCELL := 8
const LAYER_GAP := 0.008
const BUILDING_STEP := 0.85
const CLIFF_STEP := 0.62
const ELEVATION_SAFETY_LIMIT := 24.0
const INDOOR_WALL_FULL := 1.80
const INDOOR_WALL_CUTAWAY := 0.58
const FACADE_LAYER_GAP := 0.016
const WALL_MOUNT_GAP := 0.045
const LADDER_DEPTH := 0.07
const WATER_OFFSET := 0.003
const WATERFALL_MIN_DROP := 0.12
const WATERFALL_SLOPE := 0.08
const SIDES := [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP]
const EDGE_CORNERS := [Vector2.ONE, Vector2.DOWN, Vector2.ZERO, Vector2.RIGHT]
const EDGE_RUNS := [Vector2.UP, Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT]

var assets: XP
var spatial: Spatial
var map: Dictionary
var rules: Dictionary
var layout: Dictionary
var size: Vector2i
var layers: Array
var rules_by_id: Dictionary = {}
var rules_by_slot: Dictionary = {}
var map_rules_by_slot: Dictionary = {}
var inferred_rules: Dictionary = {}
var auto_stacks: Dictionary = {}
var building_cells: Dictionary = {}
var building_columns: Dictionary = {}
var stamp_tiles: Dictionary = {}
var upright_images: Dictionary = {}
var bridge_decks: Dictionary = {}
var bridge_water := {}
var bridge_arches: Dictionary = {}
var arch_parapets: Dictionary = {}
var deck_heights: Dictionary = {}
var arch_approaches: Dictionary = {}
var first_deck_layer: Dictionary = {}
var authored_tiles: Dictionary = {}
var authored_facade_cells: Dictionary = {}
var diorama_floor: Dictionary = {}
var cave_rim_tiles: Dictionary = {}
var cave_rim_surfaces: Dictionary = {}
var cave_rim_neighbors: Dictionary = {}
var cave_divider_lips: Dictionary = {}
var cave_wall_vertices: Dictionary = {}
var terrace_corners: Dictionary = {}
var peek_batch := Meshes.Batch.new(true)
var peek_material: ShaderMaterial
var foot_cache: Dictionary = {}
var glints: Glints
var auto_lights: Array[Dictionary] = []
var facade_fronts: Dictionary = {}
var ladder_columns: Dictionary = {}
var planter_tiles: Dictionary = {}
var tabletop_cells: Dictionary = {}
var furniture_instances: Array[Dictionary] = []
var furniture_tiles: Dictionary = {}
var cliff_cells: Dictionary = {}
var escarpment_cells: Dictionary = {}
var escarpment_columns: Dictionary = {}
var ladder_climbs: Dictionary = {}
const TableSurfaces = preload("res://xp_table_surfaces.gd")
var room_tables: Array = []
const Casework = preload("res://xp_casework.gd")
var room_cabinets: Array = []
const RoomGeometry = preload("res://xp_room_geometry.gd")
var room_geometry: RoomGeometry
var sill_heights: Dictionary = {}
var auto_indoor_walls: Dictionary = {}
var indoor_floor_north: Dictionary = {}
var elevation_cells: Dictionary = {}
var platform_cells: Dictionary = {}
var stair_cells: Dictionary = {}
var base_id := 0
var terrain: Dictionary = {}
var terrain_tiles: Dictionary = {}
var flush_terrain: Dictionary = {}
var cutout := {}
var upper_floor_tiles := {}
var surfaces: Dictionary = {}
var groups: Dictionary = {}
var atlas := Meshes.Atlas.new()
var ground := Meshes.Batch.new()
var solid := Meshes.Batch.new(true)
var volumes := Meshes.Batch.new(true)
var border_canopies := Meshes.Batch.new(true)
var panorama_ground := Meshes.Batch.new()
var foothills := false
var border_canopy_mesh: MeshInstance3D
var foliage_stamps: Dictionary = {}
var water_groups: Dictionary = {}
var shadows := Meshes.Batch.new()
var shadow_overlay := Meshes.Batch.new()
var surface_materials: Array[ShaderMaterial] = []
var shadow_material: ShaderMaterial
var overlay_material: StandardMaterial3D
var stamp_anchors := {}
var masonry := preload("res://masonry_kit.gd").new()


func build(game_dir: String, data: Dictionary, tileset: Dictionary, config: Dictionary, live: bool = false) -> void:
	prepare_geometry(game_dir, data, tileset, config, live)
	realize(live)


# Only manipulate private map data, CPU images and packed arrays here.
# Node attachment, graphics resources and scene changes stay on the main thread.
func prepare_geometry(game_dir: String, data: Dictionary, tileset: Dictionary, config: Dictionary, live: bool) -> void:
	index_map(game_dir, data, tileset, config)
	if not config.has("camera") or not config["camera"].has("target"):
		var spawn_pt := Vector2(layout["spawn"][0] + 0.5, layout["spawn"][1] + 0.5)
		layout["camera"]["target"][1] = ground_height(spawn_pt) + 0.85
	for y in range(size.y):
		for x in range(size.x):
			for layer in range(layers.size()):
				var id := int(layers[layer][y][x])
				if id >= 48:
					sample_terrain(id, Vector3i(x, y, layer), rule_for(id))
	masonry.index(self, layout.get("indoor_wall_cap", {}))
	index_bridges()
	index_authored_tiles()
	index_volumetric_furniture()
	if room_geometry != null:
		room_cabinets = Casework.index(self)
		room_geometry.project(self)
		room_tables = TableSurfaces.index(self)
	index_buildings()
	index_auto_stacks(live)
	index_surface_details()
	if layout["space"] == "interior":
		build_diorama()
	build_terrain()
	if layout["space"] == "exterior":
		var ground_extended := build_ground_extension()
		build_cliff_foundations(ground_extended)
	for y in range(size.y):
		for x in range(size.x):
			for layer in range(layers.size()):
				place_tile(int(layers[layer][y][x]), Vector3i(x, y, layer))
	if room_geometry != null:
		room_geometry.emit_frame(self)
		room_geometry.emit_mounts(self)
		TableSurfaces.emit(self, room_tables)
		Casework.emit(self, room_cabinets)
		if OS.get_cmdline_user_args().has("--capture-dir"):
			print("XP objects ", JSON.stringify({
				"map": map.get("map_id"), "flights": room_geometry.flights.size(),
				"cabinets": room_cabinets.map(func(obj): return obj["kind"]),
				"tables": room_tables.map(func(obj): return "counter" if obj["counter"] else "table"),
				"chairs": room_tables.map(func(obj): return obj.get("seats",[]).size()),
				"props": room_tables.map(func(obj): return obj["props"].size())}))
	build_escarpment_shells()
	masonry.emit(self, layout.get("indoor_wall_cap", {}))
	build_volumetric_furniture()
	build_elevation_edges()
	build_building_shells()
	for facade in layout.get("facades", []):
		build_facade(facade)
	for fixture in layout.get("fixtures", []):
		var key := to_key(fixture["cell"])
		var center := XP.vec3(fixture["position"])
		var extent := Vector2(fixture["size"][0], fixture["size"][1])
		face(tile_at(key), key, center + Vector3(-extent.x / 2.0, extent.y / 2.0, 0), extent)
	if not live:
		build_events(config.get("pack", config))
	infer_lights()
	atlas.prepare(assets)
	for batch: Meshes.Batch in [ground, panorama_ground, peek_batch, solid, border_canopies, shadows, shadow_overlay]:
		batch.normalize_uvs(atlas.size)
	for stamp: Dictionary in foliage_stamps.values():
		stamp["batch"].normalize_uvs(atlas.size)
	for group: Dictionary in water_groups.values():
		var sheet: Meshes.Atlas = group["atlas"]
		sheet.prepare(null, int(group["rule"]["frames"]))
		group["batch"].normalize_uvs(sheet.size)


func realize(live: bool) -> void:
	glints = Glints.new()
	add_child(glints)
	glints.setup(self, live)
	finish_meshes()


func index_map(game_dir: String, data: Dictionary, tileset: Dictionary, config: Dictionary) -> void:
	assets = XP.new(game_dir, data)
	spatial = Spatial.new(assets)
	map = data
	rules = tileset
	layout = spatial.map_layout(tileset, config)
	size = Vector2i(data["width"], data["height"])
	layers = data["cells"]["tile_ids"]
	var floor_replacements: Array = layout.get("floor_replacements", [])
	if not floor_replacements.is_empty():
		# Keep the source tile IDs and XP passage masks intact.
		layers = layers.duplicate(true)
		for replacement: Dictionary in floor_replacements:
			var cell := XP.grid(replacement["cell"])
			if Rect2i(Vector2i.ZERO, size).has_point(cell):
				layers[0][cell.y][cell.x] = XP.tile_id(replacement["tile"])
	for placement: Dictionary in layout.get("stamp_anchors", []):
		stamp_anchors[XP.grid(placement["origin"])] = float(placement["anchor"])
	index_rules()
	if layout.get("xp_room_geometry", false) and layout["space"] == "interior" and not is_cave_style():
		room_geometry = RoomGeometry.new()
		room_geometry.configure(self)
	base_id = XP.tile_id(layout["base_tile"]) if layout.has("base_tile") else infer_base_tile()
	if layout["space"] == "interior":
		index_diorama_void()
		if room_geometry != null:
			restore_upper_floors()
		index_indoor_walls()
		if room_geometry != null:
			room_geometry.find_columns(self)
	index_elevations()


func index_rules() -> void:
	for record in rules.get("autotiles", []):
		rules_by_slot[int(record["slot"])] = record
	for record in layout.get("autotiles", []):
		map_rules_by_slot[int(record["slot"])] = record
	for record in rules.get("tiles", []) + spatial.atlas_assemblies():
		for coord in record.get("coords", []):
			rules_by_id[XP.tile_id(coord)] = record
		for rect in record.get("rects", []):
			var area := XP.rect(rect)
			var placed: Dictionary = record.duplicate()
			placed["atlas_rect"] = area
			if record.get("name") == "深草边缘":
				placed["soft_edge"] = 7.0
			for y in range(area.position.y, area.end.y):
				for x in range(area.position.x, area.end.x):
					var id := XP.tile_id([x, y])
					if layout.get("xp_room_geometry", false) and record.get("automatic_furniture", false) and rules_by_id.has(id):
						continue
					rules_by_id[id] = placed
		for alias in record.get("aliases", []):
			var original := XP.tile_id(alias["as"])
			var aliased: Dictionary = rules_by_id[original].duplicate()
			aliased["atlas_alias"] = XP.grid(alias["as"])
			rules_by_id[XP.tile_id(alias["coord"])] = aliased


func rule_for(id: int) -> Dictionary:
	if rules_by_id.has(id):
		return rules_by_id[id]
	if inferred_rules.has(id):
		return inferred_rules[id]
	var info: Dictionary = assets.tile_info.get(id, {})
	if id < XP.TILESET_START:
		@warning_ignore("integer_division")
		var slot := id / 48
		var rule := spatial.resolved_autotile(id, info, rules_by_slot.get(slot, {}), map_rules_by_slot.get(slot, {}))
		# Opaque sheets already paint both terrains, including their transition.
		# Test the sheet, since even a transparent overlay can have solid center tiles.
		if rule.has("soft_edge"):
			var sheet := assets.load_image(info.get("image_path"))
			if sheet != null and sheet.detect_alpha() == Image.ALPHA_NONE:
				rule.erase("soft_edge")
		inferred_rules[id] = rule
		return rule
	var priority := int(info.get("priority", 0))
	var passage := int(info.get("passage", 0))
	for fallback in rules.get("fallback", []):
		var any_bits := int(fallback.get("passage_any", 0))
		var all_bits := int(fallback.get("passage_all", 0))
		if priority >= int(fallback.get("priority_min", 0)) and (any_bits == 0 or passage & any_bits) and (passage & all_bits) == all_bits:
			inferred_rules[id] = fallback
			return fallback
	var kind := "ground"
	if priority > 0:
		kind = "panel" if passage & 15 else "billboard"
	elif passage & 15:
		kind = "prop"
	inferred_rules[id] = {"class": kind}
	return inferred_rules[id]


func infer_base_tile() -> int:
	if layout["space"] == "interior" and not is_cave_style():
		return 0
	var counts := {}
	for row in layers[0]:
		for value in row:
			var id := int(value)
			if id >= 48 and rule_for(id)["class"] == "ground" and rule_for(id).get("projection") != "void":
				counts[id] = int(counts.get(id, 0)) + 1
	var best := 0
	var best_count := 0
	for id: int in counts:
		if int(counts[id]) <= best_count or spatial.dark_tile(id):
			continue
		var image := assets.tile(id)
		if image != null and image.get_used_rect().size == Vector2i(XP.TILE, XP.TILE):
			best = id
			best_count = counts[id]
	return best


func index_volumetric_furniture() -> void:
	if layout["space"] != "interior" or is_cave_style():
		return
	furniture_instances = spatial.volumetric_furniture(authored_tiles, layout.get("furniture_models", []))
	for instance in furniture_instances:
		var model: Dictionary = instance["model"]
		var origin: Vector2i = instance["origin"]
		var anchor := Vector2(origin) + Vector2(model["pattern"][0].size() * 0.5, model["pattern"].size() - 0.5)
		var base := ground_height(anchor)
		instance["offset"] = Vector3(origin.x, base, origin.y)
		for key: Vector3i in instance["keys"]:
			furniture_tiles[key] = true
			var cell := Vector2i(key.x, key.y)
			if model.has("support"):
				var height := base + float(model["support"]) - ground_height(Vector2(cell) + Vector2.ONE * 0.5)
				tabletop_cells[cell] = {"height": height, "layer": key.z, "model": true}


func build_volumetric_furniture() -> void:
	for instance in furniture_instances:
		var model: Dictionary = instance["model"]
		var boxes: Array = model["boxes"]
		var cuts := [[], [], []]
		var bounds: Array[AABB] = []
		for part: Dictionary in boxes:
			var area: AABB = part["bounds"]
			if model.get("mirror", false):
				area.position.x = 1.0 - area.end.x
			bounds.append(area)
			for axis in range(3):
				for coordinate: float in [area.position[axis], area.end[axis]]:
					coordinate = snappedf(coordinate, 0.00001)
					if not cuts[axis].has(coordinate):
						cuts[axis].append(coordinate)
		for coordinates: Array in cuts:
			coordinates.sort()
		var occupied := {}
		for x in range(cuts[0].size() - 1):
			for y in range(cuts[1].size() - 1):
				for z in range(cuts[2].size() - 1):
					var index := Vector3i(x, y, z)
					var midpoint := (furniture_corner(cuts, index) + furniture_corner(cuts, index + Vector3i.ONE)) * 0.5
					for owner in range(bounds.size()):
						if bounds[owner].has_point(midpoint):
							occupied[index] = owner
							break
		for index: Vector3i in occupied:
			var owner := int(occupied[index])
			var low := furniture_corner(cuts, index)
			var high := furniture_corner(cuts, index + Vector3i.ONE)
			var box_low := bounds[owner].position
			var extent := high - low
			var uv_low := (low - box_low) / bounds[owner].size
			var uv_high := (high - box_low) / bounds[owner].size
			for side: Vector3i in [Vector3i.RIGHT, Vector3i.LEFT, Vector3i.UP, Vector3i.DOWN, Vector3i.BACK, Vector3i.FORWARD]:
				if occupied.has(index + side):
					continue
				var region := AABB(low, extent)
				emit_furniture_side(instance, boxes[owner], side, region, AABB(uv_low, uv_high - uv_low))
		for overlay: Dictionary in model.get("overlays", []):
			furniture_patch(instance, XP.vec3(overlay["at"]), XP.vec3(overlay["across"]), XP.vec3(overlay["down"]),
				XP.rect(overlay["pixels"]), Rect2(0, 0, 1, 1), Color.WHITE, overlay.get("curtain", false))


static func furniture_corner(cuts: Array, index: Vector3i) -> Vector3:
	return Vector3(cuts[0][index.x], cuts[1][index.y], cuts[2][index.z])


func emit_furniture_side(instance: Dictionary, part: Dictionary, side: Vector3i, bounds: AABB, uv: AABB) -> void:
	var low := bounds.position
	var high := bounds.end
	var x := Vector3.RIGHT * bounds.size.x
	var y := Vector3.DOWN * bounds.size.y
	var z := Vector3.BACK * bounds.size.z
	var at := Vector3(low.x, high.y, low.z)
	var mapping: Array
	match side:
		Vector3i.RIGHT:
			mapping = [at + x + z, -z, y, "side", Vector2(1.0 - uv.end.z, 1.0 - uv.end.y), Vector2(uv.size.z, uv.size.y)]
		Vector3i.LEFT:
			mapping = [at, z, y, "side", Vector2(uv.position.z, 1.0 - uv.end.y), Vector2(uv.size.z, uv.size.y)]
		Vector3i.UP:
			mapping = [at, x, z, "top", Vector2(uv.position.x, uv.position.z), Vector2(uv.size.x, uv.size.z)]
		Vector3i.DOWN:
			mapping = [at + x + y, -x, z, "", Vector2.ZERO, Vector2.ONE]
		Vector3i.BACK:
			mapping = [at + z, x, y, "front", Vector2(uv.position.x, 1.0 - uv.end.y), Vector2(uv.size.x, uv.size.y)]
		_:
			mapping = [at + x, -x, y, "side", Vector2(1.0 - uv.end.x, 1.0 - uv.end.y), Vector2(uv.size.x, uv.size.y)]
	var pixels: Array = part.get(mapping[3], [])
	var color: Color = part["color"]
	if pixels.is_empty():
		var offset: Vector3 = instance["offset"]
		volumes.quad(offset + mapping[0], mapping[1], mapping[2], Rect2(), color)
	else:
		furniture_patch(instance, mapping[0], mapping[1], mapping[2], XP.rect(pixels), Rect2(mapping[4], mapping[5]), color)


func furniture_patch(instance: Dictionary, at: Vector3, across: Vector3, down: Vector3, crop: Rect2i,
		fraction: Rect2, color: Color, curtain: bool = false) -> void:
	var model: Dictionary = instance["model"]
	var source: Image = instance["source"]
	var offset: Vector3 = instance["offset"]
	var start := XP.grid(model["atlas"]) * XP.TILE + crop.position
	var pixels := Rect2(Vector2(start) + fraction.position * Vector2(crop.size), fraction.size * Vector2(crop.size))
	for y in range(start.y, start.y + crop.size.y, XP.TILE):
		for x in range(start.x, start.x + crop.size.x, XP.TILE):
			var patch := Rect2i(Vector2i(x, y), (start + crop.size - Vector2i(x, y)).min(Vector2i.ONE * XP.TILE))
			var visible := pixels.intersection(Rect2(patch))
			if not visible.has_area():
				continue
			var token := "model:%s:%s:%s" % [patch, color, curtain]
			if not atlas.regions.has(token):
				var image := source.get_region(patch)
				if curtain:
					for py in range(image.get_height()):
						for px in range(image.get_width()):
							var pixel := image.get_pixel(px, py)
							if pixel.r < pixel.g * 1.22 or pixel.r < pixel.b * 1.35:
								image.set_pixel(px, py, Color.TRANSPARENT)
				else:
					var opaque := Image.create_empty(patch.size.x, patch.size.y, false, Image.FORMAT_RGBA8)
					opaque.fill(color)
					opaque.blend_rect(image, Rect2i(Vector2i.ZERO, patch.size), Vector2i.ZERO)
					image = opaque
				atlas.insert(token, image)
			var region: Rect2 = atlas.regions[token]
			var uv_min := (visible.position - Vector2(patch.position)).max(Vector2.ONE * 0.5)
			var uv_max := (visible.end - Vector2(patch.position)).min(region.size - Vector2.ONE * 0.5).max(uv_min)
			var first := (visible.position - pixels.position) / pixels.size
			var extent := visible.size / pixels.size
			solid.quad(offset + at + across * first.x + down * first.y, across * extent.x, down * extent.y,
				Rect2(region.position + uv_min, uv_max - uv_min))


func index_auto_stacks(live: bool) -> void:
	var candidates := {}
	for layer in range(layers.size()):
		for y in range(size.y):
			for x in range(size.x):
				var id := int(layers[layer][y][x])
				var key := Vector3i(x, y, layer)
				if id < XP.TILESET_START or furniture_tiles.has(key) or upper_floor_tiles.has(key):
					continue
				var rule := rule_for(id)
				if rule.get("projection") in ["tabletop", "counter"] and rule.has("height") \
						and not tabletop_cells.get(Vector2i(x, y), {}).get("model", false):
					var height := float(rule["height"])
					var atlas_rect: Rect2i = rule.get("atlas_rect", Rect2i())
					var low := atlas_rect == Rect2i(3, 247, 3, 3) and str(rules.get("name", "")) == "通用房间"
					tabletop_cells[Vector2i(x, y)] = {"layer": layer, "height": 0.39 if low else height,
						"low": low, "atlas_rect": atlas_rect, "course": XP.atlas_coord(id) - atlas_rect.position}
					continue
				if authored_tiles.has(key) or bridge_decks.has(key) or shaft_course(id, key, rule):
					continue
				var mode: String = rule.get("projection", "")
				if mode == "facade" and stair_cells.has(Vector2i(x, y)):
					continue
				index_stamp_tile(key, id, rule)
				if building_part(key) or escarpment_part(key, rule) or mode in Spatial.BUILDING_MODES or cliff_cells.has(Vector2i(x, y)):
					continue
				var explicit_facade := mode in ["facade", "roof", "cliff"]
				var possible_ground: bool = rule["class"] == "ground" and layer > 0 and not rules_by_id.has(id)
				if not explicit_facade and not possible_ground and (mode not in ["", "band"] or rule["class"] not in ["panel", "billboard", "prop"]):
					continue
				var info: Dictionary = assets.tile_info[id]
				var image := assets.tile(id)
				if image == null or not image.get_used_rect().has_area():
					continue
				var opaque := image.detect_alpha() == Image.ALPHA_NONE
				if layer == 0 and not explicit_facade and not rules_by_id.has(id) and int(info["priority"]) == 0:
					possible_ground = opaque
				candidates[key] = {"id": id, "facade": explicit_facade,
					"ground": possible_ground,
					"body": opaque and (int(info["passage"]) & 15) == 15,
					"floor_object": layout["space"] == "interior" and not explicit_facade,
					"roof": mode == "roof" or (explicit_facade and rule["class"] == "mass" and "屋瓦" in str(rule.get("name", ""))),
					"priority": int(info["priority"]), "foot": int(rule.get("foot_px", image.get_used_rect().end.y)),
					"wall": explicit_facade and rule["class"] == "wall" and rule.has("depth"),
					"blocked": (int(info["passage"]) & 15) != 0 and int(info["priority"]) == 0}
	if not live:
		for event: Dictionary in map.get("events", []):
			var page := XP.default_page(event)
			var id := int(page.get("tile_id", 0))
			var cell := Vector2i(event["x"], event["y"])
			if id >= XP.TILESET_START and int(page.get("opacity", 0)) > 0 and str(page.get("character_name", "")).is_empty() \
					and event_is_visible(event, cell):
				index_stamp_tile(Vector3i(cell.x, cell.y, layers.size()), id, rule_for(id))
	auto_stacks = spatial.connected_stacks(candidates)
	for key: Vector3i in candidates:
		var part: Dictionary = candidates[key]
		if key.z == 0 or part["body"] or not part["blocked"] or part["facade"]:
			continue
		var backing: Dictionary = auto_stacks.get(Vector3i(key.x, key.y, key.z - 1), {})
		var own: Dictionary = auto_stacks.get(key, {})
		if backing.get("masonry", false) and not backing["facade"] and not own.get("masonry", false):
			auto_stacks[key] = backing
	# Each connected object shares a record. A single exposed pixel keeps
	# every member, including the parts under higher-priority foliage.
	for key: Vector3i in auto_stacks:
		var group: Dictionary = auto_stacks[key]
		if not group.get("visible", false):
			group["visible"] = group["facade"] or group["masonry"] or not covered_in_xp(key)
	# Repeating wall and fence courses are assembled as separate columns.
	# Follow continuous ink across their seams without moving their anchors.
	for key: Vector3i in auto_stacks:
		if not auto_stacks[key]["visible"] and continues_visible_course(key):
			auto_stacks[key]["visible"] = true


func continues_visible_course(key: Vector3i) -> bool:
	for direction in [-1, 1]:
		var step := Vector3i(direction, 0, 0)
		var edge := XP.TILE - 1 if direction > 0 else 0
		var current := key
		while auto_stacks.has(current + step):
			var left := assets.tile(tile_at(current))
			var right := assets.tile(tile_at(current + step))
			var joined := false
			for y in range(XP.TILE):
				if left.get_pixel(edge, y).a == 1.0 and right.get_pixel(XP.TILE - 1 - edge, y).a == 1.0:
					joined = true
					break
			if not joined:
				break
			current += step
			if auto_stacks[current]["visible"]:
				return true
	return false


func covered_in_xp(key: Vector3i) -> bool:
	var source: Array = map["cells"]["tile_ids"]
	var id := int(source[key.z][key.y][key.x])
	if id < 48 or id != tile_at(key):
		return false
	var priority := int(assets.tile_info[id]["priority"])
	var covers: Array[Image] = []
	for layer in range(source.size()):
		var other := int(source[layer][key.y][key.x])
		if layer == key.z or other < 48:
			continue
		var info: Dictionary = assets.tile_info[other]
		var order := int(info["priority"])
		if order < priority or (order == priority and layer < key.z):
			continue
		# A changing frame cannot establish permanent coverage.
		if int(info.get("animation_frames", 1)) > 1:
			continue
		var cover := assets.tile(other)
		if cover != null:
			covers.append(cover)
	if covers.is_empty():
		return false
	var image := assets.tile(id)
	if image == null:
		return false
	for y in range(XP.TILE):
		for x in range(XP.TILE):
			if image.get_pixel(x, y).a == 0.0:
				continue
			var hidden := false
			for cover in covers:
				if cover.get_pixel(x, y).a == 1.0:
					hidden = true
					break
			if not hidden:
				return false
	return true


func index_stamp_tile(key: Vector3i, id: int, rule: Dictionary) -> void:
	if rule.get("projection") == "stack" and rule.has("atlas_rect") and (rule.get("painted_foot", false) or rule.get("complete_stamp", false)
			or rule.get("complete_interior", false) or rule.get("complete_edges", false)):
		var stamp := stamp_key(key, id, rule)
		if not stamp_tiles.has(stamp):
			stamp_tiles[stamp] = {}
		stamp_tiles[stamp][Vector2i(key.x, key.y)] = key


func index_buildings() -> void:
	var cells := {}
	var indoor_room: bool = layout["space"] == "interior" and not is_cave_style()
	if indoor_room:
		RoomGeometry.build_galleries(self)
		RoomGeometry.index_wall_stairs(self)
		# The stair already incorporates its painted backing. Don't emit
		# another upright wall through each tread on the way up.
		for cell: Vector2i in stair_cells:
			var key := Vector3i(cell.x, cell.y, 0)
			if rule_for(tile_at(key)).get("projection") == "building_wall":
				authored_tiles[key] = true
	for layer in range(layers.size()):
		for y in range(size.y):
			for x in range(size.x):
				var key := Vector3i(x, y, layer)
				var cell := Vector2i(x, y)
				var id := tile_at(key)
				if id < 48 or authored_tiles.has(key) or furniture_tiles.has(key) or authored_facade_cells.has(cell) or terrain_tiles.has(key) or stair_cells.has(cell):
					continue
				var rule := rule_for(id)
				var mode: String = rule.get("projection", "")
				if layer == 0 and auto_indoor_walls.has(cell):
					var sill_rule: Dictionary = auto_indoor_walls[cell]
					rule = {"class": "wall", "projection": "building_wall", "roof_color": sill_rule.get("color", "#886d5a")}
					mode = "building_wall"
				if mode == "building_wall" and stair_cells.has(cell) and rule.has("height"):
					continue
				var backing: Dictionary = cells.get(cell, {})
				if not backing.is_empty():
					var lower: String = backing["rule"]["projection"]
					var exposed_roof := mode == "roof_slope" and lower == "building_wall"
					var exposed_gable := mode == "gable" and lower in ["building_wall", "roof_slope"]
					if not exposed_roof and not exposed_gable and not rule.get("wall_trim", false):
						continue
				if mode not in Spatial.BUILDING_MODES or upright_image(id) == null \
						or not upright_image(id).get_used_rect().has_area():
					continue
				cells[cell] = {"key": key, "id": id, "rule": rule, "backing": backing.get("id", 0)}
	building_columns = Spatial.building_columns(cells, size)
	complete_roof_eaves()
	for x: int in building_columns:
		for span: Dictionary in building_columns[x]:
			var wall: Array = span["wall"]
			var front := float(span["front_row"]) + 0.85
			if not wall.is_empty() and wall.front()["rule"].has("front_px"):
				front = float(span["front_row"]) + float(wall.front()["rule"]["front_px"]) / XP.TILE
			var back := minf(front - 0.7, float(span["back_row"]) + 0.15)
			var base := ground_height(Vector2(x + 0.5, front))
			var roof: Array = span["roof"]
			# Measure a scaled roof in painted roof courses alone. The rear
			# tile distinguishes a connecting wing from the roof over the yard.
			if not roof.is_empty() and roof.back()["rule"].has("scale"):
				back = maxf(back, front - roof.size() * float(roof.back()["rule"]["scale"]))
			var step := BUILDING_STEP
			if indoor_room and roof.is_empty():
				var cutaway := bool(indoor_floor_north.get(Vector2i(x, int(span["back_row"])), false))
				var north_row := int(span["back_row"]) - 1
				var target_h := INDOOR_WALL_CUTAWAY if cutaway else INDOOR_WALL_FULL
				if north_row >= 0 and not stair_cells.has(Vector2i(x, north_row)):
					var north_id := int(layers[0][north_row][x])
					if north_id >= 48 and north_id < XP.TILESET_START and rule_for(north_id).get("projection") == "sill":
						# XP spends several rows painting one vertical face. The
						# sill marks its trim, not the rear of a solid roof.
						span["room_edge"] = true
						span["sill_id"] = north_id
						# A staircase can raise blocked cells beside its head.
						# Seat the wall on the room floor in front of the riser.
						var foot := Vector2i(x, int(span["front_row"]) + 1)
						if foot.y < size.y and not stair_cells.has(foot) and not platform_cells.has(foot) \
								and auto_indoor_walls.has(foot + Vector2i.UP) and base > 0.0:
							var floor_y := ground_height(Vector2(foot) + Vector2(0.5, 0.01))
							if floor_y < base:
								base = floor_y
								front = foot.y + 0.002
						back = front - 0.38
						target_h = 1.50 if cutaway else INDOOR_WALL_FULL
						cutaway = false
				step = target_h / maxi(1, wall.size())
				span["cutaway"] = cutaway
			elif not wall.is_empty() and wall.back()["rule"].has("height"):
				step = minf(step, float(wall.back()["rule"]["height"]) / wall.size())
			var covered: int = span.get("covered_rows", 0)
			var edge := Vector3.ONE * (base + maxi(1, wall.size()) * step)
			if not wall.is_empty():
				var trim: Array = wall.back()["rule"].get("wall_edge", [1.0, 1.0, 1.0])
				edge = Vector3(base, base, base) + step * (Vector3.ONE * (wall.size() + covered - 1) + XP.vec3(trim))
			var axis: String = roof.front()["rule"].get("roof_axis", "cross") if not roof.is_empty() else "flat"
			if roof.is_empty() and wall.back()["rule"]["projection"] == "gable":
				axis = "longitudinal"
			span.merge({"front": front, "back": back, "base": base, "edge": edge, "step": step,
				"axis": axis})
			if room_geometry != null:
				room_geometry.shape(span)
			for part: Dictionary in wall + roof:
				var key: Vector3i = part["key"]
				var cell := Vector2i(key.x, key.y)
				var placement := part.duplicate()
				placement["span"] = span
				building_cells[cell] = placement
				if part["rule"]["projection"] != "roof_slope":
					facade_fronts[cell] = front
	join_roof_edges()


func complete_roof_eaves() -> void:
	# A perpendicular wing can overwrite the lower wall on every XP
	# layer. Only bridge interruptions bounded by the same straight eave.
	var eaves := {}
	for x: int in building_columns:
		for span: Dictionary in building_columns[x]:
			if span["roof"].is_empty() or span["wall"].is_empty():
				continue
			var eave: Dictionary = span["roof"].front()
			if eave["rule"].get("complete_edges", false):
				eaves[Vector2i(x, eave["key"].y)] = span
	for cell: Vector2i in eaves:
		var row: int = eaves[cell]["front_row"]
		var end := cell + Vector2i.RIGHT
		while eaves.has(end) and eaves[end]["front_row"] < row:
			end.x += 1
		if not eaves.has(end) or eaves[end]["front_row"] != row:
			continue
		for x in range(cell.x + 1, end.x):
			var span: Dictionary = eaves[Vector2i(x, cell.y)]
			span["covered_rows"] = row - int(span["front_row"])
			span["front_row"] = row


func join_roof_edges() -> void:
	var courses := {}
	for x: int in building_columns:
		for span: Dictionary in building_columns[x]:
			courses[Vector2i(x, span["front_row"])] = span
	var visited := {}
	for cell: Vector2i in courses:
		var span: Dictionary = courses[cell]
		var axis: String = span["axis"]
		if axis in ["longitudinal", "dome"] and not visited.has(cell):
			var wing: Array[Dictionary] = []
			var rear: float = span["back"]
			var point := cell
			# The painted north gable has a stepped silhouette in map cells. The
			# courses on both slopes of a single wing meet one physical rear gable.
			while courses.has(point) and courses[point]["axis"] == axis:
				var column: Dictionary = courses[point]
				visited[point] = true
				wing.append(column)
				rear = minf(rear, column["back"])
				point.x += 1
			for column in wing:
				column["back"] = rear
				column["roof_width"] = Vector2(cell.x, point.x)
		var east: Dictionary = courses.get(cell + Vector2i.RIGHT, {})
		if not east.is_empty() and not east["roof"].is_empty() and not span["roof"].is_empty():
			var left: Vector3 = span["edge"]
			var right: Vector3 = east["edge"]
			var joint := (left.z + right.x) * 0.5
			span["edge"] = left + Vector3(0, (joint - left.z) * 0.5, joint - left.z)
			east["edge"] = right + Vector3(joint - right.x, (joint - right.x) * 0.5, 0)
	for span: Dictionary in courses.values():
		var count := maxi(1, span["roof"].size())
		var stations: Array[float] = []
		for step in range(count + 1):
			stations.append(lerpf(span["front"], span["back"], step / float(count)))
		span["stations"] = stations


func roof_height(span: Dictionary, depth: float) -> Vector3:
	var edge: Vector3 = span["edge"]
	if span["axis"] == "dome":
		var width: Vector2 = span["roof_width"]
		var cross := 2.0 * (float(span["x"]) - width.x) / (width.y - width.x) - 1.0
		var stride := 1.0 / (width.y - width.x)
		var along := clampf(2.0 * inverse_lerp(span["back"], span["front"], depth) - 1.0, -1.0, 1.0)
		var rise := sqrt(1.0 - along * along) * (width.y - width.x) * 0.67
		for i in range(3):
			var at := cross + i * stride
			edge[i] += sqrt(maxf(0.0, 1.0 - at * at)) * rise
		return edge
	var rise := 0.0
	if span["axis"] == "cross":
		rise = maxf(0.0, minf(float(span["front"]) - depth, depth - float(span["back"]))) * 0.57
	return edge + Vector3.ONE * rise


func building_part(key: Vector3i) -> bool:
	var part: Dictionary = building_cells.get(Vector2i(key.x, key.y), {})
	return key.z < layers.size() and not part.is_empty() and key.z >= part["key"].z


func attaches_to_building(key: Vector3i, rule: Dictionary) -> bool:
	if not building_part(key):
		return false
	var mode: String = rule.get("projection", "")
	var part: Dictionary = building_cells[Vector2i(key.x, key.y)]
	if key.z > part["key"].z and mode in ["stack", "furniture", "seat", "counter", "coffee_table", "low_box"] \
			and not rule.get("roof_mount", false):
		return false
	if key.z > part["key"].z and part["span"].get("cutaway", false):
		return mode in Spatial.BUILDING_MODES
	if Spatial.stands_on_surface(rule) and not terrace_span(Vector2i(key.x, key.y), key.z).is_empty():
		return false
	if mode == "stack" and rule.has("atlas_rect"):
		var foot := stamp_foot(key, tile_at(key), rule)
		if not terrace_span(foot.cell, foot.layer).is_empty():
			return false
	return rule["class"] != "baked_shadow" and not (rule["class"] == "ground" and mode in ["overlay", "stairs"]) \
		and mode != "furniture" and not (mode == "stack" and rule.has("depth"))


func terrace_span(cell: Vector2i, layer: int) -> Dictionary:
	var part: Dictionary = building_cells.get(cell, {})
	if not part.is_empty() and part["key"].z < layer and part["rule"]["projection"] == "roof_slope" \
			and part["span"]["axis"] == "flat":
		return part["span"]
	return {}


func surface_anchor(point: Vector2, layer: int) -> Vector3:
	var cell := Vector2i(point.floor())
	var span := terrace_span(cell, layer)
	if span.is_empty():
		return Vector3(point.x, ground_height(point), point.y)
	var course: int = span["roof"].front()["key"].y - cell.y
	var depth := lerpf(span["stations"][course + 1], span["stations"][course], point.y - cell.y)
	var edge := roof_height(span, depth)
	var across := (point.x - cell.x) * 2.0
	var half := mini(int(across), 1)
	return Vector3(point.x, lerpf(edge[half], edge[half + 1], across - half), depth)


func place_building_tile(id: int, key: Vector3i, rule: Dictionary) -> void:
	var part: Dictionary = building_cells[Vector2i(key.x, key.y)]
	var span: Dictionary = part["span"]
	var layer := key.z - int(part["key"].z)
	var region := tile_region(id, true)
	if part["rule"]["projection"] == "roof_slope":
		if layer == 0:
			region = building_roof_region(part)
		if not region.has_area():
			return
		if rule.get("roof_mount", false) and layer > 0:
			place_roof_mount(id, key, span)
		else:
			var index: int = span["roof"].front()["key"].y - key.y
			roof_course(key, span, index, region, layer * FACADE_LAYER_GAP)
		return
	if not region.has_area():
		return
	var step: float = span["step"]
	var top := Vector3(key.x, float(span["base"]) + (int(span["front_row"]) - key.y + 1) * step,
		float(span["front"]) + layer * FACADE_LAYER_GAP)
	var wall_rows: int = span["wall"].size()
	if layer == 0 and part["rule"].get("wall_trim", false):
		var backing: int = part["backing"]
		region = supported_region(id, backing if backing >= 48 else XP.tile_id(rule["side_tile"]))
	if layer == 0 and part["rule"].has("wall_edge") and key.y == int(span["front_row"]) - wall_rows + 1:
		var backing: int = part["backing"]
		if (backing < 48 or rule.has("height")) and part["rule"].has("side_tile"):
			backing = XP.tile_id(part["rule"]["side_tile"])
		region = gable_region(id, XP.vec3(part["rule"]["wall_edge"]), backing)
	elif layer == 0 and rule.has("height") and rule.has("side_tile"):
		region = supported_region(id, XP.tile_id(rule["side_tile"]))
	var down := Vector3.DOWN * step
	solid.quad(top, Vector3.RIGHT, down, region)
	surfaces[key] = {"top": top, "across": Vector3.RIGHT, "down": down}


func building_roof_region(part: Dictionary) -> Rect2:
	var fallback: Array = part["rule"].get("roof_tile", [])
	var backing: int = part["backing"]
	if backing < 48 and not fallback.is_empty():
		backing = XP.tile_id(fallback)
	return supported_region(part["id"], backing)


func supported_region(id: int, backing: int) -> Rect2:
	var image := upright_image(id)
	var support := upright_image(backing) if backing >= 48 else null
	if support == null or image == null or image.detect_alpha() == Image.ALPHA_NONE:
		return tile_region(id, true)
	var token := "supported/%d/%d" % [id, backing]
	if atlas.regions.has(token):
		return atlas.regions[token]
	var closed := support.duplicate() as Image
	closed.blend_rect(image, Rect2i(0, 0, XP.TILE, XP.TILE), Vector2i.ZERO)
	return atlas.insert(token, closed)


func gable_region(id: int, edge: Vector3, backing: int) -> Rect2:
	var token := "gable/%d/%d" % [id, backing]
	if atlas.regions.has(token):
		return atlas.regions[token]
	var image := upright_image(id).duplicate() as Image
	if backing >= 48:
		var fill := upright_image(backing).duplicate() as Image
		fill.blend_rect(image, Rect2i(0, 0, XP.TILE, XP.TILE), Vector2i.ZERO)
		image = fill
	for x in range(XP.TILE):
		var fraction := (x + 0.5) / XP.TILE
		var height := lerpf(edge.x, edge.y, fraction * 2.0) if fraction < 0.5 else lerpf(edge.y, edge.z, fraction * 2.0 - 1.0)
		for y in range(roundi((1.0 - height) * XP.TILE)):
			image.set_pixel(x, y, Color.TRANSPARENT)
	return atlas.insert(token, image)


func roof_course(key: Vector3i, span: Dictionary, index: int, region: Rect2, lift: float, track: bool = true) -> void:
	var north: float = span["stations"][index + 1]
	var south: float = span["stations"][index]
	var upper := roof_height(span, north) + Vector3.ONE * lift
	var lower := roof_height(span, south) + Vector3.ONE * lift
	var profile := Vector3(span["base"], 6.0, 0.0)
	var ridge := (float(span["front"]) + float(span["back"])) * 0.5
	if span["axis"] in ["cross", "dome"] and ridge > north + 0.001 and ridge < south - 0.001:
		var fraction := inverse_lerp(north, south, ridge)
		var middle := roof_height(span, ridge) + Vector3.ONE * lift
		var pixels := region.size.y * fraction
		roof_quad(key.x, north, ridge, upper, middle, Rect2(region.position, Vector2(region.size.x, pixels)), profile)
		roof_quad(key.x, ridge, south, middle, lower,
			Rect2(region.position + Vector2(0, pixels), Vector2(region.size.x, region.size.y - pixels)), profile)
	else:
		roof_quad(key.x, north, south, upper, lower, region, profile)
	if track:
		surfaces[key] = {"top": Vector3(key.x, upper.x, north), "across": Vector3(1.0, upper.z - upper.x, 0.0),
			"down": Vector3(0.0, lower.x - upper.x, south - north)}


func roof_quad(x: int, north: float, south: float, upper: Vector3, lower: Vector3, region: Rect2, profile: Vector3) -> void:
	var top := Vector3(x, upper.x, north)
	var across := Vector3(1.0, upper.z - upper.x, 0.0)
	var down := Vector3(0.0, lower.x - upper.x, south - north)
	if is_equal_approx(upper.y, (upper.x + upper.z) * 0.5) and is_equal_approx(lower.y, (lower.x + lower.z) * 0.5):
		solid.quad(top, across, down, region, Color.WHITE, Rect2(), profile, (lower.z - upper.z) - down.y)
	else:
		for half in range(2):
			var start := Vector3(x + half * 0.5, upper[half], north)
			var width := Vector3(0.5, upper[half + 1] - upper[half], 0.0)
			var length := Vector3(0.0, lower[half] - upper[half], south - north)
			var pixels := Rect2(region.position + Vector2(half * region.size.x * 0.5, 0), region.size * Vector2(0.5, 1.0))
			solid.quad(start, width, length, pixels, Color.WHITE, Rect2(), profile,
				(lower[half + 1] - upper[half + 1]) - length.y)


func place_roof_mount(id: int, key: Vector3i, span: Dictionary) -> void:
	var foot_row := key.y
	for row in range(key.y + 1, mini(size.y, int(span["front_row"]) + 1)):
		var part: Dictionary = building_cells.get(Vector2i(key.x, row), {})
		if part.is_empty() or part["span"] != span or part["rule"]["projection"] != "roof_slope":
			break
		var source := XP.atlas_coord(id) + Vector2i(0, row - key.y)
		var expected := XP.tile_id([source.x, source.y])
		var found := false
		for layer in range(part["key"].z + 1, layers.size()):
			if tile_at(Vector3i(key.x, row, layer)) == expected:
				found = true
				break
		if not found:
			break
		foot_row = row
	var course: int = span["roof"].front()["key"].y - foot_row
	var depth := lerpf(span["stations"][course], span["stations"][course + 1], 0.28)
	var height := roof_height(span, depth).y
	face(id, key, Vector3(key.x, height + (foot_row - key.y + 1) * BUILDING_STEP, depth), Vector2(1, BUILDING_STEP))


func build_building_shells() -> void:
	if layout["space"] == "interior" and not is_cave_style():
		build_stair_backing()
	for x: int in building_columns:
		for span: Dictionary in building_columns[x]:
			var edge: Vector3 = span["edge"]
			var wall: Array = span["wall"]
			var sample := building_wall_sample(span)
			var back: float = span["back"]
			var base: float = span["base"]
			if span.has("covered_rows"):
				building_wall_strip(Vector3(x, 0, span["front"]), Vector3.RIGHT,
					Vector2.ONE * (base + span["covered_rows"] * span["step"]), Vector2.ONE * base, span, sample, Color.WHITE)
			for half in range(2):
				var east := float(x) + (half + 1) * 0.5
				building_wall_strip(Vector3(east, 0, back), Vector3.LEFT * 0.5,
					Vector2(edge[half + 1], edge[half]), Vector2(base, base), span, sample, Color("#b8b2a7"))
				if wall.is_empty():
					building_wall_strip(Vector3(east - 0.5, 0, span["front"]), Vector3.RIGHT * 0.5,
						Vector2(edge[half], edge[half + 1]), Vector2(base, base), span, sample, Color.WHITE)
			if span["roof"].is_empty():
				var cap := wall.back() as Dictionary
				var solid_cap_color: String = str(cap["rule"].get("roof_color", ""))
				if span.get("room_edge", false):
					var strip := tile_region(cap["id"], true)
					var trim := Rect2(strip.position, Vector2(strip.size.x, 7))
					if span.has("sill_id"):
						var sill := tile_region(span["sill_id"])
						if sill.has_area():
							trim = Rect2(sill.position + Vector2(0, 20), Vector2(XP.TILE, 12))
					var plane := Vector3(x, edge.y, back)
					var run := Vector3.BACK * (float(span["front"]) - back)
					solid.quad(plane, Vector3.RIGHT, run, trim)
				elif not solid_cap_color.is_empty():
					var north: float = span["stations"][1]
					var south: float = span["stations"][0]
					volumes.quad(Vector3(x, edge.y - 0.004, north), Vector3.RIGHT, Vector3.BACK * (south - north),
						Rect2(), Color(solid_cap_color))
				else:
					var roof_sample: Array = cap["rule"].get("roof_tile", [])
					var cap_id: int = XP.tile_id(roof_sample) if not roof_sample.is_empty() else cap["id"]
					var cap_region := tile_region(cap_id, true)
					roof_course(cap["key"], span, 0, cap_region, 0.0, false)
					if cap["rule"].has("height"):
						# Cover the portion of the painted floor cell in front of the wall.
						ground.quad(Vector3(x, base - 0.001, span["front"]), Vector3.RIGHT, Vector3.BACK * 0.15, cap_region)
			else:
				var eave: Dictionary = span["roof"].front()
				var pixels := building_roof_region(eave)
				if pixels.has_area():
					for half in range(2):
						var top := Vector3(x + half * 0.5, edge[half], span["front"])
						var width := Vector3(0.5, edge[half + 1] - edge[half], 0)
						var trim := Rect2(pixels.position + Vector2(half * 16.0, 26), Vector2(16, 6))
						solid.quad(top, width, Vector3(0, -0.035, 0.11), trim)
						solid.quad(top + Vector3(0, -0.035, 0.11), width, Vector3.DOWN * 0.060, trim, Color("#987663"))
			for side in [-1, 1]:
				close_building_side(span, building_columns.get(x + side, []), side, sample)


func build_stair_backing() -> void:
	# Stairs replace the painted wall cells. Keep a slim, textured return
	# at a blocked head so the landing still ends against the original wall.
	for cell: Vector2i in stair_cells:
		if stair_cells[cell].get("wall_flight", false):
			RoomGeometry.emit_flight(self, cell)
		var lip := cell + Vector2i.UP
		if not sill_heights.has(lip) or stair_cells.has(lip) or spatial.passage_open(cell, lip):
			continue
		var id := int(layers[0][cell.y][cell.x])
		if not auto_indoor_walls.has(cell) and rule_for(id).get("projection") not in ["building_wall", "facade"]:
			continue
		var tex := tile_region(id, true)
		if not tex.has_area():
			continue
		# An interior landing can border another walkable floor. Stop at
		# tread height there so the return does not obscure that aisle.
		var full_wall := (int(spatial.passage[lip.y][lip.x]) & 15) == 15
		var height: float = INDOOR_WALL_FULL if full_wall else stair_cells[cell]["levels"].x
		var top := Vector3(cell.x, height, cell.y)
		solid.quad(top, Vector3.RIGHT, Vector3.DOWN * top.y, tex)
		if not full_wall:
			continue
		var sill := tile_region(int(layers[0][lip.y][cell.x]))
		solid.quad(top + Vector3.FORWARD * 0.38, Vector3.RIGHT, Vector3.BACK * 0.38,
			Rect2(sill.position + Vector2(0, 20), Vector2(XP.TILE, 12)))


func building_wall_sample(span: Dictionary) -> Rect2:
	var wall: Array = span["wall"]
	var roof: Array = span["roof"]
	var source: Dictionary = wall.front() if not wall.is_empty() else roof.front()
	var sample: Array = source["rule"].get("side_tile", [])
	return tile_region(XP.tile_id(sample) if not sample.is_empty() else source["id"], true)


func close_building_side(span: Dictionary, neighbors: Array, side: int, sample: Rect2) -> void:
	var cuts: Array = building_cuts(span)
	for neighbor: Dictionary in neighbors:
		for depth: float in building_cuts(neighbor):
			if depth > float(span["back"]) and depth < float(span["front"]) and not cuts.has(depth):
				cuts.append(depth)
	cuts.sort()
	var x := float(span["x"]) + (1.0 if side > 0 else 0.0)
	var tone := Color("#bcb7ad") if side > 0 else Color("#d5cec1")
	for index in range(cuts.size() - 1):
		var first: float = cuts[index + 1] if side > 0 else cuts[index]
		var last: float = cuts[index] if side > 0 else cuts[index + 1]
		var top := Vector2(building_height(span, first, side), building_height(span, last, side))
		var bottom := Vector2.ONE * float(span["base"])
		var midpoint := (first + last) * 0.5
		for neighbor: Dictionary in neighbors:
			if midpoint > float(neighbor["back"]) and midpoint < float(neighbor["front"]):
				bottom.x = maxf(bottom.x, building_height(neighbor, first, -side))
				bottom.y = maxf(bottom.y, building_height(neighbor, last, -side))
		var excess := top - bottom
		if maxf(excess.x, excess.y) <= 0.001:
			continue
		if minf(excess.x, excess.y) < 0.0:
			var fraction := excess.x / (excess.x - excess.y)
			var crossing := lerpf(first, last, fraction)
			var height := lerpf(top.x, top.y, fraction)
			if excess.x < 0.0:
				first = crossing
				top.x = height
				bottom.x = height
			else:
				last = crossing
				top.y = height
				bottom.y = height
		building_wall_strip(Vector3(x, 0, first), Vector3.BACK * (last - first), top, bottom, span, sample, tone)


func building_height(span: Dictionary, depth: float, side: int) -> float:
	var heights := roof_height(span, depth)
	return heights.x if side < 0 else heights.z


func building_cuts(span: Dictionary) -> Array:
	var cuts: Array = span["stations"].duplicate()
	if span["axis"] in ["cross", "dome"]:
		var ridge := (float(span["front"]) + float(span["back"])) * 0.5
		if not cuts.has(ridge):
			cuts.append(ridge)
	return cuts


func building_wall_strip(origin: Vector3, across: Vector3, top: Vector2, bottom: Vector2,
		span: Dictionary, sample: Rect2, tone: Color) -> void:
	var base: float = span["base"]
	var wall: Array = span["wall"]
	var step: float = span.get("step", BUILDING_STEP)
	var rows := ceili((maxf(top.x, top.y) - base) / step)
	for row in range(rows):
		var low := base + row * step
		var high := low + step
		var region := sample
		if row < wall.size() and not wall[row]["rule"].has("side_tile") and not wall[row]["rule"].has("wall_edge"):
			var original := upright_image(wall[row]["id"])
			if original.detect_alpha() == Image.ALPHA_NONE:
				region = tile_region(wall[row]["id"], true)
		var cuts: Array[float] = [0.0, 1.0]
		if rules.get("clip_roof_sides", false):
			# Clamping only the outer endpoints can put a zero-height corner above the roof.
			for edge in [top, bottom]:
				if not is_equal_approx(edge.x, edge.y):
					for height in [low, high]:
						var cut := inverse_lerp(edge.x, edge.y, height)
						if cut > 0.0001 and cut < 0.9999:
							cuts.append(cut)
			cuts.sort()
		for index in range(cuts.size() - 1):
			var first := cuts[index]
			var last := cuts[index + 1]
			if is_equal_approx(first, last):
				continue
			var upper := Vector2(lerpf(top.x, top.y, first), lerpf(top.x, top.y, last)).clampf(low, high)
			var lower := Vector2(lerpf(bottom.x, bottom.y, first), lerpf(bottom.x, bottom.y, last)).clampf(low, high).min(upper)
			if upper.is_equal_approx(lower):
				continue
			if rules.get("clip_roof_sides", false):
				upper = upper.min(Vector2(lerpf(top.x, top.y, first), lerpf(top.x, top.y, last)))
				lower = lower.min(upper)
			var pixels := Rect2(region.position + Vector2(region.size.x * first, 0),
				region.size * Vector2(last - first, 1.0))
			solid.quad(origin + across * first + Vector3.UP * upper.x,
				across * (last - first) + Vector3.UP * (upper.y - upper.x),
				Vector3.UP * (lower.x - upper.x), pixels, tone, Rect2(), Vector3(base, 6.0, 0),
				(lower.y - upper.y) - (lower.x - upper.x))


func index_authored_tiles() -> void:
	for fixture in layout.get("fixtures", []):
		authored_tiles[to_key(fixture["cell"])] = true
	for facade in layout.get("facades", []):
		var source := XP.rect(facade["source"])
		for y in range(source.position.y, source.end.y):
			for x in range(source.position.x, source.end.x):
				authored_facade_cells[Vector2i(x, y)] = facade
		if not facade.has("roof"):
			continue
		var roof: Dictionary = facade["roof"]
		if roof.has("chimney"):
			authored_tiles[to_key(roof["chimney"]["cell"])] = true
		var reach := ceili(float(facade["depth"]) + float(roof["overhang"]))
		for y in range(maxi(0, source.position.y - reach), mini(size.y, source.end.y)):
			for x in range(maxi(0, source.position.x - 1), mini(size.x, source.end.x + 1)):
				for layer in range(layers.size()):
					var id := int(layers[layer][y][x])
					if id >= XP.TILESET_START and rule_for(id).get("projection") in ["roof", "roof_slope"]:
						authored_tiles[Vector3i(x, y, layer)] = true


func index_bridges() -> void:
	var arch_faces: Array[Vector3i] = []
	for y in range(size.y):
		for x in range(size.x):
			var cell := Vector2i(x, y)
			var gap := false
			var level := terrain_height(Vector2(cell) + Vector2(0.5, 0.5))
			for layer in range(layers.size()):
				var id := int(layers[layer][y][x])
				if id < 48:
					continue
				var rule := rule_for(id)
				var info: Dictionary = assets.tile_info.get(id, {})
				if rule.get("projection") == "arch_deck" and (gap or border_has_water(cell)):
					register_deck(Vector3i(x, y, layer), level + CLIFF_STEP * 2.0)
					continue
				if rule.get("projection") == "arch_face":
					arch_faces.append(Vector3i(x, y, layer))
					continue
				if rule.get("projection") == "deck":
					register_deck(Vector3i(x, y, layer), maxf(0.12, level + 0.12))
					continue
				if id >= XP.TILESET_START and Spatial.is_bridge_deck(info, rule, gap):
					var image := assets.tile(id)
					if image != null and image.get_used_rect().size.x >= 24 and image.get_used_rect().size.y >= 24:
						register_deck(Vector3i(x, y, layer), maxf(0.12, level + 0.12))
						continue
				if (rule["class"] == "water" and (int(info.get("passage", 0)) & 15) == 15) \
						or (rule.get("projection") == "terrain" and not flush_terrain.get(cell, false)) \
						or Spatial.has_word(str(info.get("image_name", "")).to_lower(), ["chasm", "abyss", "深渊", "沟壑"]):
					gap = true
					level = maxf(level, layer * LAYER_GAP)
	# Continue the same deck artwork onto its banks. Allow partly transparent ends and ramps.
	for key: Vector3i in bridge_decks.keys():
		var id := tile_at(key)
		for direction: Vector2i in SIDES:
			var cell := Vector2i(key.x, key.y) + direction
			if deck_heights.has(cell) or not Rect2i(Vector2i.ZERO, size).has_point(cell):
				continue
			for layer in range(1, layers.size()):
				var end := Vector3i(cell.x, cell.y, layer)
				var end_id := tile_at(end)
				if end_id < XP.TILESET_START or XP.atlas_coord(end_id) - XP.atlas_coord(id) != direction:
					continue
				if rule_for(end_id).get("projection") == "arch_deck" \
						or (not flush_terrain.get(cell, false) and Spatial.is_bridge_deck(assets.tile_info.get(end_id, {}), rule_for(end_id), true)):
					register_deck(end, bridge_decks[key])
	# A bank-end face may belong to a deck tile recovered by the continuation pass.
	for key in arch_faces:
		var course := 0 if XP.atlas_coord(tile_at(key)).y == 49 else 1
		var deck := Vector2i(key.x, key.y - course - 1)
		if deck_heights.has(deck):
			bridge_arches[key] = {"deck": deck, "course": course}
	var seen_decks := {}
	for seed: Vector2i in deck_heights.keys():
		if seen_decks.has(seed):
			continue
		var span_cells: Array[Vector2i] = [seed]
		seen_decks[seed] = true
		var span_y := float(deck_heights[seed])
		var idx := 0
		while idx < span_cells.size():
			var cur := span_cells[idx]
			idx += 1
			span_y = maxf(span_y, float(deck_heights[cur]))
			for dir: Vector2i in SIDES:
				var nb := cur + dir
				if deck_heights.has(nb) and not seen_decks.has(nb):
					seen_decks[nb] = true
					span_cells.append(nb)
		for cur in span_cells:
			deck_heights[cur] = span_y
	for key: Vector3i in bridge_decks.keys():
		bridge_decks[key] = deck_heights[Vector2i(key.x, key.y)]
	index_arch_approaches()
	for key: Vector3i in bridge_decks:
		var id := tile_at(key)
		if rule_for(id).get("projection") != "arch_deck" or XP.atlas_coord(id).y != 47:
			continue
		var deck := Vector2i(key.x, key.y)
		var north := deck + Vector2i.UP
		if has_arch_detail(north, "arch_parapet") or (XP.atlas_coord(id).x == 7 and has_arch_detail(north + Vector2i.LEFT, "arch_parapet")):
			arch_parapets[north] = deck


func has_arch_detail(cell: Vector2i, projection: String) -> bool:
	if not Rect2i(Vector2i.ZERO, size).has_point(cell):
		return false
	for layer in range(layers.size()):
		var id := tile_at(Vector3i(cell.x, cell.y, layer))
		if id >= XP.TILESET_START and rule_for(id).get("projection") == projection:
			return true
	return false


func index_arch_approaches() -> void:
	var ends := {}
	for key: Vector3i in bridge_decks:
		var id := tile_at(key)
		if rule_for(id).get("projection") != "arch_deck":
			continue
		var column := XP.atlas_coord(id).x
		if column not in [0, 7]:
			continue
		var cell := Vector2i(key.x, key.y)
		var outward := Vector2i.LEFT if column == 0 else Vector2i.RIGHT
		var bank := cell + outward
		if spatial.passage_open(cell, bank) and not border_has_water(bank):
			ends[cell.x] = {"outward": outward, "base": terrain_height(Vector2(bank) + Vector2.ONE * 0.5)}
	for key: Vector3i in bridge_decks:
		var cell := Vector2i(key.x, key.y)
		if ends.has(cell.x) and rule_for(tile_at(key)).get("projection") == "arch_deck":
			register_arch_approach(cell, ends[cell.x], float(deck_heights[cell]))
	for key: Vector3i in bridge_arches:
		var cell := Vector2i(key.x, key.y)
		var deck: Vector2i = bridge_arches[key]["deck"]
		if bridge_arches[key]["course"] != 0 or not arch_approaches.has(deck) or not spatial.passage_open(cell, deck):
			continue
		arch_approaches[cell] = arch_approaches[deck]
		deck_heights[cell] = deck_heights[deck]
		if ends.has(cell.x):
			var outward: Vector2i = ends[cell.x]["outward"]
			var bank := cell + outward
			if spatial.passage_open(cell, bank) and arch_approaches.has(deck + outward):
				arch_approaches[bank] = arch_approaches[deck + outward]


func register_arch_approach(cell: Vector2i, end: Dictionary, deck_y: float) -> void:
	var outward: Vector2i = end["outward"]
	var bank := cell + outward
	var bank_y := float(end["base"])
	var lip := move_toward(bank_y, deck_y, 0.45)
	var inner_y := move_toward(deck_y, bank_y, 0.24)
	var inner := cell - outward
	if deck_heights.has(inner):
		arch_approaches[inner] = Vector2(inner_y, deck_y) if outward.x < 0 else Vector2(deck_y, inner_y)
	else:
		inner_y = deck_y
	arch_approaches[cell] = Vector2(lip, inner_y) if outward.x < 0 else Vector2(inner_y, lip)
	if Rect2i(Vector2i.ZERO, size).has_point(bank) and not border_has_water(bank):
		arch_approaches[bank] = Vector2(bank_y, lip) if outward.x < 0 else Vector2(lip, bank_y)


func register_deck(key: Vector3i, height: float) -> void:
	var cell := Vector2i(key.x, key.y)
	deck_heights[cell] = height
	bridge_decks[key] = height
	if not first_deck_layer.has(cell):
		first_deck_layer[cell] = key.z


static func to_key(value: Array) -> Vector3i:
	return Vector3i(value[0], value[1], value[2])


func tile_at(key: Vector3i) -> int:
	return int(layers[key.z][key.y][key.x])


func tile_region(id: int, clean_shadow: bool = false, bridge_shadow: bool = false) -> Rect2:
	var key: Variant = "bridge/%d" % id if bridge_shadow else ("upright/%d" % id if clean_shadow else id)
	if atlas.regions.has(key):
		return atlas.regions[key]
	var image: Image = upright_image(id) if clean_shadow else assets.tile(id)
	if image == null or image.get_used_rect().size == Vector2i.ZERO:
		return Rect2()
	if bridge_shadow:
		image = image.duplicate()
		var shadow_color := Color(rules.get("cutout_shadow_color", "#635c74"))
		var arch_shadow := Color("#373442")
		for y in range(XP.TILE):
			for x in range(XP.TILE):
				var pixel := image.get_pixel(x, y)
				var opaque := Color(pixel, 1.0)
				if (pixel.a < 0.6 and opaque.is_equal_approx(shadow_color)) or opaque.is_equal_approx(arch_shadow):
					image.set_pixel(x, y, Color(pixel, 0.0))
	if image.get_used_rect().size == Vector2i.ZERO:
		return Rect2()
	return atlas.insert(key, image)


func soft_ground_region(id: int, key: Vector3i, rule: Dictionary) -> Rect2:
	var cell := Vector2i(key.x, key.y)
	var bounds := Rect2i(Vector2i.ZERO, size)
	var region_cells := {}
	for y in range(-2, 3):
		for x in range(-2, 3):
			var sample := (cell + Vector2i(x, y)).clamp(bounds.position, bounds.end - Vector2i.ONE)
			for layer in range(layers.size()):
				var other := tile_at(Vector3i(sample.x, sample.y, layer))
				if other >= 48 and rule_for(other).has("soft_edge"):
					region_cells[Vector2i(x, y)] = true
					break
	var edges := PackedVector2Array()
	var signature := 0
	for y in range(-1, 2):
		for x in range(-1, 2):
			var sample := Vector2i(x, y)
			if not region_cells.has(sample):
				continue
			for side in range(SIDES.size()):
				if region_cells.has(sample + SIDES[side]):
					continue
				var start: Vector2 = (Vector2(sample) + EDGE_CORNERS[side]) * XP.TILE
				edges.append(start)
				edges.append(start + EDGE_RUNS[side] * XP.TILE)
				signature |= 1 << ((y + 1) * 12 + (x + 1) * 4 + side)
	if edges.is_empty():
		return tile_region(id)
	var phase := Vector2i(posmod(cell.x, 7), posmod(cell.y, 7))
	var token := "soft ground/%d/%d/%s" % [id, signature, phase]
	if not atlas.regions.has(token):
		var source := assets.tile(id)
		var image := source.duplicate() as Image
		var feather := float(rule["soft_edge"])
		for y in range(XP.TILE):
			for x in range(XP.TILE):
				var point := Vector2(x + 0.5, y + 0.5)
				var distance := feather * 2.0
				for index in range(0, edges.size(), 2):
					var closest := Geometry2D.get_closest_point_to_segment(point, edges[index], edges[index + 1])
					distance = minf(distance, point.distance_to(closest))
				var world_pixel := Vector2(phase * XP.TILE) + point
				var angle := world_pixel * TAU / (XP.TILE * 7.0)
				var roughness := 1.4 + 1.1 * sin(angle.x * 31.0 + angle.y * 17.0) + 1.3 * cos(angle.y * 23.0 - angle.x * 11.0)
				var pixel := image.get_pixel(x, y)
				pixel.a *= smoothstep(0.0, feather, distance - roughness)
				image.set_pixel(x, y, pixel)
		atlas.insert(token, image)
	return atlas.regions[token]


func upright_image(id: int) -> Image:
	if upright_images.has(id):
		return upright_images[id]
	var image := assets.tile(id)
	var strip_void: bool = rule_for(id).get("clean_shadow", false) and rules.has("cutout_shadow_color")
	if image != null and (strip_void or image.detect_alpha() == Image.ALPHA_BLEND):
		image = image.duplicate()
		var shadow := Color(rules.get("cutout_shadow_color", "#635c74"))
		for y in range(XP.TILE):
			for x in range(XP.TILE):
				var pixel := image.get_pixel(x, y)
				if strip_void and Color(pixel, 1.0).is_equal_approx(shadow):
					image.set_pixel(x, y, Color(pixel, 0.0))
				elif pixel.a > 0.0 and pixel.a < 0.78 and ((pixel.v < 0.52 and pixel.s < 0.42) \
						or (pixel.a < 0.6 and Color(pixel, 1.0).is_equal_approx(shadow))):
					image.set_pixel(x, y, Color(pixel, 0.0))
	upright_images[id] = image
	return image


# A terrain autotile can be painted directly into a walkable path. Its
# graphic alone must not add another ledge on a solved, level crossing.
# Follow reciprocal XP exits through the patch so the discontinuity cannot
# simply migrate one cell from the edge. Isolated and blocked ledges stay up.
func terrain_meets_path(seed: Vector2i) -> bool:
	if flush_terrain.has(seed):
		return flush_terrain[seed]
	var level := float(elevation_cells.get(seed, 0.0))
	var queue: Array[Vector2i] = [seed]
	var seen := {seed: true}
	var flush := false
	var index := 0
	while index < queue.size():
		var cell := queue[index]
		index += 1
		for side: Vector2i in SIDES:
			var next := cell + side
			if seen.has(next) or not spatial.passage_open(cell, next) or stair_cells.has(next) \
					or not is_equal_approx(level, float(elevation_cells.get(next, 0.0))):
				continue
			var id := int(layers[0][next.y][next.x])
			if id < 48:
				continue
			var rule := rule_for(id)
			if id < XP.TILESET_START and rule.get("projection") == "terrain" and not map_rules_by_slot.has(int(id / 48)):
				seen[next] = true
				queue.append(next)
			elif rule["class"] == "ground" and rule.get("projection") != "void":
				flush = true
	for cell: Vector2i in queue:
		flush_terrain[cell] = flush
	return flush


func sample_terrain(id: int, key: Vector3i, rule: Dictionary) -> void:
	if room_geometry != null and room_geometry.is_border(id):
		return
	var cell := Vector2i(key.x, key.y)
	if rule.get("projection") not in ["terrain", "sill"] or (is_cave_style() and cutout.has(cell)):
		return
	if key.z == 0 and id < XP.TILESET_START and rule["projection"] == "terrain" \
			and layout["space"] == "exterior" and not map_rules_by_slot.has(int(id / 48)) and terrain_meets_path(cell):
		return
	# Inferred elevations only come from a cell's base. Authored elevations may occupy upper layers.
	if key.z > 0 and id < XP.TILESET_START and not rules_by_slot.has(int(assets.tile_info[id]["slot"])):
		for layer in range(key.z):
			if int(layers[layer][key.y][key.x]) >= 48:
				return
	var image: Image = assets.tile(id)
	if image == null:
		return
	var is_sill: bool = rule["projection"] == "sill"
	var void_color := Color(rule.get("void_color", "#000000"))
	var inferred := id < XP.TILESET_START and not rules_by_slot.has(int(assets.tile_info[id]["slot"]))
	for y in range(SUBDIVISIONS):
		for x in range(SUBDIVISIONS):
			var sub := Vector2i(x, y)
			var pixel := image.get_pixelv(sub * PIXELS_PER_SUBCELL + Vector2i(4, 4))
			if pixel.a < 0.55 or (is_sill and pixel.is_equal_approx(void_color)) \
					or (inferred and cutout.has(cell)):
				continue
			var at := Vector2i(key.x, key.y) * SUBDIVISIONS + sub
			var cell_h := float(sill_heights.get(cell, rule["height"])) if is_sill else float(rule["height"])
			if not terrain.has(at) or float(terrain[at]["height"]) < cell_h:
				terrain[at] = {"id": id, "sample": sub, "rule": rule, "height": cell_h, "sill": is_sill}
			terrain_tiles[key] = true


func ground_height(point: Vector2) -> float:
	var cell := Vector2i(point.floor())
	if arch_approaches.has(cell):
		var ends: Vector2 = arch_approaches[cell]
		return lerpf(ends.x, ends.y, point.x - cell.x)
	return maxf(terrain_height(point), float(deck_heights.get(cell, -INF)))


func actor_surface_point(point: Vector2) -> Vector3:
	var cell := Vector2i(point.floor())
	if arch_parapets.has(cell):
		var deck: Vector2i = arch_parapets[cell]
		var edge := arch_deck_edge(deck)
		return Vector3(point.x, lerpf(edge.x, edge.y, point.x - cell.x), maxf(point.y, cell.y + 0.78))
	if ladder_climbs.has(cell):
		var climb: Dictionary = ladder_climbs[cell]
		var span_rows := maxf(0.5, float(climb["y_bot"]) - float(climb["y_top"]))
		var weight := clampf((point.y - float(climb["y_top"])) / span_rows, 0.0, 1.0)
		var depth := lerpf(float(climb["back_z"]), float(climb["front_z"]), weight)
		return Vector3(point.x, lerpf(float(climb["top_y"]), float(climb["base_y"]), weight),
			depth + 0.08)
	return Vector3(point.x, ground_height(point), point.y)


func terrain_height(point: Vector2) -> float:
	var sample: Dictionary = terrain.get(Vector2i((point * SUBDIVISIONS).floor()), {})
	var cell := Vector2i(point.floor())
	var elevation := float(elevation_cells.get(cell, 0.0))
	if stair_cells.has(cell):
		return stair_height(stair_cells[cell], point.y - cell.y)
	elif terrace_corners.has(cell):
		elevation = cave_wall_height(cell, point)
	elif escarpment_cells.has(cell):
		var span: Dictionary = escarpment_cells[cell]["span"]
		if span.has("slope_z0"):
			elevation = cave_wall_height(cell, point) if cave_wall_vertices.has(cell) else escarpment_height(span, point.y)
	elif sample.is_empty() and rules.get("continuous_cave_walls", false) and diorama_floor.has(cell):
		return cave_floor_height(cell, point, elevation)
	return elevation + (0.0 if sample.get("sill", false) else float(sample.get("height", 0.0)))


func is_cave_style() -> bool:
	return bool(rules.get("no_plinth", false)) or "洞" in str(rules.get("name", ""))


func index_indoor_walls() -> void:
	if is_cave_style() or not layout.get("facades", []).is_empty():
		return
	var sill_cells := {}
	for y in range(size.y):
		for x in range(size.x):
			var id := int(layers[0][y][x])
			if id >= 48 and id < XP.TILESET_START and rule_for(id).get("projection") == "sill":
				sill_cells[Vector2i(x, y)] = rule_for(id)
	for x in range(size.x):
		for y in range(size.y - 1):
			var cell := Vector2i(x, y)
			if not sill_cells.has(cell) or sill_cells.has(cell + Vector2i.DOWN):
				continue
			for offset: int in [1, 2, 3]:
				var wy: int = y + offset
				if wy >= size.y:
					break
				var wid := int(layers[0][wy][x])
				if wid < XP.TILESET_START:
					break
				# A repeated brick course above a matching wall foot is also
				# used as flat ground in shafts. Only lift the complete pair.
				if offset == 3 and (wid != int(layers[0][wy - 1][x]) + 8 or int(layers[0][wy - 1][x]) != int(layers[0][wy - 2][x])):
					break
				if rules_by_id.has(wid):
					var rule: Dictionary = rules_by_id[wid]
					var wall_course: bool = rule.get("projection") == "facade" and rule["class"] == "wall"
					if rule.get("projection") == "overlay" and wy + 1 < size.y:
						var below := wy + 1
						if int(layers[0][below][x]) == wid:
							below += 1
						wall_course = below < size.y and int(layers[0][below][x]) == wid + 8 \
							and rules_by_id.get(wid + 8, {}).get("projection") == "facade"
					if not wall_course or layout.has("indoor_wall_cap"):
						break
				var winfo: Dictionary = assets.tile_info.get(wid, {})
				var wimg := assets.tile(wid)
				if int(winfo.get("priority", 0)) == 0 and (int(winfo.get("passage", 0)) & 15) == 15 \
						and wimg != null and wimg.detect_alpha() == Image.ALPHA_NONE:
					auto_indoor_walls[Vector2i(x, wy)] = sill_cells[cell]
				else:
					break
	for x in range(size.x):
		var seen_floor := false
		for y in range(size.y):
			var cell := Vector2i(x, y)
			indoor_floor_north[cell] = seen_floor
			var id := int(layers[0][y][x])
			var mode: String = rule_for(id).get("projection", "") if id >= 48 else ""
			if id >= 48 and not cutout.has(cell) and not sill_cells.has(cell) and not auto_indoor_walls.has(cell) \
					and mode not in ["void", "building_wall", "facade", "gable"]:
				seen_floor = true
	for x in range(size.x):
		var y := 0
		while y < size.y:
			var start := Vector2i(x, y)
			if not sill_cells.has(start):
				y += 1
				continue
			var y0 := y
			while y < size.y and sill_cells.has(Vector2i(x, y)):
				y += 1
			var y1 := y - 1
			var cutaway := bool(indoor_floor_north.get(Vector2i(x, y0), false))
			var masonry_back: bool = layout.has("indoor_wall_cap") and y < size.y and (
				auto_indoor_walls.has(Vector2i(x, y)) or rule_for(int(layers[0][y][x])).get("projection") in ["building_wall", "facade"])
			for yy in range(y0, y1 + 1):
				var c := Vector2i(x, yy)
				if cutaway:
					sill_heights[c] = INDOOR_WALL_CUTAWAY
				elif masonry_back and yy == y1:
					sill_heights[c] = INDOOR_WALL_FULL
				else:
					sill_heights[c] = float(sill_cells[c].get("height", 0.3))


func index_elevations() -> void:
	var platform_heights := {}
	for platform: Dictionary in layout.get("platforms", []):
		var area := XP.rect(platform["rect"]).intersection(Rect2i(Vector2i.ZERO, size))
		for y in range(area.position.y, area.end.y):
			for x in range(area.position.x, area.end.x):
				var cell := Vector2i(x, y)
				if not cutout.has(cell):
					platform_heights[cell] = float(platform["height"])
					platform_cells[cell] = platform
	for cliff: Dictionary in layout.get("cliffs", []):
		var area := XP.rect(cliff["source"])
		for y in range(area.position.y, area.end.y):
			for x in range(area.position.x, area.end.x):
				cliff_cells[Vector2i(x, y)] = cliff
	if not (bool(layout.get("skip_elevation_solver", false)) or Spatial.is_karin_stage(map, layout)):
		solve_topological_elevations(platform_heights)
	else:
		elevation_cells.merge(platform_heights, true)
	for stair: Dictionary in layout.get("stairs", []):
		var area := XP.rect(stair["rect"])
		var south_cell := Vector2i(area.position.x, area.end.y)
		var north_cell := Vector2i(area.position.x, area.position.y - 1)
		var base_h := float(stair["base"]) if stair.has("base") else float(elevation_cells.get(south_cell, 0.0))
		var top_h := float(stair["height"]) if stair.has("height") else float(elevation_cells.get(north_cell, base_h))
		register_stairs(area, top_h, base_h, stair["tile"])
	index_recessed_stairs(platform_heights)
	index_tileset_stairs(platform_heights)


func index_recessed_stairs(platform_heights: Dictionary) -> void:
	if not spatial.has_indoor_stair_art():
		return
	var rule: Dictionary = rules_by_id.get(683, {})
	if rule.get("atlas_rect") != Rect2i(3, 37, 3, 2) or not rule.has("height"):
		return
	for event: Dictionary in map.get("events", []):
		var page := XP.default_page(event)
		if int(page.get("trigger", -1)) != 1 or not str(page.get("character_name", "")).is_empty() \
				or int(page.get("tile_id", 0)) != 0:
			continue
		var portal := Vector2i(event["x"], event["y"])
		var origin := portal + Vector2i.LEFT
		var keys := spatial.match_tiles(origin, [[683, 684, 685], [691, 692, 693]])
		if keys.is_empty() or keys.any(func(key: Vector3i) -> bool:
			var cell := Vector2i(key.x, key.y)
			return stair_cells.has(cell) or platform_heights.has(cell)):
			continue
		var floor_y := float(elevation_cells.get(portal + Vector2i.UP, 0.0))
		var bottom := floor_y - float(rule["height"])
		for key in keys:
			var cell := Vector2i(key.x, key.y)
			# A passable lateral aisle on a stair jamb is a landing. Keep both
			# rows flush there, without filling in the central transfer stair.
			var side := Vector2i(key.x - portal.x, 0)
			var jamb := Vector2i(key.x, portal.y)
			if side.x != 0 and spatial.passage_open(jamb, jamb + side):
				continue
			var entry := key.y == origin.y
			var levels := Vector3(floor_y, bottom, bottom) if entry else Vector3(bottom, floor_y, bottom)
			stair_cells[cell] = {"levels": levels, "tile": rule["side_tile"], "full_width": true,
				"key": key, "rim": floor_y, "reach": 0.78 if entry else 1.0}
			cutout.erase(cell)
			elevation_cells[cell] = (levels.x + levels.y) * 0.5


func solve_topological_elevations(platform_heights: Dictionary = {}) -> void:
	var passage_grid: Array = map.get("cells", {}).get("passage_mask", [])
	var cave: bool = layout["space"] == "interior" and is_cave_style()
	var indoor_stair_art: bool = layout["space"] == "interior" and spatial.has_indoor_stair_art()
	var cell_kind := {}
	var stair_rules := {}
	var cliff_parts := {}
	var has_ladder := {}
	var water_cells := {}
	var has_any_cliff_or_stair := false
	for y in range(size.y):
		for x in range(size.x):
			var cell := Vector2i(x, y)
			if cutout.has(cell):
				cell_kind[cell] = "void"
				continue
			var any_tile := false
			var stair_rule := {}
			var cliff_part := {}
			for layer in range(layers.size()):
				var id := int(layers[layer][y][x])
				if id < 48:
					continue
				var rule := rule_for(id)
				var mode: String = rule.get("projection", "")
				if mode == "void":
					continue
				any_tile = true
				if rule["class"] == "water":
					# A waterfall interrupts the basin even when XP paints water on another layer.
					water_cells[cell] = not is_waterfall(id, rule) and water_cells.get(cell, true)
				if mode == "ladder":
					has_ladder[cell] = true
				elif mode == "stairs" and rule.has("side_tile") and not indoor_stair_art:
					stair_rule = rule
				elif mode == "cliff_face" and cliff_part.is_empty() and not cliff_cells.has(cell):
					cliff_part = {"key": Vector3i(x, y, layer), "rule": rule}
			if not any_tile:
				cell_kind[cell] = "void"
			elif not stair_rule.is_empty():
				cell_kind[cell] = "stairs"
				stair_rules[cell] = stair_rule
				has_any_cliff_or_stair = true
			elif not cliff_part.is_empty():
				cell_kind[cell] = "cliff"
				cliff_parts[cell] = cliff_part
				has_any_cliff_or_stair = true
			else:
				cell_kind[cell] = "ground"
	if not has_any_cliff_or_stair:
		elevation_cells.merge(platform_heights, true)
		return
	var landings := {}
	var walkable_cliff := {}
	for cell: Vector2i in stair_rules:
		if cell_kind.get(cell + Vector2i.DOWN) == "stairs":
			continue
		for direction in [Vector2i.LEFT, Vector2i.RIGHT]:
			var next: Vector2i = cell + direction
			if cell_kind.get(next) == "ground" and spatial.passage_open(cell, next):
				# A sideways exit at the foot makes this entire painted course a landing.
				landings[cell] = true
				for lateral in [Vector2i.LEFT, Vector2i.RIGHT]:
					var column: Vector2i = cell + lateral
					while stair_rules.get(column) == stair_rules[cell] and not stair_rules.has(column + Vector2i.DOWN):
						landings[column] = true
						column += lateral
				break
	for cell: Vector2i in cliff_parts:
		if has_ladder.has(cell):
			continue
		for side: Vector2i in SIDES:
			var next := cell + side
			if cell_kind.get(next) == "ground" and spatial.passage_open(cell, next):
				walkable_cliff[cell] = true
				break
	for cell: Vector2i in landings.keys() + walkable_cliff.keys():
		cell_kind[cell] = "ground"
	var comp := {}
	var comp_walk := {}
	var voronoi_queue: Array[Vector2i] = []
	var pass_dirs := [
		[Vector2i.DOWN, 1, 8],
		[Vector2i.LEFT, 2, 4],
		[Vector2i.RIGHT, 4, 2],
		[Vector2i.UP, 8, 1],
	]
	var num_comps := 0
	for y in range(size.y):
		for x in range(size.x):
			var seed := Vector2i(x, y)
			var pm_seed := int(passage_grid[y][x]) if y < passage_grid.size() else 0
			if cell_kind.get(seed, "") != "ground" or (pm_seed & 15) == 15 or comp.has(seed):
				continue
			var queue: Array[Vector2i] = [seed]
			comp[seed] = num_comps
			var walk_count := 0
			var cursor := 0
			while cursor < queue.size():
				var cur := queue[cursor]
				cursor += 1
				walk_count += 1
				voronoi_queue.append(cur)
				var pm_cur := int(passage_grid[cur.y][cur.x]) if cur.y < passage_grid.size() else 0
				for entry: Array in pass_dirs:
					var delta_dir: Vector2i = entry[0]
					var bit_from := int(entry[1])
					var bit_to := int(entry[2])
					var nxt := cur + delta_dir
					if not Rect2i(Vector2i.ZERO, size).has_point(nxt) or comp.has(nxt) or cell_kind.get(nxt, "") != "ground":
						continue
					var pm_nxt := int(passage_grid[nxt.y][nxt.x]) if nxt.y < passage_grid.size() else 0
					if (pm_cur & bit_from) == 0 and (pm_nxt & bit_to) == 0 and (pm_nxt & 15) != 15:
						comp[nxt] = num_comps
						queue.append(nxt)
			comp_walk[num_comps] = walk_count
			num_comps += 1
	var ground_touch := {}
	var v_cursor := 0
	while v_cursor < voronoi_queue.size():
		var cur := voronoi_queue[v_cursor]
		v_cursor += 1
		var c_id := int(comp[cur])
		for side: Vector2i in SIDES:
			var nxt := cur + side
			if not Rect2i(Vector2i.ZERO, size).has_point(nxt) or cell_kind.get(nxt, "") != "ground":
				continue
			if not comp.has(nxt):
				comp[nxt] = c_id
				voronoi_queue.append(nxt)
			elif int(comp[nxt]) != c_id:
				var other := int(comp[nxt])
				if not ground_touch.has(c_id):
					ground_touch[c_id] = {}
				if not ground_touch.has(other):
					ground_touch[other] = {}
				ground_touch[c_id][other] = true
				ground_touch[other][c_id] = true
	for y in range(size.y):
		for x in range(size.x):
			var seed := Vector2i(x, y)
			if cell_kind.get(seed, "") != "ground" or comp.has(seed):
				continue
			var queue: Array[Vector2i] = [seed]
			comp[seed] = num_comps
			var cursor := 0
			while cursor < queue.size():
				var cur := queue[cursor]
				cursor += 1
				for side: Vector2i in SIDES:
					var nxt := cur + side
					if Rect2i(Vector2i.ZERO, size).has_point(nxt) and not comp.has(nxt) and cell_kind.get(nxt, "") == "ground":
						comp[nxt] = num_comps
						queue.append(nxt)
			comp_walk[num_comps] = 0
			num_comps += 1
	var edges := {}
	for x in range(size.x):
		var y := 0
		while y < size.y:
			var kind_here: String = cell_kind.get(Vector2i(x, y), "")
			if kind_here not in ["cliff", "stairs"]:
				y += 1
				continue
			var y0 := y
			var has_conn := false
			while y < size.y and cell_kind.get(Vector2i(x, y), "") in ["cliff", "stairs"]:
				var c := Vector2i(x, y)
				if cell_kind.get(c, "") == "stairs" or has_ladder.has(c):
					has_conn = true
				y += 1
			var y1 := y - 1
			var nc: int = int(comp.get(Vector2i(x, y0 - 1), -1))
			var sc: int = int(comp.get(Vector2i(x, y1 + 1), -1))
			if nc != -1 and sc != -1 and nc != sc:
				var pair := Vector2i(sc, nc)
				if not edges.has(pair):
					edges[pair] = []
				edges[pair].append({"rows": y1 - y0 + 1, "conn": has_conn})
	var candidates: Array = []
	for pair: Vector2i in edges:
		var obs: Array = edges[pair]
		var rev: Array = edges.get(Vector2i(pair.y, pair.x), [])
		var conn_rows: Array[int] = []
		var multi_rows: Array[int] = []
		for item: Dictionary in obs:
			var r := int(item["rows"])
			if bool(item["conn"]):
				conn_rows.append(r)
			if r >= 2 or (int(comp_walk.get(pair.y, 0)) > 0 and rev.is_empty()):
				multi_rows.append(r)
		var rev_has_conn := false
		var rev_multi := 0
		for item: Dictionary in rev:
			rev_has_conn = rev_has_conn or bool(item["conn"])
			if int(item["rows"]) >= 2:
				rev_multi += 1
		conn_rows.sort()
		multi_rows.sort()
		if not conn_rows.is_empty():
			var med := conn_rows[conn_rows.size() / 2]
			candidates.append([2, conn_rows.size(), obs.size(), pair.x, pair.y, med])
		elif not multi_rows.is_empty() and not rev_has_conn and multi_rows.size() > rev_multi \
				and (multi_rows.size() >= 2 or (obs.size() >= 2 and rev.is_empty())):
			var med := multi_rows[multi_rows.size() / 2]
			candidates.append([1, multi_rows.size(), obs.size(), pair.x, pair.y, med])
	candidates.sort_custom(func(a: Array, b: Array) -> bool:
		if a[0] != b[0]:
			return int(a[0]) > int(b[0])
		if a[1] != b[1]:
			return int(a[1]) > int(b[1])
		return int(a[2]) > int(b[2]))
	var dag := {}
	var in_deg := {}
	for cand: Array in candidates:
		var u := int(cand[3])
		var v := int(cand[4])
		if not dag_reaches(dag, v, u):
			var dh := maxf(0.58, float(cand[5]) * CLIFF_STEP)
			if not dag.has(u):
				dag[u] = []
			dag[u].append([v, dh, 8.0 if cand[0] == 2 else minf(3.0, cand[1] * 0.5)])
			in_deg[v] = int(in_deg.get(v, 0)) + 1
	var comp_h := {}
	var remaining := in_deg.duplicate()
	var ready: Array[int] = []
	for c in range(num_comps):
		comp_h[c] = 0.0
		if not in_deg.has(c):
			ready.append(c)
	var cursor := 0
	while cursor < ready.size():
		var u := ready[cursor]
		cursor += 1
		var height := float(comp_h[u])
		for edge: Array in dag.get(u, []):
			var v := int(edge[0])
			comp_h[v] = maxf(float(comp_h[v]), height + float(edge[1]))
			remaining[v] -= 1
			if remaining[v] == 0:
				ready.append(v)
	var max_budget := ELEVATION_SAFETY_LIMIT
	cap_elevation_clusters(dag, comp_h, max_budget)
	# Isolated pockets inherit from the solved plateaus without feeding heights back into them.
	for c: int in ground_touch:
		if in_deg.has(c) or dag.has(c):
			continue
		for nb: int in ground_touch[c]:
			if in_deg.has(nb):
				comp_h[c] = maxf(float(comp_h[c]), float(comp_h[nb]))
	# Use a common surface for outdoor terraces. Leave authored platforms
	# and enclosed backdrops without a height transition on their own profiles.
	var terraces: bool = layout["space"] == "exterior" and not cliff_parts.is_empty() \
		and platform_heights.is_empty() and cliff_cells.is_empty() and (not dag.is_empty() or not water_cells.is_empty())
	if terraces:
		reconcile_terraces(comp_h, dag, ground_touch, comp, comp_walk)
		# A sliver enclosed on both sides by the same terrace has no
		# consistent drop. Keep it on that terrace instead of at sea level.
		var north_levels := {}
		for pair: Vector2i in edges:
			if comp_walk[pair.x] <= 2 and not ground_touch.has(pair.x) and comp_walk[pair.y] > 2 \
					and not edges[pair].any(func(edge: Dictionary) -> bool: return edge["conn"]):
				north_levels[pair.x] = comp_h[pair.y]
		for pair: Vector2i in edges:
			if north_levels.has(pair.y) and is_equal_approx(north_levels[pair.y], comp_h[pair.x]) \
					and not edges[pair].any(func(edge: Dictionary) -> bool: return edge["conn"]):
				comp_h[pair.y] = comp_h[pair.x]
	for cell: Vector2i in comp:
		elevation_cells[cell] = comp_h[comp[cell]]
	elevation_cells.merge(platform_heights, true)
	level_water_basins(water_cells, cell_kind, passage_grid, platform_heights, terraces)
	for cell: Vector2i in landings:
		if not platform_heights.has(cell):
			var height := float(elevation_cells[cell])
			register_stairs(Rect2i(cell, Vector2i.ONE), height, height, stair_rules[cell]["side_tile"], true)
	for x in range(size.x):
		var y := 0
		while y < size.y:
			var start := Vector2i(x, y)
			if cell_kind.get(start, "") != "stairs" or platform_heights.has(start):
				y += 1
				continue
			var srule: Dictionary = stair_rules[start]
			var y0 := y
			while cell_kind.get(Vector2i(x, y), "") == "stairs" and not platform_heights.has(Vector2i(x, y)):
				y += 1
			var south_cell := Vector2i(x, y)
			var north_cell := Vector2i(x, y0 - 1)
			var h_south := float(elevation_cells.get(south_cell, 0.0))
			var h_north := h_south + float(srule.get("height", 0.36))
			if comp.has(north_cell) or platform_heights.has(north_cell):
				# Anchor both ends, including flat thresholds and stairs that descend to the north.
				h_north = float(elevation_cells.get(north_cell, 0.0))
			register_stairs(Rect2i(x, y0, 1, y - y0), h_north, h_south, srule["side_tile"], true)
	for x in range(size.x):
		var spans: Array[Dictionary] = []
		var cave_north_wall := cave
		var y := 0
		while y < size.y:
			if not cliff_parts.has(Vector2i(x, y)):
				if cell_kind.get(Vector2i(x, y), "") == "ground" and (int(passage_grid[y][x]) & 15) != 15:
					cave_north_wall = false
				y += 1
				continue
			var y0 := y
			var parts: Array[Dictionary] = []
			while y < size.y and cliff_parts.has(Vector2i(x, y)):
				parts.append(cliff_parts[Vector2i(x, y)])
				y += 1
			var y1 := y - 1
			var rows := y1 - y0 + 1
			var north_cell := Vector2i(x, y0 - 1)
			var south_cell := Vector2i(x, y1 + 1)
			var has_north := comp.has(north_cell) or platform_heights.has(north_cell)
			var has_south := comp.has(south_cell) or platform_heights.has(south_cell)
			var h_north := float(elevation_cells.get(north_cell, 0.0)) if has_north else 0.0
			var h_south := float(elevation_cells.get(south_cell, 0.0)) if has_south else 0.0
			var kind_mode := "divider"
			var base_y := h_south
			var top_y := h_south + clampf(rows * 0.58, 1.05, 1.50)
			var front_z := float(y1 + 1)
			var back_z := float(y0)
			if cave_north_wall:
				kind_mode = "back_wall"
				base_y = h_south
				top_y = minf(max_budget, h_south + maxf(1.46, rows * CLIFF_STEP))
				cave_north_wall = false
			elif has_north and has_south and h_north > h_south + 0.05:
				kind_mode = "step_up"
				base_y = h_south
				top_y = h_north
			elif not has_north and (has_south or cave):
				kind_mode = "back_wall"
				base_y = h_south
				top_y = minf(max_budget, h_south + maxf(1.20, rows * CLIFF_STEP))
			elif has_north and not has_south:
				kind_mode = "south_rim"
				base_y = h_north - 0.48
				top_y = h_north + 0.24
				if cave:
					front_z = float(y1) + 0.92
				else:
					front_z = minf(float(y1) + 0.90, float(y0) + 0.36)
			elif has_north and has_south and h_south > h_north + 0.05:
				kind_mode = "step_down"
				base_y = h_north
				top_y = h_south
			else:
				var lvl := maxf(h_north, h_south)
				var north_walk := false
				for check_y: int in [y0 - 1, y0 - 2]:
					if check_y >= 0 and cell_kind.get(Vector2i(x, check_y), "") == "ground":
						var pm := int(passage_grid[check_y][x]) if check_y < passage_grid.size() else 15
						if (pm & 15) != 15:
							north_walk = true
				base_y = lvl
				var rise := 0.38 if north_walk and rows < 3 else maxf(0.58, rows * CLIFF_STEP)
				top_y = maxf(lvl, minf(max_budget, lvl + rise))
				front_z = float(y1 + 1)
			if terraces:
				# A painted face between two parts of the same plateau is a
				# shallow bank. Do not invent a second wall along its back.
				if kind_mode == "divider":
					top_y = base_y + 0.18
				elif kind_mode == "step_down":
					top_y = h_north
					base_y = h_south
				elif kind_mode == "south_rim":
					top_y = h_north
					base_y = h_north - 0.18
				elif kind_mode == "back_wall":
					top_y = h_south + rows * CLIFF_STEP
			var first_rule: Dictionary = parts.front()["rule"]
			var side_tile: Array = first_rule.get("side_tile", [0, 0])
			var roof_fallback: Array = first_rule.get("roof_tile", [])
			var cap_id := XP.tile_id(roof_fallback) if not roof_fallback.is_empty() else base_id
			var sample_row := y0 - 1 if kind_mode in ["step_up", "south_rim", "divider"] else (y1 + 1 if kind_mode == "step_down" else -1)
			if base_id < 48 and roof_fallback.is_empty() and sample_row >= 0 and sample_row < size.y:
				var cand_id := int(layers[0][sample_row][x])
				if cand_id >= 48 and rule_for(cand_id)["class"] == "ground":
					cap_id = cand_id
			var span := {"x": x, "back_row": y0, "front_row": y1, "parts": parts, "kind": kind_mode,
				"base_y": base_y, "top_y": top_y, "front_z": front_z, "back_z": back_z,
				"side_tile": side_tile, "cap_id": cap_id}
			if terraces or kind_mode in ["step_up", "back_wall", "divider"]:
				span["slope_z0"] = back_z + (0.16 if rows == 1 else 0.22)
			elif cave and kind_mode == "south_rim":
				span["slope_z0"] = back_z
			spans.append(span)
		if not spans.is_empty():
			escarpment_columns[x] = spans
	# Smooth adjacent outer back_wall rim heights so caves have a cohesive skyline instead of sawtooth columns.
	for _pass in range(2):
		var smoothed := {}
		for x: int in escarpment_columns:
			for idx in range(escarpment_columns[x].size()):
				var span: Dictionary = escarpment_columns[x][idx]
				if span["kind"] != "back_wall":
					continue
				var sum := float(span["top_y"]) * 2.0
				var weight := 2.0
				for dx: int in [-1, 1]:
					for nb: Dictionary in escarpment_columns.get(x + dx, []):
						if nb["kind"] == "back_wall" and absf(float(nb["base_y"]) - float(span["base_y"])) < 0.1 \
								and maxi(int(nb["back_row"]), int(span["back_row"])) <= mini(int(nb["front_row"]), int(span["front_row"])) + 1:
							sum += float(nb["top_y"])
							weight += 1.0
				smoothed[Vector2i(x, idx)] = sum / weight
		for key_idx: Vector2i in smoothed:
			escarpment_columns[key_idx.x][key_idx.y]["top_y"] = smoothed[key_idx]
	var span_heights := platform_heights.duplicate()
	for cell: Vector2i in walkable_cliff:
		span_heights[cell] = elevation_cells[cell]
	for x: int in escarpment_columns:
		var spans: Array[Dictionary] = []
		for span: Dictionary in escarpment_columns[x]:
			spans.append_array(split_escarpment_at_platforms(span, span_heights))
		escarpment_columns[x] = spans
		for span in spans:
			for part: Dictionary in span["parts"]:
				var cell := Vector2i(x, part["key"].y)
				escarpment_cells[cell] = part.merged({"span": span})
				if water_cells.get(cell, false):
					continue
				var height := float(span["base_y"])
				if span.has("slope_z0"):
					var course := escarpment_course(span, cell.y)
					height = (course.y + course.w) * 0.5
				elif span["kind"] == "south_rim":
					height += 0.48
				elif span["kind"] == "step_down":
					height = span["top_y"]
				elevation_cells[cell] = height
	if terraces:
		continue_border_cliffs()
	if rules.get("continuous_cave_walls", false) or terraces:
		index_cave_wall_vertices(terraces)
	if terraces:
		index_cliff_entrances()


func continue_border_cliffs() -> void:
	# A winding north wall can leave just one column of its plateau in
	# bounds. That strip has no inland contact to establish its height.
	for x in [0, size.x - 1]:
		var inward := 1 if x == 0 else -1
		var shoulder := edge_escarpment(Vector2i(x + inward, 0))
		if shoulder.get("kind") != "back_wall" or not escarpment_columns.has(x):
			continue
		var lip: Dictionary = escarpment_columns[x].front()
		var rows := int(lip["back_row"])
		if rows < 1 or rows != int(shoulder["front_row"]) + 1 or not lip.has("slope_z0"):
			continue
		var plateau := true
		for y in range(rows):
			var cell := Vector2i(x, y)
			if not elevation_cells.has(cell) or stair_cells.has(cell) or edge_escarpment(cell + Vector2i(inward, 0)) != shoulder:
				plateau = false
		if not plateau:
			continue
		var crest := float(shoulder["top_y"])
		for y in range(rows):
			elevation_cells[Vector2i(x, y)] = crest
		lip["top_y"] = crest
		lip["kind"] = "step_up"
		lip["base_y"] = elevation_cells.get(Vector2i(x, int(lip["front_row"]) + 1), lip["base_y"])
		lip["border_crest"] = true
		for y in range(rows, int(lip["front_row"]) + 1):
			elevation_cells[Vector2i(x, y)] = escarpment_height(lip, y + 0.5)


# A transfer can be painted over a second, ordinary rock tile. Inspect the
# visible course, not just the first layer the elevation solver encountered.
func dark_cliff_course(cell: Vector2i) -> bool:
	if not edge_escarpment(cell).has("slope_z0"):
		return false
	for layer in range(layers.size() - 1, -1, -1):
		var id := tile_at(Vector3i(cell.x, cell.y, layer))
		if id < XP.TILESET_START or rule_for(id).get("projection") != "cliff_face":
			continue
		var image := assets.tile(id)
		if image == null:
			continue
		for x in [12, 16, 20]:
			var pixel := image.get_pixel(x, 16)
			if pixel.a < 0.9 or pixel.v > 0.32:
				return false
		return true
	return false


func index_cliff_entrances() -> void:
	for event: Dictionary in map.get("events", []):
		var foot := Vector2i(event["x"], event["y"])
		var page := XP.default_page(event)
		if int(page.get("trigger", -1)) not in [1, 2] or not str(page.get("character_name", "")).is_empty():
			continue
		if not dark_cliff_course(foot) or not dark_cliff_course(foot + Vector2i.UP):
			continue
		# The walkable threshold can pin an entire painted doorway flat,
		# or contacts around a hill can even reverse the inferred drop.
		var landing := foot + Vector2i.DOWN
		var base := float(elevation_cells.get(landing, 0.0))
		var crown := foot + Vector2i.UP
		if minf(cave_wall_vertices[crown], cave_wall_vertices[crown + Vector2i.RIGHT]) >= base + 1.0:
			continue
		# Keep both jambs level. Follow each rock course outwards, stopping
		# at the first gap so a nearby stair or separate ledge stays put.
		var rises := [0.86, 1.72, 2.18]
		for row in range(rises.size()):
			var center := foot + Vector2i.UP * row
			var target := base + float(rises[row])
			for side in [-1, 1]:
				for distance in range(5):
					var cell := center + Vector2i(side * distance, 0)
					if not edge_escarpment(cell).has("slope_z0"):
						break
					if distance > 0 and not edge_escarpment(cell + Vector2i(side, 0)).has("slope_z0"):
						break
					var vertex := cell if side < 0 else cell + Vector2i.RIGHT
					var height := float(cave_wall_vertices[vertex])
					var weight := 1.0 - smoothstep(0.0, 4.5, distance)
					cave_wall_vertices[vertex] = lerpf(height, maxf(height, target), weight)
		# A painted rock toe can be classified as ground even when the
		# doorway and both courses above it meet at its inner corner.
		# Carry the raised jamb into that corner, keeping the path level.
		for side: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT]:
			var toe := foot + side
			if not terrace_floor(toe) or (int(spatial.passage[toe.y][toe.x]) & 15) != 15:
				continue
			if not edge_escarpment(toe + Vector2i.UP).has("slope_z0"):
				continue
			var vertex := foot if side == Vector2i.LEFT else toe
			if cave_wall_vertices[vertex] > elevation_cells[toe]:
				if not terrace_corners.has(toe):
					terrace_corners[toe] = {}
				terrace_corners[toe][vertex] = cave_wall_vertices[vertex]


# XP passage bits split flat ground at props, fences and painted shadows.
# Fit the observed drops and zero-height contacts together, so a spurious
# long path cannot leave a building footprint at sea level inside a peak.
func reconcile_terraces(heights: Dictionary, dag: Dictionary, contacts: Dictionary, components: Dictionary,
		walk: Dictionary) -> void:
	var links := {}
	for id: int in heights:
		links[id] = []
		for other: int in contacts.get(id, {}):
			links[id].append([other, 0.0, 10.0])
	# Direct contact has the most weight, followed by stairs and ladders,
	# then by the number of columns supporting a painted drop.
	for low: int in dag:
		for edge: Array in dag[low]:
			var high: int = edge[0]
			links[low].append([high, -float(edge[1]), edge[2]])
			links[high].append([low, edge[1], edge[2]])
	for iteration in 32:
		var change := 0.0
		for id: int in links:
			var sum := 0.0
			var weight := 0.0
			for edge: Array in links[id]:
				sum += (float(heights[edge[0]]) + float(edge[1])) * float(edge[2])
				weight += float(edge[2])
			if weight > 0.0:
				var height := clampf(sum / weight, 0.0, ELEVATION_SAFETY_LIMIT)
				change = maxf(change, absf(height - float(heights[id])))
				heights[id] = height
		if change < 0.001:
			break
	# A residual step across unbroken ground creates a hairline wall.
	# Anchor each patch to its largest walkable component. Compare to the
	# anchor, not the previous neighbor, so a staircase cannot collapse.
	var anchors := contacts.keys()
	anchors.sort_custom(func(a: int, b: int) -> bool: return walk[a] > walk[b])
	var aligned := {}
	for anchor: int in anchors:
		if aligned.has(anchor):
			continue
		var patch: Array[int] = [anchor]
		aligned[anchor] = true
		while not patch.is_empty():
			var current: int = patch.pop_back()
			for neighbor: int in contacts[current]:
				if aligned.has(neighbor) or absf(heights[neighbor] - heights[anchor]) > 0.44:
					continue
				aligned[neighbor] = true
				heights[neighbor] = heights[anchor]
				patch.append(neighbor)
	# Tiny islands completely surrounded by cliff tiles have no graph edge.
	# Borrow the nearest solved ground instead of punching a hole through it.
	var queue: Array[Vector2i] = []
	var nearest := {}
	var missing := {}
	for cell: Vector2i in components:
		var id: int = components[cell]
		if links[id].is_empty() and int(walk[id]) <= 1:
			missing[id] = true
		else:
			nearest[cell] = id
			queue.append(cell)
	var cursor := 0
	while not missing.is_empty() and cursor < queue.size():
		var cell := queue[cursor]
		cursor += 1
		for side: Vector2i in SIDES:
			var next := cell + side
			if nearest.has(next) or not Rect2i(Vector2i.ZERO, size).has_point(next):
				continue
			nearest[next] = nearest[cell]
			queue.append(next)
			if components.has(next) and missing.erase(components[next]):
				heights[components[next]] = heights[nearest[cell]]


func index_cave_wall_vertices(terraces := false) -> void:
	var heights := {}
	var boundary_heights := {}
	for cell: Vector2i in escarpment_cells:
		var span: Dictionary = escarpment_cells[cell]["span"]
		if not span.has("slope_z0"):
			continue
		span["slope_z0"] = span["back_z"]
		span["front_z"] = float(int(span["front_row"]) + 1)
		var flat := is_equal_approx(float(span["top_y"]), float(span["base_y"]))
		for corner in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			var vertex: Vector2i = cell + corner
			var height := escarpment_height(span, vertex.y)
			heights[vertex] = heights.get(vertex, Vector2.ZERO) + Vector2(height, 1)
			if flat:
				boundary_heights[vertex] = boundary_heights.get(vertex, Vector2.ZERO) + Vector2(height, 1)
	for vertex: Vector2i in heights:
		if not boundary_heights.has(vertex):
			for delta: Vector2i in [Vector2i(-1, -1), Vector2i.UP, Vector2i.LEFT, Vector2i.ZERO]:
				var cell := vertex + delta
				if terraces and not escarpment_cells.has(cell) and elevation_cells.has(cell):
					var level := float(elevation_cells[cell])
					if stair_cells.has(cell):
						level = stair_height(stair_cells[cell], vertex.y - cell.y)
					boundary_heights[vertex] = boundary_heights.get(vertex, Vector2.ZERO) + Vector2(level, 1)
				elif diorama_floor.has(cell) and not escarpment_cells.has(cell) and not stair_cells.has(cell) \
						and (int(spatial.passage[cell.y][cell.x]) & 15) != 15:
					var floor_y := float(elevation_cells.get(cell, 0.0))
					boundary_heights[vertex] = boundary_heights.get(vertex, Vector2.ZERO) + Vector2(floor_y, 1)
		var weight: Vector2 = boundary_heights.get(vertex, heights[vertex])
		cave_wall_vertices[vertex] = weight.x / weight.y
	var smoothed := cave_wall_vertices.duplicate()
	for vertex: Vector2i in cave_wall_vertices:
		if boundary_heights.has(vertex):
			continue
		var middle := float(cave_wall_vertices[vertex])
		var height := middle * 4.0
		for side: Vector2i in SIDES:
			height += float(cave_wall_vertices.get(vertex + side, middle))
		smoothed[vertex] = height / 8.0
	cave_wall_vertices = smoothed.duplicate()
	if terraces:
		for cell: Vector2i in escarpment_cells:
			var span := edge_escarpment(cell)
			if span.get("border_crest", false) and cell.y == int(span["back_row"]):
				cave_wall_vertices[cell] = span["top_y"]
				cave_wall_vertices[cell + Vector2i.RIGHT] = span["top_y"]
			if cell.y == 0 and span.get("kind") == "back_wall":
				# Keep the crest above the side return even where the ground
				# on the open side of a pass reaches the north map boundary.
				for vertex: Vector2i in [cell, cell + Vector2i.RIGHT]:
					cave_wall_vertices[vertex] = maxf(cave_wall_vertices[vertex], elevation_cells[cell])
		index_terrace_corners()
	# Outer corner tiles carry just the painted outline. Extend the wall crest
	# across them instead of dropping their outside corners to the floor.
	for vertex: Vector2i in cave_rim_neighbors:
		if smoothed.has(vertex):
			continue
		var crest := -INF
		for neighbor: Vector2i in cave_rim_neighbors[vertex]:
			if smoothed.has(neighbor):
				crest = maxf(crest, smoothed[neighbor])
		if is_finite(crest):
			cave_wall_vertices[vertex] = crest
	if not terraces:
		# A divider viewed over the path rises toward the camera. Ease its
		# first course into the path instead of extending a crest through it.
		for cell: Vector2i in diorama_floor:
			if not cave_divider_lip(cell):
				continue
			var continuous := cave_divider_lip(cell + Vector2i.LEFT) or cave_divider_lip(cell + Vector2i.RIGHT)
			cave_divider_lips[cell] = continuous
			if not continuous:
				continue
			for offset: Vector2i in [Vector2i(0, 2), Vector2i(1, 2)]:
				var vertex := cell + offset
				if cave_wall_vertices.has(vertex):
					cave_wall_vertices[vertex] = minf(cave_wall_vertices[vertex], foundation_height(cell) + CLIFF_STEP)


func index_terrace_corners() -> void:
	# At a diagonal bend the lower and upper floors touch just at the
	# corner between two cliffs. Share its height across all four tiles.
	for vertex: Vector2i in cave_wall_vertices:
		for dx: int in [-1, 1]:
			var front := vertex + Vector2i(mini(dx, 0), 0)
			var rear := front - Vector2i(dx, 1)
			if not edge_escarpment(front + Vector2i.UP).has("slope_z0") or not edge_escarpment(rear + Vector2i.DOWN).has("slope_z0"):
				continue
			if not terrace_floor(front) or not terrace_floor(rear) or elevation_cells[front] + CLIFF_STEP >= elevation_cells[rear]:
				continue
			var height := (float(elevation_cells[front]) + float(elevation_cells[rear])) * 0.5
			cave_wall_vertices[vertex] = height
			for cell: Vector2i in [front, rear]:
				if not terrace_corners.has(cell):
					terrace_corners[cell] = {}
				terrace_corners[cell][vertex] = height


func terrace_floor(cell: Vector2i) -> bool:
	if not elevation_cells.has(cell) or escarpment_cells.has(cell) or stair_cells.has(cell) or platform_cells.has(cell):
		return false
	var id := int(layers[0][cell.y][cell.x])
	return id >= 48 and rule_for(id)["class"] == "ground"


func level_water_basins(water_cells: Dictionary, cell_kind: Dictionary, passage: Array, platform_heights: Dictionary = {}, terraces := false) -> void:
	var visited := {}
	for seed: Vector2i in water_cells:
		if visited.has(seed) or not water_cells[seed] or platform_heights.has(seed):
			continue
		var basin: Array[Vector2i] = [seed]
		visited[seed] = true
		var cursor := 0
		var lowest_water := INF
		var coastal_faces := 0
		var lowest_shore := INF
		while cursor < basin.size():
			var cell := basin[cursor]
			cursor += 1
			if terraces and cell_kind.get(cell) == "cliff":
				coastal_faces += 1
			else:
				lowest_water = minf(lowest_water, float(elevation_cells.get(cell, 0.0)))
			for side: Vector2i in SIDES:
				var next := cell + side
				if water_cells.get(next, false) and not platform_heights.has(next) and not visited.has(next):
					basin.append(next)
					visited[next] = true
				elif not water_cells.has(next) and cell_kind.get(next, "void") != "void" and next.y < passage.size() \
						and (int(passage[next.y][next.x]) & 15) != 15:
					lowest_shore = minf(lowest_shore, float(elevation_cells.get(next, INF)))
		var level := lowest_shore if is_finite(lowest_shore) else lowest_water
		if coastal_faces >= 2:
			level = minf(level, lowest_water)
		for cell in basin:
			# The painted lip above a coastal face belongs to the land, even
			# when a sign or another prop blocks passage on the upper layer.
			if coastal_faces >= 2 and cell_kind.get(cell + Vector2i.DOWN) == "cliff" and coastal_lip(cell):
				continue
			elevation_cells[cell] = level if is_finite(level) else 0.0


func coastal_lip(cell: Vector2i) -> bool:
	for layer in range(1, layers.size()):
		var id := tile_at(Vector3i(cell.x, cell.y, layer))
		if id >= XP.TILESET_START and rule_for(id).get("projection") == "overlay" and rule_for(id)["class"] == "ground":
			return true
	return false


func split_escarpment_at_platforms(span: Dictionary, heights: Dictionary) -> Array[Dictionary]:
	var x := int(span["x"])
	var first := int(span["back_row"])
	var past_last := int(span["front_row"]) + 1
	var anchors: Array[int] = []
	for y in range(first, past_last):
		if heights.has(Vector2i(x, y)):
			anchors.append(y)
	if anchors.is_empty():
		return [span]
	# Split the painted courses at each flat override, keeping both slopes flush with the platform.
	var pieces: Array[Dictionary] = []
	var y := first
	anchors.append(past_last)
	for anchor in anchors:
		if y < anchor:
			var top := float(heights.get(Vector2i(x, y - 1), span["top_y"]))
			var base := float(heights.get(Vector2i(x, anchor), span["base_y"]))
			pieces.append(escarpment_slice(span, y, anchor, top, base, 0.16 if anchor - y == 1 else 0.22))
		if anchor < past_last:
			var height := float(heights[Vector2i(x, anchor)])
			pieces.append(escarpment_slice(span, anchor, anchor + 1, height, height, 0.0))
		y = anchor + 1
	return pieces


static func escarpment_slice(span: Dictionary, from_row: int, end_row: int, top: float, base: float, lip: float) -> Dictionary:
	var offset := int(span["back_row"])
	return span.merged({"back_row": from_row, "front_row": end_row - 1, "back_z": float(from_row),
		"front_z": float(end_row), "slope_z0": float(from_row) + lip, "top_y": top, "base_y": base,
		"parts": span["parts"].slice(from_row - offset, end_row - offset)}, true)


static func cap_elevation_clusters(dag: Dictionary, comp_h: Dictionary, budget: float) -> void:
	var neighbors := {}
	for parent: int in dag:
		for edge: Array in dag[parent]:
			var child := int(edge[0])
			if not neighbors.has(parent):
				neighbors[parent] = []
			if not neighbors.has(child):
				neighbors[child] = []
			neighbors[parent].append(child)
			neighbors[child].append(parent)
	var seen := {}
	for seed: int in neighbors:
		if seen.has(seed):
			continue
		var cluster: Array[int] = [seed]
		seen[seed] = true
		var cursor := 0
		var cluster_max := 0.0
		while cursor < cluster.size():
			var component := cluster[cursor]
			cursor += 1
			cluster_max = maxf(cluster_max, float(comp_h[component]))
			for neighbor: int in neighbors[component]:
				if not seen.has(neighbor):
					seen[neighbor] = true
					cluster.append(neighbor)
		if cluster_max > budget:
			var scale_factor := budget / cluster_max
			for component: int in cluster:
				comp_h[component] *= scale_factor


static func dag_reaches(dag: Dictionary, src: int, dst: int) -> bool:
	if src == dst:
		return true
	var seen := {src: true}
	var queue: Array[int] = [src]
	var cursor := 0
	while cursor < queue.size():
		var cur := queue[cursor]
		cursor += 1
		for edge: Array in dag.get(cur, []):
			var nxt := int(edge[0])
			if nxt == dst:
				return true
			if not seen.has(nxt):
				seen[nxt] = true
				queue.append(nxt)
	return false


static func escarpment_course(span: Dictionary, row: int) -> Vector4:
	var rows := float(int(span["front_row"]) - int(span["back_row"]) + 1)
	var first := (row - int(span["back_row"])) / rows
	var last := first + 1.0 / rows
	var z0 := float(span["slope_z0"])
	var z1 := float(span["front_z"])
	var top := float(span["top_y"])
	var base := float(span["base_y"])
	return Vector4(lerpf(z0, z1, first), lerpf(top, base, first),
		lerpf(z0, z1, last), lerpf(top, base, last))


static func escarpment_height(span: Dictionary, z: float) -> float:
	var progress := inverse_lerp(float(span["slope_z0"]), float(span["front_z"]), z)
	return lerpf(float(span["top_y"]), float(span["base_y"]), clampf(progress, 0.0, 1.0))


func escarpment_part(key: Vector3i, rule: Dictionary) -> bool:
	var part: Dictionary = escarpment_cells.get(Vector2i(key.x, key.y), {})
	if part.is_empty() or key.z >= layers.size():
		return false
	if key.z < int(part["key"].z):
		return layout["space"] == "exterior" and cave_wall_vertices.has(Vector2i(key.x, key.y)) \
			and rule["class"] == "ground" and rule.get("projection", "") in ["", "overlay"]
	var mode: String = rule.get("projection", "")
	return mode == "cliff_face" or (part["span"].has("slope_z0") and key.z > int(part["key"].z)
		and ((rule["class"] == "ground" and mode in ["", "overlay"])
			or (rule["class"] == "wall" and mode in ["", "cliff", "facade", "overlay"])))


func place_escarpment_tile(id: int, key: Vector3i) -> void:
	var part: Dictionary = escarpment_cells[Vector2i(key.x, key.y)]
	var span: Dictionary = part["span"]
	if span.has("slope_z0"):
		if key == part["key"]:
			place_escarpment_course(key, span)
		return
	if span["kind"] == "step_down":
		return
	var layer_offset := (key.z - int(part["key"].z)) * FACADE_LAYER_GAP
	var rows := int(span["front_row"]) - int(span["back_row"]) + 1
	var total_h := maxf(0.12, float(span["top_y"]) - float(span["base_y"]))
	var step := total_h / rows
	var course := int(span["front_row"]) - key.y
	var top := Vector3(key.x, float(span["base_y"]) + (course + 1) * step, float(span["front_z"]) + layer_offset)
	var region := supported_region(id, XP.tile_id(span["side_tile"])) if key == part["key"] else tile_region(id, true)
	if not region.has_area():
		return
	var down := Vector3.DOWN * step
	solid.quad(top, Vector3.RIGHT, down, region, Color.WHITE, Rect2(), Vector3(float(span["base_y"]), total_h, 0.0))
	surfaces[key] = {"top": top, "across": Vector3.RIGHT, "down": down}


func place_escarpment_course(key: Vector3i, span: Dictionary) -> void:
	var ids: Array[int] = []
	var painted: Array[Vector3i] = []
	for layer in range(layers.size()):
		var source := Vector3i(key.x, key.y, layer)
		var id := tile_at(source)
		if id < 48 or not escarpment_part(source, rule_for(id)):
			continue
		var image := upright_image(id)
		if image != null and image.get_used_rect().has_area():
			ids.append(id)
			painted.append(source)
	var backed: bool = (is_cave_style() and rules.get("continuous_cave_walls", false)) \
		or (layout["space"] == "exterior" and int(span["back_row"]) == 0)
	var backing := XP.tile_id(span["side_tile"])
	if layout["space"] == "exterior" and cave_wall_vertices.has(Vector2i(key.x, key.y)):
		# Curved edge tiles may only carry half a face. Back their transparent
		# wedges with the authored ground, even when painted over moving water.
		backed = rule_for(tile_at(Vector3i(key.x, key.y, 0)))["class"] != "water" or key.y == int(span["back_row"])
		backing = int(span["cap_id"])
	var region := escarpment_region(ids, backing, backed)
	if not region.has_area():
		return
	var course := escarpment_course(span, key.y)
	var top := Vector3(key.x, course.y, course.x)
	var down := Vector3(0, course.w - course.y, course.z - course.x)
	var across := Vector3.RIGHT
	var corner := Vector2i(key.x, key.y)
	if cave_wall_vertices.has(corner):
		var nw := cave_floor_vertex(corner, 0.0)
		var ne := cave_floor_vertex(corner + Vector2i.RIGHT, 0.0)
		var sw := cave_floor_vertex(corner + Vector2i.DOWN, 0.0)
		top = nw
		across = ne - nw
		down = sw - nw
		cave_floor_quad(ground, corner, 0.0, region)
	else:
		ground.quad(top, across, down, region)
	for source in painted:
		surfaces[source] = {"top": top, "across": across, "down": down}


func escarpment_region(ids: Array[int], side_id: int, backed := false) -> Rect2:
	if ids.is_empty():
		return tile_region(side_id, true)
	var backing := upright_image(side_id) if backed else null
	if ids.size() == 1 and backing == null and not is_cave_style():
		return tile_region(ids[0], true)
	var token := "escarpment/%d/%s" % [side_id if backing != null else 0, str(ids)]
	if not atlas.regions.has(token):
		var cave := is_cave_style()
		var image := backing.duplicate() as Image if backing != null else null
		for id in ids:
			var source := assets.tile(id) if cave else upright_image(id)
			if image == null:
				image = source.duplicate()
			else:
				image.blend_rect(source, Rect2i(0, 0, XP.TILE, XP.TILE), Vector2i.ZERO)
		if cave:
			clear_cave_void_pixels(image)
		atlas.insert(token, image)
	return atlas.regions[token]


func build_escarpment_shells() -> void:
	for x: int in escarpment_columns:
		for span: Dictionary in escarpment_columns[x]:
			var base_y := float(span["base_y"])
			var top_y := float(span["top_y"])
			var front_z := float(span["front_z"])
			var back_z := float(span["back_z"])
			var kind: String = span["kind"]
			var rock := tile_region(XP.tile_id(span["side_tile"]), true)
			var cap := tile_region(int(span["cap_id"]), true)
			if not cap.has_area():
				cap = rock
			var rim_end := float(span.get("slope_z0", front_z))
			var open_rim := is_cave_style() and kind == "back_wall"
			var cap_batch := ground if span.has("slope_z0") or kind == "step_down" or layout["space"] == "exterior" else solid
			var cap_tint := Color.WHITE if cap_batch == ground else Color("#c2bab0")
			var z := back_z
			while z < rim_end - 0.001 and not open_rim:
				var depth := minf(1.0, rim_end - z)
				if cap.has_area():
					cap_batch.quad(Vector3(x, top_y, z), Vector3.RIGHT, Vector3.BACK * depth, cap, cap_tint)
				z += depth
			# The sloped profile's own edge join already closes its north side.
			if span.has("slope_z0"):
				continue
			var north := Vector2i(x, int(span["back_row"]) - 1)
			var north_y := float(elevation_cells.get(north, base_y))
			if rock.has_area() and top_y > north_y + 0.005 and not open_rim:
				solid.quad(Vector3(x + 1, top_y, back_z), Vector3.LEFT, Vector3.DOWN * (top_y - north_y),
					rock, Color("#aba398"))
			var foot_end := float(int(span["front_row"]) + 1)
			var front_cell := Vector2i(x, mini(size.y - 1, int(foot_end)))
			if front_z < foot_end - 0.001 and kind != "south_rim" \
					and (layout["space"] == "exterior" or diorama_floor.has(front_cell)):
				var foot_id := int(layers[0][front_cell.y][x])
				var foot := tile_region(foot_id if foot_id >= 48 else base_id)
				if foot.has_area() or cap.has_area():
					ground.quad(Vector3(x, base_y, front_z), Vector3.RIGHT,
						Vector3.BACK * (foot_end - front_z), foot if foot.has_area() else cap)


func edge_escarpment(cell: Vector2i) -> Dictionary:
	if stair_cells.has(cell):
		return {}
	return escarpment_cells.get(cell, {}).get("span", {})


func owns_elevation_edge(cell: Vector2i, side: int, span: Dictionary) -> bool:
	if platform_cells.has(cell) and not stair_cells.has(cell):
		return true
	if not span.is_empty():
		return SIDES[side].x != 0 or (span.has("slope_z0")
			and cell.y == int(span["front_row"] if side == 1 else span["back_row"]))
	var neighbor: Vector2i = cell + SIDES[side]
	# Passability and basin leveling can leave two ordinary ground cells at different levels.
	return elevation_cells.has(cell) and elevation_cells.has(neighbor) and not stair_cells.has(cell) \
		and not stair_cells.has(neighbor) and not escarpment_cells.has(neighbor) \
		and not is_equal_approx(float(elevation_cells[cell]), float(elevation_cells[neighbor]))


func build_elevation_edges() -> void:
	var side_id := base_id
	if not escarpment_columns.is_empty():
		side_id = XP.tile_id(escarpment_columns.values()[0][0]["side_tile"])
	for cell: Vector2i in elevation_cells:
		var span := edge_escarpment(cell)
		for side in range(SIDES.size()):
			if not owns_elevation_edge(cell, side, span):
				continue
			var neighbor: Vector2i = cell + SIDES[side]
			if is_cave_style() and span.get("kind") == "back_wall" and not diorama_floor.has(neighbor) \
					and (SIDES[side].x == 0 or not rules.get("continuous_cave_walls", false)):
				continue
			if not Rect2i(Vector2i.ZERO, size).has_point(neighbor) and border_has_water(cell):
				continue
			var adjacent := edge_escarpment(neighbor)
			if rules.get("continuous_cave_walls", false):
				if not diorama_floor.has(neighbor):
					continue
				if span.has("slope_z0") and adjacent.has("slope_z0"):
					continue
			if side >= 2 and owns_elevation_edge(neighbor, (side + 2) % SIDES.size(), adjacent):
				continue
			join_elevation_edges(cell, neighbor, side, span, adjacent, side_id)


func join_elevation_edges(cell: Vector2i, neighbor: Vector2i, side: int, span: Dictionary, adjacent: Dictionary, side_id: int) -> void:
	var start: Vector2 = Vector2(cell) + EDGE_CORNERS[side]
	var stride: Vector2 = EDGE_RUNS[side]
	var stations: Array[float] = [0.0, 1.0]
	if stride.y != 0.0:
		for profile: Dictionary in [span, adjacent]:
			for field in ["slope_z0", "front_z"]:
				var t := (float(profile.get(field, start.y)) - start.y) / stride.y
				if t > 0.0 and t < 1.0:
					stations.append(t)
		if stair_cells.has(cell) or stair_cells.has(neighbor):
			for point: Vector2i in [cell, neighbor]:
				if not stair_cells.has(point):
					continue
				var stair: Dictionary = stair_cells[point]
				var count := stair_treads(stair)
				var reach := float(stair.get("reach", 1.0))
				for index in range(1, count + 1):
					var t := (point.y + index * reach / count - start.y) / stride.y
					if t > 0.0 and t < 1.0:
						stations.append(t)
		stations.sort()
	var rock: Array = span.get("side_tile", adjacent.get("side_tile", []))
	if not rock.is_empty():
		side_id = XP.tile_id(rock)
	var from_platform := platform_cells.has(cell) and not stair_cells.has(cell)
	var to_platform := platform_cells.has(neighbor) and not stair_cells.has(neighbor)
	var from_region := edge_region(cell, side_id, from_platform)
	var to_region := edge_region(neighbor, side_id, to_platform)
	for index in range(stations.size() - 1):
		if is_equal_approx(stations[index], stations[index + 1]):
			continue
		var a := start + stride * stations[index]
		var b := start + stride * stations[index + 1]
		var from := edge_levels(cell, neighbor, span, a, b)
		var to := edge_levels(neighbor, cell, adjacent, a, b)
		if not authored_cliff_covers(cell, neighbor, a, b, from, to):
			close_height_gap(a, b, from, to, from_region, 0.05 if from_platform else 0.00001)
		if not authored_cliff_covers(neighbor, cell, b, a, to, from):
			close_height_gap(b, a, Vector2(to.y, to.x), Vector2(from.y, from.x),
				to_region, 0.05 if to_platform else 0.00001)


func edge_region(cell: Vector2i, side_id: int, platform: bool) -> Rect2:
	if platform:
		var record: Dictionary = platform_cells[cell]
		side_id = XP.tile_id(record["side_tile"]) if record.has("side_tile") else base_id
	return tile_region(side_id, true)


func authored_cliff_covers(cell: Vector2i, neighbor: Vector2i, a: Vector2, b: Vector2, high: Vector2, low: Vector2) -> bool:
	var cliff: Dictionary = cliff_cells.get(cell, cliff_cells.get(neighbor, {}))
	if cliff.is_empty():
		return false
	var area := XP.rect(cliff["source"])
	var front := float(cliff["front"])
	var back := front - float(cliff["depth"])
	if a.y == b.y:
		if a.y != front or not (area.position.x <= a.x and a.x <= area.end.x
				and area.position.x <= b.x and b.x <= area.end.x):
			return false
	elif a.x not in [float(area.position.x), float(area.end.x)] or minf(a.y, b.y) < back or maxf(a.y, b.y) > front:
		return false
	return maxf(high.x, high.y) <= float(cliff["height"]) + 0.0001 \
		and minf(low.x, low.y) >= float(cliff.get("base", 0.0)) - 0.0001


func edge_levels(cell: Vector2i, neighbor: Vector2i, span: Dictionary, a: Vector2, b: Vector2) -> Vector2:
	var mid := (a.y + b.y) * 0.5
	var height := float(elevation_cells.get(cell, 0.0))
	if not span.is_empty():
		if span.has("slope_z0"):
			if cave_wall_vertices.has(cell):
				return Vector2(cave_wall_height(cell, a), cave_wall_height(cell, b))
			return Vector2(escarpment_height(span, a.y), escarpment_height(span, b.y))
		height = float(span["top_y"] if mid <= float(span["front_z"]) else span["base_y"])
	elif stair_cells.has(cell):
		var stair: Dictionary = stair_cells[cell]
		var count := stair_treads(stair)
		var reach := float(stair.get("reach", 1.0))
		var index := clampi(floori((mid - cell.y) * count / reach), 0, count)
		height = stair_height(stair, (index + 0.5) * reach / count)
	elif cutout.has(cell) or not Rect2i(Vector2i.ZERO, size).has_point(cell):
		if layout["space"] == "interior":
			height = foundation_height(neighbor) - 0.012
		elif not platform_cells.has(neighbor):
			height = float(elevation_cells.get(neighbor, 0.0))
	elif terrace_corners.has(cell):
		return Vector2(cave_wall_height(cell, a), cave_wall_height(cell, b))
	elif rules.get("continuous_cave_walls", false):
		return Vector2(cave_floor_vertex(Vector2i(a.round()), height).y, cave_floor_vertex(Vector2i(b.round()), height).y)
	return Vector2(height, height)


func close_height_gap(a: Vector2, b: Vector2, high: Vector2, low: Vector2, region: Rect2, threshold: float) -> void:
	var drop := high - low
	if maxf(drop.x, drop.y) <= threshold:
		return
	var start := Vector3(a.x, high.x, a.y)
	var end := Vector3(b.x, high.y, b.y)
	var batch := ground if region.has_area() else volumes
	var tint := Color("#c2bbb0") if region.has_area() else Color("#80786f")
	# Split where the profiles cross. Exactly one column is higher on each side of the intersection.
	if drop.x <= 0.0:
		start = start.lerp(end, drop.x / (drop.x - drop.y))
		drop.x = 0.0
	elif drop.y <= 0.0:
		end = start.lerp(end, drop.x / (drop.x - drop.y))
		drop.y = 0.0
	# Keep the rock grain vertical at a taper. A gable triangle maps its
	# peak to the middle of the tile and turns a stone return sideways.
	batch.quad(start, end - start, Vector3.DOWN * drop.x, region, tint, Rect2(), Vector3.ZERO, drop.x - drop.y)


func index_tileset_stairs(platform_heights: Dictionary = {}) -> void:
	if not rules_by_id.values().any(func(rule: Dictionary) -> bool:
		return rule.get("projection") == "stairs" and rule.has("height")):
		return
	var stairs := {}
	for layer in range(layers.size()):
		for y in range(size.y):
			for x in range(size.x):
				var cell := Vector2i(x, y)
				var rule: Dictionary = rules_by_id.get(tile_at(Vector3i(x, y, layer)), {})
				if not stair_cells.has(cell) and not platform_heights.has(cell) \
						and rule.get("projection") == "stairs" and rule.has("height") and rule.has("side_tile"):
					stairs[cell] = rule
	for cell: Vector2i in stairs:
		var rule: Dictionary = stairs[cell]
		if stairs.get(cell + Vector2i.UP) == rule:
			continue
		var length := 1
		while stairs.get(cell + Vector2i(0, length)) == rule:
			length += 1
		var base := float(elevation_cells.get(cell + Vector2i(0, length), 0.0))
		# Unlike a transfer stair (blocked head), a stripe open onto an
		# equal-level floor at both ends cannot climb above that floor.
		var north := cell + Vector2i.UP
		var south := cell + Vector2i(0, length)
		var upper := base + float(rule["height"])
		if spatial.has_indoor_stair_art() and spatial.passage_open(cell, north) and not stairs.has(north) \
				and stair_has_landing(stairs, cell, south):
			upper = float(elevation_cells.get(north, 0.0))
		register_stairs(Rect2i(cell, Vector2i(1, length)), upper, base, rule["side_tile"], true)


# An end post can block one column of a broad stair. A walker on its
# last tread can still use the same landing via a matching adjacent run.
func stair_has_landing(stairs: Dictionary, head: Vector2i, exit_cell: Vector2i) -> bool:
	if stairs.has(exit_cell):
		return false
	var last := exit_cell + Vector2i.UP
	if spatial.passage_open(last, exit_cell):
		return true
	var base := float(elevation_cells.get(exit_cell, 0.0))
	for side: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT]:
		var offset := side
		while spatial.passage_open(last + offset - side, last + offset):
			if stairs.has(exit_cell + offset) or stairs.has(head + offset + Vector2i.UP) \
					or not is_equal_approx(float(elevation_cells.get(exit_cell + offset, 0.0)), base):
				break
			var aligned := true
			for y in range(head.y, exit_cell.y):
				if stairs.get(Vector2i(head.x, y) + offset) != stairs[head]:
					aligned = false
					break
			if not aligned:
				break
			if spatial.passage_open(last + offset, exit_cell + offset):
				return true
			offset += side
	return false


func register_stairs(area: Rect2i, height: float, base: float, tile: Array, full_width := false) -> void:
	var foundation := minf(height, base)
	for y in range(area.position.y, area.end.y):
		var progress := float(y - area.position.y) / area.size.y
		var north_y := lerpf(height, base, progress)
		var south_y := lerpf(height, base, progress + 1.0 / area.size.y)
		for x in range(area.position.x, area.end.x):
			var cell := Vector2i(x, y)
			elevation_cells[cell] = (north_y + south_y) * 0.5
			stair_cells[cell] = {"levels": Vector3(north_y, south_y, foundation), "tile": tile, "full_width": full_width}


static func stair_height(stair: Dictionary, progress: float) -> float:
	var levels: Vector3 = stair["levels"]
	return lerpf(levels.x, levels.y, clampf(progress / float(stair.get("reach", 1.0)), 0.0, 1.0))


static func stair_treads(stair: Dictionary) -> int:
	var levels: Vector3 = stair["levels"]
	return maxi(2, ceili(absf(levels.x - levels.y) / 0.20))


func build_cliff_foundations(ground_extended: bool) -> void:
	if elevation_cells.is_empty():
		return
	var grass := tile_region(base_id)
	for cell: Vector2i in elevation_cells:
		var height := foundation_height(cell)
		if ground_extended and (height <= 0.0 or escarpment_cells.has(cell)):
			continue
		# The extended ground follows the upper surface. Back gaps between raised cells at its base.
		var foundation_y := 0.0 if ground_extended else height
		ground.quad(Vector3(cell.x, foundation_y - 0.012, cell.y), Vector3.RIGHT, Vector3.BACK, grass)
	for cliff: Dictionary in layout.get("cliffs", []):
		var area := XP.rect(cliff["source"])
		var front := float(cliff["front"])
		var base := float(cliff.get("base", 0.0))
		var rise := float(cliff["height"]) - base
		var depth := float(cliff["depth"])
		var rock := tile_region(XP.tile_id(cliff["side_tile"]), true)
		for x in range(area.position.x, area.end.x):
			# Recessed rock backs any transparent atlas corners and overlaid vegetation.
			for row in range(ceili(rise)):
				var floor_y := base + row
				var height := minf(1.0, rise - row)
				solid.quad(Vector3(x, floor_y + height, front - 0.015), Vector3.RIGHT, Vector3.DOWN * height, rock)
				if x == area.position.x or x == area.end.x - 1:
					var side_x := float(x) if x == area.position.x else x + 1.0
					for along in range(ceili(depth)):
						var stride := minf(1.0, depth - along)
						solid.quad(Vector3(side_x, floor_y + height, front - along),
							Vector3.FORWARD * stride, Vector3.DOWN * height, rock, Color("#c0ad9b"))
			for along in range(ceili(depth)):
				solid.quad(Vector3(x, base + rise - 0.013, front - along),
					Vector3.RIGHT, Vector3.FORWARD * minf(1.0, depth - along), grass)


func terrain_region(sample: Dictionary) -> Rect2:
	var id: int = sample["id"]
	var key := "terrain/%d" % id
	if not atlas.regions.has(key):
		var image: Image = assets.tile(id).duplicate()
		var color := Color(sample["rule"].get("color", "#7e6c4f"))
		var void_color := Color(sample["rule"].get("void_color", "#000000"))
		for y in range(XP.TILE):
			for x in range(XP.TILE):
				var pixel := image.get_pixel(x, y)
				if pixel.a < 0.5 or (sample["sill"] and pixel.is_equal_approx(void_color)):
					image.set_pixel(x, y, color)
				else:
					pixel.a = 1.0
					image.set_pixel(x, y, pixel)
		atlas.insert(key, image)
	var region: Rect2 = atlas.regions[key]
	return Rect2(region.position + Vector2(sample["sample"]) * PIXELS_PER_SUBCELL, Vector2.ONE * PIXELS_PER_SUBCELL)


func terrain_side(rule: Dictionary, id: int) -> Rect2:
	if rule.has("side_rows"):
		var token := "full terrace side/%d" % id
		if not atlas.regions.has(token):
			var rows: Array = rule["side_rows"]
			var sample := assets.tile(id)
			if rule.has("side"):
				var info: Dictionary = assets.tile_info.get(id, {})
				var sheet := assets.load_image(info.get("image_path"))
				if sheet != null:
					sample = XP.autotile(sheet, int(rule["side"]["shape"]), 0)
			if sample != null:
				var strip := sample.get_region(Rect2i(0, int(rows[0]), XP.TILE, int(rows[1] - rows[0])))
				for y in range(strip.get_height()):
					for x in range(strip.get_width()):
						if strip.get_pixel(x, y).a < 0.5:
							strip.set_pixel(x, y, Color(rule["color"]))
				atlas.insert(token, strip)
		return atlas.regions.get(token, Rect2())
	if not rule.has("side"):
		return Rect2()
	var key := "side/%d" % int(rule["slot"])
	if not atlas.regions.has(key):
		var side: Dictionary = rule["side"]
		var sample: Image = assets.tile(int(side["slot"]) * 48 + int(side["shape"]))
		if sample == null:
			return Rect2()
		var strip := sample.get_region(XP.rect(side["pixels"]))
		for y in range(strip.get_height()):
			for x in range(strip.get_width()):
				if strip.get_pixel(x, y).a < 0.5:
					strip.set_pixel(x, y, Color(rule["color"]))
		atlas.insert(key, strip)
	return atlas.regions[key]


func build_terrain() -> void:
	for key: Vector2i in terrain:
		var sample: Dictionary = terrain[key]
		var cell := Vector2i(Vector2(key * SUBCELL).floor())
		if stair_cells.has(cell) or masonry.heights.has(cell) or masonry.aprons.has(cell):
			continue
		var y: float = float(sample["height"]) + float(elevation_cells.get(cell, 0.0))
		var top := Vector3(key.x * SUBCELL, y, key.y * SUBCELL)
		solid.quad(top, Vector3.RIGHT * SUBCELL, Vector3.BACK * SUBCELL, terrain_region(sample))
		var side_region := terrain_side(sample["rule"], sample["id"])
		var color := Color.WHITE if side_region.has_area() else Color(sample["rule"]["color"])
		var batch := solid if side_region.has_area() else volumes
		for index in range(4):
			var neighbor: Dictionary = terrain.get(key + SIDES[index], {})
			var next: Vector2i = key + SIDES[index]
			if not Rect2i(Vector2i.ZERO, size * SUBDIVISIONS).has_point(next) and border_has_water(cell):
				continue
			var adj := Vector2i(Vector2(next * SUBCELL).floor())
			var drop := y - float(masonry.heights.get(adj, neighbor.get("height", 0.0))) \
				- float(elevation_cells.get(adj, 0.0))
			if drop <= 0.0:
				continue
			var offsets := [Vector3.RIGHT + Vector3.BACK, Vector3.BACK, Vector3.ZERO, Vector3.RIGHT]
			var across := [Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT]
			batch.quad(top + offsets[index] * SUBCELL, across[index] * SUBCELL, Vector3.DOWN * drop, side_region, color)


func index_diorama_void() -> void:
	if is_cave_style():
		index_cave_floor()
		return
	var candidates := {}
	var dark: Dictionary = {}
	var edge: Array[Vector2i] = []
	for y in range(size.y):
		for x in range(size.x):
			var cell := Vector2i(x, y)
			var id := int(layers[0][y][x])
			if not dark.has(id):
				dark[id] = id < 48 or rule_for(id).get("projection") == "void" or spatial.dark_tile(id)
			if not dark[id] or (id >= 48 and rule_for(id)["class"] == "water"):
				continue
			candidates[cell] = true
			if x == 0 or x == size.x - 1 or y == 0 or y == size.y - 1:
				edge.append(cell)
				cutout[cell] = true
	var cursor := 0
	while cursor < edge.size():
		var cell := edge[cursor]
		cursor += 1
		for side: Vector2i in SIDES:
			var next := cell + side
			if candidates.has(next) and not cutout.has(next):
				cutout[next] = true
				edge.append(next)


func restore_upper_floors() -> void:
	# XP can paint a walkable ledge on layer 1 or 2 above a blocked, dark
	# backdrop. Repair only those placements after the background flood fill.
	if is_cave_style():
		return
	var coverage := {}
	for cell: Vector2i in cutout.keys():
		if (int(spatial.passage[cell.y][cell.x]) & 15) == 15:
			continue
		var base := int(layers[0][cell.y][cell.x])
		if base < XP.TILESET_START or rules_by_id.has(base) \
				or (int(assets.tile_info[base]["passage"]) & 15) != 15:
			continue
		var linked := false
		for side: Vector2i in SIDES:
			var next := cell + side
			if spatial.passage_open(cell, next) and int(layers[0][next.y][next.x]) >= 48:
				linked = true
				break
		if not linked:
			continue
		var surface: Array[Vector3i] = []
		for z in range(layers.size() - 1, 0, -1):
			var key := Vector3i(cell.x, cell.y, z)
			var id := tile_at(key)
			if id < 48 or int(assets.tile_info[id]["priority"]) != 0:
				continue
			# The highest priority-zero tile decides passage. Its transparent
			# pixels may expose an otherwise blocked lower tile (e.g. a bridge).
			var rule := rule_for(id)
			if rules_by_id.has(id) or rule.has("projection") or rule["class"] not in ["ground", "prop", "baked_shadow"] \
					or (surface.is_empty() and (int(assets.tile_info[id]["passage"]) & 15) == 15):
				break
			surface.append(key)
			if not coverage.has(id):
				var image := assets.tile(id)
				coverage[id] = image != null and image.get_pixel(16, 16).a >= 0.5
			if coverage[id]:
				cutout.erase(cell)
				for part in surface:
					upper_floor_tiles[part] = true
				break


func index_cave_floor() -> void:
	var passage: Array = map["cells"]["passage_mask"]
	var supports_floor := {}
	for y in range(size.y):
		for x in range(size.x):
			var cell := Vector2i(x, y)
			var has_content := false
			var has_floor := false
			for layer in range(layers.size()):
				var id := tile_at(Vector3i(x, y, layer))
				if id < 48:
					continue
				var rule := rule_for(id)
				var mode: String = rule.get("projection", "")
				if mode == "void" and rules.get("continuous_cave_walls", false):
					has_content = false
					has_floor = false
					continue
				if mode in ["void", "sill"]:
					continue
				has_content = true
				if not supports_floor.has(id):
					var kind: String = rule["class"]
					supports_floor[id] = kind != "baked_shadow" and (kind != "ground"
						or mode == "stairs" or not spatial.dark_tile(id)
						or (mode == "overlay" and id >= XP.TILESET_START and assets.tile(id) != null
							and assets.tile(id).get_used_rect().has_area()))
				has_floor = has_floor or supports_floor[id]
			if has_floor or (has_content and (int(passage[y][x]) & 15) != 15):
				diorama_floor[cell] = true
			else:
				cutout[cell] = true
	for cell: Vector2i in diorama_floor:
		for side in range(SIDES.size()):
			if diorama_floor.has(cell + SIDES[side]):
				continue
			cave_rim_tiles[cell] = true
			if rules.get("continuous_cave_walls", false):
				var first := cell + Vector2i(EDGE_CORNERS[side])
				var last := first + Vector2i(EDGE_RUNS[side])
				for pair in [[first, last], [last, first]]:
					if not cave_rim_neighbors.has(pair[0]):
						cave_rim_neighbors[pair[0]] = []
					cave_rim_neighbors[pair[0]].append(pair[1])


func foundation_height(cell: Vector2i) -> float:
	if stair_cells.has(cell):
		return float(stair_cells[cell]["levels"].z)
	var height := float(elevation_cells.get(cell, 0.0))
	if escarpment_cells.has(cell):
		height = minf(height, float(escarpment_cells[cell]["span"]["base_y"]))
		# The shared rim may dip below the original column at a bend.
		# Keep the backing plane below both triangles of the finished face.
		if layout["space"] == "exterior" and cave_wall_vertices.has(cell):
			for offset: Vector2i in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
				height = minf(height, float(cave_wall_vertices.get(cell + offset, height)))
	return height


func build_diorama() -> void:
	if is_cave_style():
		var stone := tile_region(base_id, true)
		var floor_batch := ground if stone.has_area() else volumes
		var tone := Color.WHITE if stone.has_area() else Color("#80786f")
		if rules.get("continuous_cave_walls", false):
			build_cave_rim(stone, floor_batch, tone)
			return
		for cell: Vector2i in diorama_floor:
			var top := Vector3(cell.x, foundation_height(cell) - 0.012, cell.y)
			if cave_rim_tiles.has(cell) and not escarpment_cells.has(cell):
				var rim := cave_rim_region(cell)
				if rim.has_area():
					ground.quad(top, Vector3.RIGHT, Vector3.BACK, rim)
					cave_rim_surfaces[cell] = true
					continue
			floor_batch.quad(top, Vector3.RIGHT, Vector3.BACK, stone, tone)
			for side in range(SIDES.size()):
				if not diorama_floor.has(cell + SIDES[side]) and not escarpment_cells.has(cell):
					var corner: Vector2 = EDGE_CORNERS[side]
					var stride: Vector2 = EDGE_RUNS[side]
					floor_batch.quad(top + Vector3(corner.x, 0.0, corner.y), Vector3(stride.x, 0.0, stride.y),
						Vector3.DOWN * 0.12, stone, tone.darkened(0.25))
		return
	for y in range(size.y):
		for x in range(size.x):
			var cell := Vector2i(x, y)
			var id := int(layers[0][y][x])
			if id >= 48 and not cutout.has(cell) and rule_for(id).get("projection") != "void":
				diorama_floor[cell] = true
	for key: Vector3i in terrain_tiles:
		diorama_floor[Vector2i(key.x, key.y)] = true
	var corners := [Vector3.RIGHT + Vector3.BACK, Vector3.BACK, Vector3.ZERO, Vector3.RIGHT]
	var across := [Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT]
	for cell: Vector2i in diorama_floor:
		if stair_cells.get(cell, {}).has("rim"):
			continue
		var top := Vector3(cell.x, -0.014, cell.y)
		volumes.quad(top, Vector3.RIGHT, Vector3.BACK, Rect2(), Color("#47342b"))
		for i in range(4):
			if diorama_floor.has(cell + SIDES[i]):
				continue
			var start: Vector3 = top + corners[i]
			volumes.quad(start, across[i], Vector3.DOWN * 0.066, Rect2(), Color("#685044"))
			volumes.quad(start + Vector3.DOWN * 0.066, across[i], Vector3.DOWN * 0.318, Rect2(), Color("#413029"))
			volumes.quad(start + Vector3.DOWN * 0.384, across[i], Vector3.DOWN * 0.066, Rect2(), Color("#31231f"))


func surface_vertex(cell: Vector2i, vertex: Vector2i, height: float, edge_lift := 0.0) -> Vector3:
	if terrace_corners.has(cell):
		var level := float(terrace_corners[cell].get(vertex, elevation_cells[cell]))
		return Vector3(vertex.x, level + edge_lift, vertex.y)
	return cave_floor_vertex(vertex, height, edge_lift)


func cave_wall_height(cell: Vector2i, point: Vector2) -> float:
	var progress := (point - Vector2(cell)).clampf(0.0, 1.0)
	var ne := surface_vertex(cell, cell + Vector2i.RIGHT, 0.0).y
	var sw := surface_vertex(cell, cell + Vector2i.DOWN, 0.0).y
	var nw := surface_vertex(cell, cell, 0.0).y
	var se := surface_vertex(cell, cell + Vector2i.ONE, 0.0).y
	if layout["space"] == "exterior" and absf(nw - se) < absf(ne - sw):
		if progress.x >= progress.y:
			return nw + (ne - nw) * progress.x + (se - ne) * progress.y
		return nw + (sw - nw) * progress.y + (se - sw) * progress.x
	if progress.x + progress.y <= 1.0:
		return nw + (ne - nw) * progress.x + (sw - nw) * progress.y
	return se + (sw - se) * (1.0 - progress.x) + (ne - se) * (1.0 - progress.y)


func cave_floor_vertex(vertex: Vector2i, height: float, edge_lift := 0.0) -> Vector3:
	var point := Vector2(vertex)
	var neighbors: Array = cave_rim_neighbors.get(vertex, [])
	var wall := cave_wall_vertices.has(vertex)
	if wall:
		height = float(cave_wall_vertices[vertex]) + edge_lift
	elif not neighbors.is_empty():
		var count := 0
		var sum := 0.0
		for delta: Vector2i in [Vector2i(-1, -1), Vector2i.UP, Vector2i.LEFT, Vector2i.ZERO]:
			if diorama_floor.has(vertex + delta):
				sum += foundation_height(vertex + delta)
				count += 1
		height = sum / count - 0.012 + edge_lift
	if wall and neighbors.size() == 2:
		var left := float(cave_wall_vertices.get(neighbors[0], height - edge_lift)) + edge_lift
		var right := float(cave_wall_vertices.get(neighbors[1], height - edge_lift)) + edge_lift
		height = lerpf(height, (left + right) * 0.5, 0.52)
	return Vector3(point.x, height, point.y)


func cave_floor_quad(batch: Meshes.Batch, cell: Vector2i, height: float, region: Rect2, tone := Color.WHITE,
		edge_lift := 0.0) -> void:
	var nw := surface_vertex(cell, cell, height, edge_lift)
	var ne := surface_vertex(cell, cell + Vector2i.RIGHT, height, edge_lift)
	var sw := surface_vertex(cell, cell + Vector2i.DOWN, height, edge_lift)
	var se := surface_vertex(cell, cell + Vector2i.ONE, height, edge_lift)
	batch.quad(nw, ne - nw, sw - nw, region, tone, Rect2(), Vector3.ZERO, se.y - ne.y - sw.y + nw.y)
	batch.vertices[batch.vertices.size() - 1] = se
	# Split a stepped bend along its flatter diagonal. Cutting across the
	# slope alternates flat and steep triangles on every other course.
	if layout["space"] == "exterior" and absf(nw.y - se.y) < absf(ne.y - sw.y):
		var start := batch.vertices.size() - 4
		batch.indices[batch.indices.size() - 4] = start + 3
		batch.indices[batch.indices.size() - 3] = start
		batch.indices[batch.indices.size() - 2] = start + 3
		batch.indices[batch.indices.size() - 1] = start + 2


func cave_floor_height(cell: Vector2i, point: Vector2, height: float) -> float:
	# Read the same two triangles as cave_floor_quad, including rim vertices.
	var a := cave_floor_vertex(cell, height, 0.012)
	var b := cave_floor_vertex(cell + Vector2i.RIGHT, height, 0.012)
	var c := cave_floor_vertex(cell + Vector2i.DOWN, height, 0.012)
	var d := cave_floor_vertex(cell + Vector2i.ONE, height, 0.012)
	for triangle: Array in [[a, b, c], [d, c, b]]:
		var origin: Vector3 = triangle[0]
		var along: Vector3 = triangle[1] - origin
		var across: Vector3 = triangle[2] - origin
		var u := Vector2(along.x, along.z)
		var v := Vector2(across.x, across.z)
		var local := point - Vector2(origin.x, origin.z)
		var area := u.cross(v)
		if is_zero_approx(area):
			continue
		var s := local.cross(v) / area
		var t := u.cross(local) / area
		if s >= -0.00001 and t >= -0.00001 and s + t <= 1.00001:
			return origin.y + along.y * s + across.y * t
	return height


func build_cave_rim(stone: Rect2, floor_batch: Meshes.Batch, tone: Color) -> void:
	# Trace the silhouette on the source pixels, including inward corners.
	# Extruding each exposed pixel also extrudes the dither around the outline.
	for cell: Vector2i in diorama_floor:
		if edge_escarpment(cell).has("slope_z0"):
			continue
		var rim := cave_rim_region(cell)
		if rim.has_area():
			cave_rim_surfaces[cell] = true
		cave_floor_quad(floor_batch, cell, foundation_height(cell) - 0.012, rim if rim.has_area() else stone, tone)
	# The painted outline is transparent on both sides of an inside bend.
	# Keep the silhouette but back the joint with the original rock surface.
	for lip: Vector2i in cave_divider_lips:
		cave_floor_quad(floor_batch, lip, foundation_height(lip) - 0.025, stone, tone, -0.013)
		var below := lip + Vector2i.DOWN
		if cave_divider_lips[lip] and not cave_rim_tiles.has(below):
			cave_floor_quad(floor_batch, below, foundation_height(below) - 0.025, stone, tone.darkened(0.16), -0.013)


func cave_divider_lip(cell: Vector2i) -> bool:
	if not diorama_floor.has(cell) or cave_rim_tiles.has(cell) or (int(spatial.passage[cell.y][cell.x]) & 15) == 15 \
			or (int(spatial.passage[cell.y + 1][cell.x]) & 15) != 15:
		return false
	var outline := false
	for layer in layers:
		if is_cave_rim_course(int(layer[cell.y][cell.x])):
			outline = true
	if not outline:
		return false
	if edge_escarpment(cell + Vector2i.DOWN).get("kind") == "divider":
		return true
	for side: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP]:
		var near := cell + side
		if (int(spatial.passage[near.y][near.x]) & 15) == 15:
			return false
	for x in range(cell.x - 2, cell.x + 3):
		if edge_escarpment(Vector2i(x, cell.y + 1)).get("kind") == "divider":
			return true
	return false


func border_elevation(point: Vector2) -> float:
	if elevation_cells.is_empty():
		return 0.0
	var clamped := Vector2i(clampi(int(floorf(point.x)), 0, size.x - 1), clampi(int(floorf(point.y)), 0, size.y - 1))
	return float(elevation_cells.get(clamped, 0.0))


func edge_height(point: Vector2) -> float:
	var outside := point.distance_to(point.clamp(Vector2.ZERO, Vector2(size)))
	var relief := sin(point.x * 0.33 + point.y * 0.19) * cos(point.y * 0.28)
	# Beyond the fixed falloff the interpolated elevation has zero weight.
	# Foothills use a height-dependent falloff and still need all four samples.
	if not foothills and (outside >= 4.5 or elevation_cells.is_empty()):
		return relief * smoothstep(1.0, 9.0, outside) * 0.62
	var sample := point.clamp(Vector2(0.5, 0.5), Vector2(size) - Vector2(0.5, 0.5)) - Vector2(0.5, 0.5)
	var origin := sample.floor()
	var phase := sample - origin
	var a := border_elevation(origin)
	var b := border_elevation(origin + Vector2.RIGHT)
	var c := border_elevation(origin + Vector2.DOWN)
	var d := border_elevation(origin + Vector2.ONE)
	var near := lerpf(a, b, phase.x)
	var far := lerpf(c, d, phase.x)
	var height := lerpf(near, far, phase.y)
	# Meet the higher lip at a step. Lowering the shared vertex exposes the panorama.
	if foothills:
		height = lerpf(maxf(maxf(a, b), maxf(c, d)), height, smoothstep(0.0, 3.0, outside))
	elif outside == 0.0:
		# Start the slope behind the exit, leaving the low path level up to its sides.
		if point.y == 0 or point.y == size.y:
			height = minf(a, b) if phase.x > 0.0 else a
		elif point.x == 0 or point.x == size.x:
			height = minf(a, c) if phase.y > 0.0 else a
	var falloff := maxf(4.5, height * 3.0) if foothills else 4.5
	return height * (1.0 - smoothstep(0.0, falloff, outside)) \
		+ relief * smoothstep(1.0, 9.0, outside) * 0.62


func has_panorama_foothills() -> bool:
	# A mountain silhouette leaves sky above its shoulders but runs off the
	# bottom of the map. Keep the empty summit corners and enclosed gaps open.
	if str(map.get("panorama_name", "")).is_empty() or elevation_cells.is_empty():
		return false
	if int(layers[0][0][0]) >= 48 or int(layers[0][0][-1]) >= 48:
		return false
	for id in layers[0][-1]:
		if int(id) < 48:
			return false
	return true


func facade_underlay(cell: Vector2i) -> int:
	# Raising a wall or gate can uncover an empty backing tile or half a
	# stair. Preserve any painted ground and fill only behind its gaps.
	var upright := Vector3i(cell.x, cell.y, 1)
	if not building_cells.has(cell) and not auto_stacks.has(upright):
		return base_id
	var backing := int(layers[0][cell.y][cell.x])
	var empty := true
	if backing >= 48:
		if rule_for(backing)["class"] != "ground":
			return base_id
		var image := assets.tile(backing)
		if image != null and image.detect_alpha() == Image.ALPHA_NONE:
			return base_id
		empty = image == null or not image.get_used_rect().has_area()
	var passage: Array = map["cells"]["passage_mask"]
	var front := cell + Vector2i.DOWN
	var samples: Array[Vector2i] = [front]
	if building_cells.has(cell):
		var part: Dictionary = building_cells[cell]
		var span: Dictionary = part["span"]
		if cell.y != span["front_row"] or part["key"].z == 0 or part["rule"]["projection"] != "building_wall":
			return base_id
		# A sign or statue can block the paving immediately in front.
		samples.append(front + Vector2i.LEFT)
		samples.append(front + Vector2i.RIGHT)
		samples.append(Vector2i(cell.x, int(span["back_row"]) - 1))
	else:
		var group: Dictionary = auto_stacks[upright]
		if not group["visible"]:
			return base_id
		if (int(passage[cell.y][cell.x]) & 15) == 0:
			samples.append(cell + Vector2i.UP)
		elif empty and cell.y == group["bottom"]:
			# A solid gatepost stands beside the path, not on its walkable cells.
			samples.assign([cell + Vector2i.LEFT, cell + Vector2i.RIGHT])
		else:
			return base_id
	for sample in samples:
		if not Rect2i(Vector2i.ZERO, size).has_point(sample) or (int(passage[sample.y][sample.x]) & 15) != 0:
			continue
		for layer in range(layers.size()):
			var key := Vector3i(sample.x, sample.y, layer)
			var id := tile_at(key)
			if id < 48 or (id < XP.TILESET_START and id % 48 != 0) or auto_stacks.has(key) or building_part(key):
				continue
			var rule := rule_for(id)
			if rule["class"] != "ground" or rule.get("projection", "") not in ["", "overlay"]:
				continue
			var image := assets.tile(id)
			if image != null and image.detect_alpha() == Image.ALPHA_NONE:
				return id
	return base_id


func extension_height(point: Vector2, heights: Dictionary[Vector2, float]) -> float:
	if not heights.has(point):
		heights[point] = edge_height(point)
	return heights[point]


func build_ground_extension() -> bool:
	if bool(layout.get("sky_void", false)) or bool(rules.get("sky_void", false)) or int(layout.get("edge_padding", 20)) == 0:
		return false
	var padding := clampi(int(layout.get("edge_padding", 20)), 18, 28)
	foothills = has_panorama_foothills()
	var extension := panorama_ground if foothills else ground
	var details: Array = rules.get("edge_details", [])
	var grass_ids := PackedInt32Array(rules.get("south_grass_ids", []))
	var grass := not grass_ids.is_empty()
	var south_id := base_id
	var scatter := RandomNumberGenerator.new()
	scatter.seed = int(map["map_id"])
	var base := tile_region(base_id)
	var bounds := Rect2i(Vector2i.ZERO, size)
	var open_water_ids := {}
	var roads := {}
	var repeat_tiles := {}
	var strip_layers := {}
	for coord in rules.get("edge_repeat", []):
		repeat_tiles[XP.tile_id(coord)] = true
	var side_fills := {}
	for id: int in assets.tile_info:
		if id >= 48 and id < XP.TILESET_START:
			var rule := rule_for(id)
			if rule["class"] == "water" and not is_waterfall(id, rule):
				open_water_ids[id] = true
	var wet_edges := {}
	var outlets: Array = layout.get("water_outlets", [])
	var side_names := ["east", "south", "west", "north"]
	for index in range(SIDES.size()):
		var side: Vector2i = SIDES[index]
		var count := size.y if side.x else size.x
		index_border_bridges(side, open_water_ids)
		var counts := {}
		for along in range(count):
			var cell := Vector2i(size.x - 1 if side.x > 0 else 0, along) if side.x \
				else Vector2i(along, size.y - 1 if side.y > 0 else 0)
			var id := tile_at(Vector3i(cell.x, cell.y, 0))
			if id >= XP.TILESET_START and id != base_id and rule_for(id)["class"] == "ground":
				counts[id] = int(counts.get(id, 0)) + 1
				if counts[id] * 2 > count and not side_fills.has(side):
					var image := assets.tile(id)
					if image != null and image.detect_alpha() == Image.ALPHA_NONE:
						side_fills[side] = tile_region(id)
						if side == Vector2i.DOWN:
							south_id = id
			var road := border_road(cell)
			# Ordinary XP tiles have no autotile shape. Only continue declared
			# paving and banks that repeat inland on the same layer.
			if not repeat_tiles.is_empty() and not road:
				for layer in range(layers.size() - 1, -1, -1):
					var key := Vector3i(cell.x, cell.y, layer)
					var tile := tile_at(key)
					if repeat_tiles.has(tile) and tile_at(key - Vector3i(side.x, side.y, 0)) == tile:
						roads[cell + side] = tile
						strip_layers[cell + side] = layer
						break
			# A road following the map boundary should not become parallel stripes.
			if road and border_continues(road, side) \
					and floori(border_road(cell - side) / 48.0) == floori(road / 48.0):
				roads[cell + side] = road
		if side_names[index] in outlets or edge_has_open_water(side, open_water_ids):
			wet_edges[side] = side_names[index] in outlets
	# Check the actual fill, since the same sheet can extend grass, paving or sand.
	if grass and south_id not in grass_ids:
		details = []
	var grass_cells := {}
	# Adjacent quads share corners. Keep the original double precision until
	# the height offset is applied, then let Vector3 round as before.
	var heights: Dictionary[Vector2, float] = {}
	for y in range(-padding, size.y + padding):
		for x in range(-padding, size.x + padding):
			var cell := Vector2i(x, y)
			if bounds.has_point(cell):
				if base.has_area():
					var lift := foundation_height(cell)
					var floor_id := facade_underlay(cell)
					var underlay := base if floor_id == base_id else tile_region(floor_id)
					ground.quad(Vector3(x, lift - 0.012, y), Vector3.RIGHT, Vector3.BACK, underlay)
				continue
			var border := cell.clamp(Vector2i.ZERO, size - Vector2i.ONE)
			if foothills and (y < 0 or int(layers[0][border.y][border.x]) < 48):
				continue
			var difference := cell - border
			var edge := Vector2i(signi(difference.x), signi(difference.y))
			var distance := maxi(absi(difference.x), absi(difference.y))
			var fill: Rect2 = side_fills.get(Vector2i(0, edge.y), side_fills.get(edge, base))
			var region := fill
			var wet_layer := extension_water_layer(cell, wet_edges, open_water_ids)
			if wet_layer >= 0:
				var source: Vector3i = bridge_water.get(border, Vector3i(border.x, border.y, wet_layer))
				var id := tile_at(source)
				if bridge_water.has(border) and first_deck_layer.has(border):
					for layer in range(1, layers.size()):
						var key := Vector3i(border.x, border.y, layer)
						if bridge_decks.has(key):
							place_bridge(tile_at(key), key, difference)
				var shore := 0
				for side in range(SIDES.size()):
					if extension_water_layer(cell + SIDES[side], wet_edges, open_water_ids) < 0:
						shore |= 1 << side
				water_tile(id, Vector3i(x, y, wet_layer), rule_for(id), edge, distance == 1, shore)
				if base.has_area():
					var substrate := water_level(border, false) - 0.018
					ground.quad(Vector3(x, substrate, y), Vector3.RIGHT, Vector3.BACK, base)
					for side in range(SIDES.size()):
						if shore & (1 << side) and not bounds.has_point(cell + SIDES[side]):
							var first: Vector2 = Vector2(cell) + EDGE_CORNERS[side]
							var last: Vector2 = first + EDGE_RUNS[side]
							var wet := Vector2.ONE * substrate
							var dry := Vector2(edge_height(first), edge_height(last)) - Vector2.ONE * 0.012
							close_height_gap(first, last, wet, dry, base, 0.0001)
							close_height_gap(last, first, Vector2(dry.y, dry.x), wet, base, 0.0001)
			elif region.has_area():
				var outlet := border + edge
				var id := int(roads.get(outlet, tile_at(Vector3i(border.x, border.y, 0))))
				if strip_layers.has(outlet):
					region = tile_region(id)
				elif id >= 48 and id < XP.TILESET_START and rule_for(id)["class"] == "ground" and (roads.has(outlet) or distance <= 2):
					var mirrored := mirrored_border_tile(id, Vector2i(absi(difference.x) % 2, absi(difference.y) % 2))
					if mirrored.has_area():
						region = mirrored
				var point := Vector2(cell)
				var top := Vector3(x, -0.012 + extension_height(point, heights), y)
				var right := Vector3(x + 1, -0.012 + extension_height(point + Vector2.RIGHT, heights), y)
				var bottom := Vector3(x, -0.012 + extension_height(point + Vector2.DOWN, heights), y + 1)
				var far := Vector3(x + 1, -0.012 + extension_height(point + Vector2.ONE, heights), y + 1)
				var tone := Color.WHITE.lerp(Color("#a9b59e"), smoothstep(0, 13, Vector2(difference).length()) * 0.8)
				var density := 0.16 * (1.0 - smoothstep(3.0, 10.0, distance)) if grass else 0.16
				var scatter_here := (edge.y > 0 and not roads.has(outlet)) if grass else distance > 1
				if not details.is_empty() and region == fill and scatter_here and scatter.randf() < density \
						and absf(top.y - far.y) < 0.8 and absf(right.y - bottom.y) < 0.8:
					var choice := scatter.randi_range(0, details.size() - 1)
					if grass:
						# Keep clusters, but vary the plants touching in this and the previous row.
						var above := cell + Vector2i.UP
						var nearby := [grass_cells.get(cell + Vector2i.LEFT), grass_cells.get(above),
							grass_cells.get(above + Vector2i.LEFT), grass_cells.get(above + Vector2i.RIGHT)]
						for attempt in range(details.size() - 1):
							if choice not in nearby:
								break
							choice = (choice + 1) % details.size()
						grass_cells[cell] = choice
					id = XP.tile_id(details[choice])
					var detail := tile_region(id)
					if detail.has_area():
						region = detail
				var lift := 0.0
				if strip_layers.has(outlet) or (region != fill and assets.tile(id).detect_alpha() != Image.ALPHA_NONE):
					extension.quad(top, right - top, bottom - top, fill, tone, Rect2(), Vector3.ZERO,
						far.y - bottom.y - right.y + top.y)
					# Match the source layer above the recessed ground to avoid a seam across a channel.
					lift = 0.012 + int(strip_layers[outlet]) * LAYER_GAP if strip_layers.has(outlet) else LAYER_GAP
				extension.quad(top + Vector3.UP * lift, right - top, bottom - top, region, tone, Rect2(), Vector3.ZERO,
					far.y - bottom.y - right.y + top.y)
				if distance == 1 and not foothills and not elevation_cells.is_empty() and edge.length_squared() == 1:
					join_ground_extension(border, edge, fill)
	build_border_canopies()
	return base.has_area()


func join_ground_extension(border: Vector2i, edge: Vector2i, fill: Rect2) -> void:
	# The outer ground shares smoothed vertices. The map ends in level steps,
	# even where the two ends of the same extension tile straddle that level.
	var side := SIDES.find(edge)
	var a: Vector2 = Vector2(border) + EDGE_CORNERS[side]
	var b: Vector2 = a + EDGE_RUNS[side]
	var level := edge_levels(border + edge, border, {}, a, b)
	var outer := Vector2(edge_height(a), edge_height(b))
	if (outer - level).abs().length_squared() < 0.000001:
		return
	outer -= Vector2.ONE * 0.012
	close_height_gap(a, b, level, outer, fill, 0.00001)
	close_height_gap(b, a, Vector2(outer.y, outer.x), Vector2(level.y, level.x), fill, 0.00001)


func border_continues(id: int, side: Vector2i) -> bool:
	# XP shapes with a painted end cap must stop, even if the next cell inland
	# uses the same sheet. Repeating the cap creates disconnected stepping stones.
	# XP.PARTS indexes a six-column sheet of half-tiles, starting at one.
	var parts: Array = XP.PARTS[id % 48]
	var first := int(parts[0]) - 1
	var last := int(parts[3]) - 1
	match side:
		Vector2i.LEFT: return first % 6 != 0
		Vector2i.UP: return first < 12 or first >= 18
		Vector2i.RIGHT: return last < 12 or last % 6 != 5
		Vector2i.DOWN: return last < 42
	return true


func index_border_bridges(side: Vector2i, water_ids: Dictionary) -> void:
	# The deck can replace the water underneath it in XP. A continuous
	# upper-layer span must have water on both sides, including its rails.
	var along := Vector2i(absi(side.y), absi(side.x))
	var bounds := Rect2i(Vector2i.ZERO, size)
	for start: Vector2i in first_deck_layer:
		if bounds.has_point(start + side) or first_deck_layer.has(start - along):
			continue
		var end := start
		while first_deck_layer.get(end, 0) > 0:
			end += along
		var left := start - along
		if end == start or not bounds.has_point(left) or not bounds.has_point(end):
			continue
		for layer in range(layers.size() - 1, -1, -1):
			var a := Vector3i(left.x, left.y, layer)
			var b := Vector3i(end.x, end.y, layer)
			if not water_ids.has(tile_at(a)) or not water_ids.has(tile_at(b)):
				continue
			bridge_water[left] = a
			bridge_water[end] = b
			var cell := start
			while cell != end:
				bridge_water[cell] = a
				cell += along
			break


func extension_water_layer(cell: Vector2i, wet_edges: Dictionary, water_ids: Dictionary) -> int:
	var border := cell.clamp(Vector2i.ZERO, size - Vector2i.ONE)
	if bridge_water.has(border):
		return bridge_water[border].z
	var direction := cell - border
	if (direction.x != 0 and not wet_edges.has(Vector2i(signi(direction.x), 0))) \
			or (direction.y != 0 and not wet_edges.has(Vector2i(0, signi(direction.y)))):
		return -1
	for layer in range(layers.size() - 1, -1, -1):
		var id := tile_at(Vector3i(border.x, border.y, layer))
		if not water_ids.has(id):
			continue
		# One open river does not turn every closed pond along that edge into an outlet.
		var horizontal := Vector2i(signi(direction.x), 0)
		var vertical := Vector2i(0, signi(direction.y))
		if direction.x and not wet_edges[horizontal] and not border_continues(id, horizontal):
			continue
		if direction.y and not wet_edges[vertical] and not border_continues(id, vertical):
			continue
		return layer
	return -1


func edge_has_open_water(side: Vector2i, water_ids: Dictionary) -> bool:
	var count := size.y if side.x != 0 else size.x
	var origin := (size - Vector2i.ONE) * Vector2i(maxi(side.x, 0), maxi(side.y, 0))
	var tangent := Vector2i(absi(side.y), absi(side.x))
	var wet_count := 0
	var consecutive := 0
	var open_run := 0
	for index in range(count):
		var cell := origin + tangent * index
		var wet := false
		for layer: Array in layers:
			var id := int(layer[cell.y][cell.x])
			if water_ids.has(id):
				wet = true
				open_run = open_run + 1 if border_continues(id, side) else 0
				break
		if wet:
			wet_count += 1
			consecutive += 1
			# A narrow stream can consist of just two banks and one center tile.
			if consecutive >= 6 or open_run >= 3:
				return true
		else:
			consecutive = 0
			open_run = 0
	return wet_count * 10 >= count * 3


func border_road(cell: Vector2i) -> int:
	# Some exits carry the paving on layer two, over the local grass or embankment.
	for layer in range(layers.size() - 1, -1, -1):
		var id := int(layers[layer][cell.y][cell.x])
		if id >= 48 and id < XP.TILESET_START and rule_for(id)["class"] == "ground":
			var name := str(assets.tile_info[id].get("image_name", "")).to_lower()
			if rule_for(id).get("edge_path", Spatial.has_word(name, ["road", "g_ground", "道路"])):
				return id
	return 0


func build_border_canopies() -> void:
	if bool(rules.get("sky_void", false)):
		return
	var templates: Array[Rect2i] = []
	var instances := {}
	var batch := solid if foothills else border_canopies
	for layer in range(layers.size()):
		for y in range(size.y):
			for x in range(size.x):
				var id := tile_at(Vector3i(x, y, layer))
				if id < XP.TILESET_START:
					continue
				var rule := rule_for(id)
				if foothills and not rule.get("complete_stamp", false):
					continue
				if rule.get("wind", 0.0) > 0.02 and rule.get("projection") == "stack" and rule.has("atlas_rect"):
					var stamp := stamp_key(Vector3i(x, y, layer), id, rule)
					if not instances.has(stamp):
						instances[stamp] = true
						templates.append(rule["atlas_rect"])
	var rng := RandomNumberGenerator.new()
	rng.seed = int(map["map_id"]) * 941
	# Isolated green tiles can be opaque fragments from the middle of a crown.
	if templates.is_empty():
		return
	for side: Vector2i in [Vector2i.RIGHT, Vector2i.LEFT, Vector2i.UP]:
		if foothills and side == Vector2i.UP:
			continue
		var count := size.y if side.x else size.x
		for along in range(-3, count + 3, 3):
			var edge_along := clampi(along, 0, count - 1)
			var border := Vector2i(size.x - 1 if side.x > 0 else 0, edge_along) if side.x \
				else Vector2i(edge_along, size.y - 1 if side.y > 0 else 0)
			if border_has_water(border):
				continue
			var wooded := border_has_cover(border, side)
			if not wooded and side != Vector2i.UP and not foothills:
				continue
			for row in range(3):
				if not wooded and row == 0:
					continue
				var outward := Vector2(side) * (2.2 + row * 3.15 + rng.randf_range(0, 1.65))
				var tangent := Vector2(side.y, -side.x) * rng.randf_range(-1.45, 1.45)
				var point := Vector2(border) + Vector2(0.5, 0.5) + outward + tangent
				# Give each generated corner tree to the first of its two borders.
				if point.y >= size.y or (side.y != 0 and (point.x < 0.0 or point.x >= size.x)):
					continue
				var root := Vector2i(point.floor()).clamp(Vector2i.ZERO, size - Vector2i.ONE)
				if foothills and (point.y < 0.0 or int(layers[0][root.y][root.x]) < 48 or row != 1):
					continue
				if bridge_water.has(root) or border_has_water(root) or border_road(root) != 0:
					continue
				var tone := Color("#c2ceba").lerp(Color("#7e9b88"), row / 2.0)
				var area := templates[rng.randi_range(0, templates.size() - 1)]
				var scale_factor := rng.randf_range(0.62, 0.93) * (1.0 + row * 0.13)
				var clearance := area.size.x * scale_factor * 0.5 + 0.20
				point += Vector2(side) * maxf(0.0, clearance - absf((point - Vector2(border)).dot(Vector2(side))) + 1.0)
				var left := point.x - area.size.x * scale_factor * 0.5
				var base_y := edge_height(point)
				if foothills and absf(base_y - edge_height(point + Vector2.DOWN * 0.5)) > 0.4:
					continue
				var profile := Vector3(base_y, area.size.y * scale_factor, 0.034)
				for y in range(area.size.y):
					for x in range(area.size.x):
						var region := tile_region(XP.tile_id([area.position.x + x, area.position.y + y]), true)
						if region.has_area():
							var top := Vector3(left + x * scale_factor, base_y + (area.size.y - y) * scale_factor, point.y)
							batch.quad(top, Vector3.RIGHT * scale_factor, Vector3.DOWN * scale_factor, region, tone, Rect2(), profile)


func border_has_water(cell: Vector2i) -> bool:
	for layer in layers:
		var id := int(layer[cell.y][cell.x])
		if id >= 48 and rule_for(id)["class"] == "water":
			return true
	return false


func border_has_cover(border: Vector2i, side: Vector2i) -> bool:
	for step in range(7):
		for lateral in range(-2, 3):
			var cell := border - side * step + Vector2i(side.y, -side.x) * lateral
			if not Rect2i(Vector2i.ZERO, size).has_point(cell):
				continue
			for layer in layers:
				var id := int(layer[cell.y][cell.x])
				if id < 48:
					continue
				var rule := rule_for(id)
				if rule.get("projection") == "stack" and rule.get("wind", 0.0) > 0.02:
					return true
	return false


func mirrored_border_tile(id: int, axes: Vector2i) -> Rect2:
	if axes == Vector2i.ZERO:
		return tile_region(id)
	var key := "extension/%d/%s" % [id, axes]
	if atlas.regions.has(key):
		return atlas.regions[key]
	var source := assets.tile(id)
	if source == null:
		return Rect2()
	var image := source.duplicate() as Image
	if axes.x:
		image.flip_x()
	if axes.y:
		image.flip_y()
	return atlas.insert(key, image)


func extension_water_texture(image: Image, edge: Vector2i, fill: Image, shore: int, phase: int) -> Image:
	var result := fill.duplicate() as Image
	for y in range(XP.TILE):
		for x in range(XP.TILE):
			var pixel := fill.get_pixel(x, y)
			if image != null:
				var sx := x if edge.x == 0 else XP.TILE - 1 - x
				var sy := y if edge.y == 0 else XP.TILE - 1 - y
				var depth := maxi(x if edge.x > 0 else (31 - x if edge.x < 0 else 0),
					y if edge.y > 0 else (31 - y if edge.y < 0 else 0))
				pixel = image.get_pixel(sx, sy).lerp(pixel, smoothstep(0, 12, depth))
			for side in range(SIDES.size()):
				if not shore & (1 << side):
					continue
				var distances := [XP.TILE - x - 0.5, XP.TILE - y - 0.5, x + 0.5, y + 0.5]
				var run := float(y if side % 2 == 0 else x) + phase * XP.TILE
				var lip := 5.0 + 2.5 * sin(run * TAU / 128.0) + 1.5 * sin(run * TAU / 32.0)
				pixel.a *= smoothstep(lip - 1.0, lip + 1.0, distances[side])
			result.set_pixel(x, y, pixel)
	return result


func place_tile(id: int, key: Vector3i) -> void:
	if key.z == 0 and (masonry.heights.has(Vector2i(key.x, key.y)) or masonry.aprons.has(Vector2i(key.x, key.y))):
		return
	if id < 48 or authored_tiles.has(key) or furniture_tiles.has(key) or terrain_tiles.has(key):
		return
	var rule := rule_for(id)
	var mode: String = rule.get("projection", "")
	if mode == "void":
		return
	var cell := Vector2i(key.x, key.y)
	if cave_rim_surfaces.has(cell) and (key.z == 0 or is_cave_rim_course(id)):
		return
	if shaft_course(id, key, rule):
		var region := tile_region(id)
		if region.has_area():
			var top := Vector3(key.x, 0.01, key.y)
			ground.quad(top, Vector3.RIGHT, Vector3.BACK, region)
			surfaces[key] = {"top": top, "across": Vector3.RIGHT, "down": Vector3.BACK}
		return
	if bridge_arches.has(key):
		var arch: Dictionary = bridge_arches[key]
		var deck: Vector2i = arch["deck"]
		var rebuilt := arch_parapets.has(deck + Vector2i.UP * 2)
		var region := tile_region(id, false, true)
		if rebuilt and arch_approaches.has(deck):
			# Approach faces use the masonry below the painted diagonal railing.
			region = Rect2(tile_region(XP.tile_id([0, 50]), false, true).position + Vector2(19, 22), Vector2(12, 9))
		if region.has_area():
			var edge := arch_deck_edge(deck)
			var top := Vector3(key.x, edge.x - int(arch["course"]) * CLIFF_STEP, deck.y + 1.0)
			var across := Vector3(1.0, edge.y - edge.x, 0)
			solid.quad(top, across, Vector3.DOWN * CLIFF_STEP, region)
			surfaces[key] = {"top": top, "across": across, "down": Vector3.DOWN * CLIFF_STEP}
		if arch_approaches.has(cell) and arch["course"] == 0:
			var deck_region := arch_paving() if rebuilt else tile_region(tile_at(Vector3i(deck.x, deck.y, key.z)), false, true)
			arch_approach_quad(solid, key, deck_region, 0.0)
		return
	if mode == "arch_parapet" and arch_parapets.has(cell):
		return
	if mode == "arch_trim" and (arch_approaches.has(cell) or arch_approaches.has(cell + Vector2i.UP)):
		return
	if mode == "arch_rail" and deck_heights.has(cell):
		if arch_parapets.has(cell + Vector2i.UP * 2):
			return
		var edge := arch_approaches.get(cell, Vector2.ONE * float(deck_heights[cell])) as Vector2
		var top := Vector3(key.x, edge.x + 0.61, key.y + 1.0)
		var across := Vector3(1, edge.y - edge.x, 0)
		var down := Vector3.DOWN * 0.61
		solid.quad(top, across, down, tile_region(id, true))
		surfaces[key] = {"top": top, "across": across, "down": down}
		return
	if key.z < layers.size() and cutout.has(cell) and is_cave_style():
		return
	if mode in ["cliff", "cliff_face"] and cliff_cells.has(cell):
		place_cliff(id, key, cliff_cells[cell])
		return
	if stair_cells.has(cell):
		var stair: Dictionary = stair_cells[cell]
		if stair.has("key"):
			if key == stair["key"]:
				place_stairs(key)
			if key.z <= stair["key"].z:
				return
		elif mode == "stairs":
			place_stairs(key)
			return
		if mode in ["facade", "cliff_face"] or (mode == "building_wall" and rule.has("height")):
			return
	if escarpment_part(key, rule):
		place_escarpment_tile(id, key)
		return
	if mode == "awning":
		place_awning(id, key, rule)
		return
	if mode == "ladder":
		if ladder_columns.has(key):
			place_ladder(id, key, ladder_columns[key])
		return
	if mode == "planter" or rule.get("extrude_down", false):
		if planter_tiles.get(cell) == key:
			place_planter(id, key, rule)
		# Suspended edges keep all original ground layers, even where
		# two different grass corners overlap in one cell.
		if mode == "planter":
			return
	if mode == "wall_mount":
		if not place_wall_mount(id, key, rule):
			upright_tile(id, key, rule)
		return
	if mode == "low_box":
		stack_tile(id, key, rule)
		return
	if (mode in Spatial.BUILDING_MODES or mode in ["facade", "fixture"]) and facade_tile(id, key):
		return
	var building: Dictionary = building_cells.get(Vector2i(key.x, key.y), {})
	if mode in Spatial.BUILDING_MODES and not building.is_empty() and key.z < building["key"].z:
		return
	if attaches_to_building(key, rule):
		place_building_tile(id, key, rule)
		return
	var table: Dictionary = tabletop_cells.get(cell, {})
	if mode == "counter":
		place_counter(id, key, rule, table)
		return
	if counter_painted_back(cell):
		table = {}
	if mode == "seat":
		place_seat(id, key, rule)
		return
	if mode == "coffee_table":
		place_coffee_table(id, key, rule)
		return
	if not table.is_empty() and key.z >= int(table["layer"]) and mode not in ["stack", "furniture", "low_box", "tabletop"] \
			and rule["class"] in ["prop", "panel", "billboard"] \
			and mode != "table_skirt":
		var object_rule := rule.merged({"scale": 0.63}, false)
		upright_tile(id, key, object_rule)
		return
	if not table.is_empty() and key.z >= int(table["layer"]) and mode not in ["stack", "furniture", "low_box"]:
		if not table.get("model", false):
			place_tabletop_tile(id, key, rule, table)
		return
	var position_2d := Vector2(key.x + 0.5, key.y + 0.5)
	var y := key.z * LAYER_GAP
	var kind: String = rule["class"]
	if bridge_decks.has(key):
		place_bridge(id, key)
		return
	if mode == "deck":
		if key.z >= layers.size():
			var region := tile_region(id, false, true)
			if region.has_area():
				solid.quad(Vector3(key.x, event_deck_height(cell), key.y), Vector3.RIGHT, Vector3.BACK, region)
		return
	if mode == "boundary":
		var sample := tile_region(XP.tile_id(rule["side_tile"]), true)
		var bottom := ground_height(position_2d)
		box(solid, Vector3(key.x + 0.31, bottom, key.y), Vector3(0.38, float(rule["height"]), 1.0), sample, Color.WHITE)
		return
	if auto_stacks.has(key):
		if auto_stacks[key]["visible"]:
			auto_stack_tile(id, key, rule, auto_stacks[key])
		return
	if mode == "fixture":
		if not place_fixture(id, key, rule):
			upright_tile(id, key, rule)
		return
	if mode in ["terrain", "sill", "tabletop"] or upper_floor_tiles.has(key):
		kind = "ground"
	if key.z == 0 and id >= XP.TILESET_START and not rules_by_id.has(id) and int(assets.tile_info[id]["priority"]) == 0:
		kind = "ground"
	if key.z < layers.size() and kind in ["ground", "baked_shadow"] and edge_escarpment(cell).has("slope_z0"):
		return
	match kind:
		"water":
			water_tile(id, key, rule)
		"baked_shadow":
			var region := tile_region(id)
			if region.has_area():
				var shadow_y := float(elevation_cells.get(cell, 0.0)) + y + 0.001
				if stair_cells.has(cell):
					shadow_y = float(stair_cells[cell]["levels"].z) + y + 0.001
				var position_3d := Vector3(key.x, shadow_y, key.y)
				var neutral_id := XP.tile_id(rule["neutral_tile"]) if rule.has("neutral_tile") else base_id
				var neutral := tile_region(neutral_id)
				if not neutral.has_area():
					neutral = tile_region(base_id)
				if mode == "overlay" or not neutral.has_area():
					shadow_overlay.quad(position_3d, Vector3.RIGHT, Vector3.BACK, region)
				else:
					shadows.quad(position_3d, Vector3.RIGHT, Vector3.BACK, region, Color.WHITE, neutral)
		"ground":
			if layout["space"] == "interior" and key.z == 0 and not diorama_floor.has(Vector2i(key.x, key.y)):
				return
			var region := tile_region(id, rule.get("clean_shadow", false))
			if rule.has("soft_edge"):
				region = soft_ground_region(id, key, rule)
			if region.has_area():
				if arch_approaches.has(cell):
					arch_approach_quad(ground, key, region, y)
					return
				var lift := float(elevation_cells.get(cell, 0.0))
				if key.z > 0:
					lift = ground_height(position_2d)
				if stair_cells.has(cell):
					lift = stair_cells[cell]["levels"].z
				if terrace_corners.has(cell):
					cave_floor_quad(ground, cell, lift, region, Color.WHITE, y)
				elif rules.get("continuous_cave_walls", false):
					cave_floor_quad(ground, cell, y + lift, region, Color.WHITE, y + 0.012)
				else:
					ground.quad(Vector3(key.x, y + lift, key.y), Vector3.RIGHT, Vector3.BACK, region)
					if rule.has("border_center") and key.z < layers.size():
						extend_overlay(cell, key.z, y + lift, rule["border_center"])
		_:
			if mode in ["stack", "furniture"] and rule.has("atlas_rect"):
				stack_tile(id, key, rule)
			elif mode == "rail":
				rail_tile(id, key, rule)
			else:
				upright_tile(id, key, rule)


func clipped_overlay_layer(cell: Vector2i, side: Vector2i, center: Array) -> int:
	# A few opaque pixels on a scalloped rim do not mean it was cut off.
	var mid := (Vector2i.ONE + side) * (XP.TILE / 2)
	mid = mid.clampi(0, XP.TILE - 1)
	var offset := Vector2i(side.y, side.x) * (XP.TILE / 4)
	# One continuous outline can cross several XP layers.
	for layer in range(layers.size() - 1, -1, -1):
		var id := tile_at(Vector3i(cell.x, cell.y, layer))
		if not rules_by_id.has(id) or rules_by_id[id].get("border_center") != center:
			continue
		var image := assets.tile(id)
		if image != null and image.get_pixelv(mid - offset).a >= 0.5 and image.get_pixelv(mid + offset).a >= 0.5:
			return layer
	return -1


func extend_overlay(cell: Vector2i, layer: int, height: float, center: Array) -> void:
	# Continue cropped decorations outside the map with the outer ring
	# of a 3x3 stamp. Leave the source cells and their layer order intact.
	var bounds := Rect2i(Vector2i.ZERO, size)
	var corner := Vector2i.ZERO
	for side: Vector2i in SIDES:
		if bounds.has_point(cell + side) or clipped_overlay_layer(cell, side, center) != layer:
			continue
		corner += side
		var tangent := Vector2i(side.y, side.x)
		var image := assets.tile(tile_at(Vector3i(cell.x, cell.y, layer)))
		var end := Vector2i.ZERO
		for delta: Vector2i in [-tangent, tangent]:
			var neighbor := cell + delta
			if not bounds.has_point(neighbor):
				continue
			var adjacent := clipped_overlay_layer(neighbor, side, center)
			# A transparent corner within the same layer separates lobes.
			# Across layers the lower layer can continue under that corner.
			var tip := (side + delta + Vector2i.ONE) * (XP.TILE / 2)
			if adjacent < 0 or (adjacent == layer and image.get_pixelv(tip.clampi(0, XP.TILE - 1)).a < 0.5):
				end += delta
		overlay_border_tile(cell + side, height, XP.grid(center) + side + end)
		if not bounds.has_point(cell - tangent) or clipped_overlay_layer(cell - tangent, side, center) < 0:
			extend_overlay_run(cell, side, height - layer * LAYER_GAP, center)
	if corner.x and corner.y:
		overlay_border_tile(cell + corner, height, XP.grid(center) + corner)


func extend_overlay_run(first: Vector2i, side: Vector2i, base: float, center: Array) -> void:
	# Tuck a rounded section behind a long edge. A full three-tile stamp
	# needs two clear tiles at either end to keep the corners distinct.
	var tangent := Vector2i(side.y, side.x)
	var bounds := Rect2i(Vector2i.ZERO, size)
	var length := 1
	while bounds.has_point(first + tangent * length) and clipped_overlay_layer(first + tangent * length, side, center) >= 0:
		length += 1
	if length < 7:
		return
	var middle := first + tangent * (length / 2)
	for delta: Vector2i in [-tangent, Vector2i.ZERO, tangent]:
		var source := XP.grid(center) + delta
		overlay_border_tile(middle + delta + side, base - LAYER_GAP, source)
		overlay_border_tile(middle + delta + side * 2, base - LAYER_GAP, source + side)


func overlay_border_tile(cell: Vector2i, height: float, coord: Vector2i) -> void:
	var region := tile_region(XP.tile_id([coord.x, coord.y]))
	if region.has_area():
		panorama_ground.quad(Vector3(cell.x, height, cell.y), Vector3.RIGHT, Vector3.BACK, region)


func shaft_course(id: int, key: Vector3i, rule: Dictionary) -> bool:
	if key.z != 0 or size.y < maxi(64, size.x * 4) or rule.get("projection") != "facade":
		return false
	# A scrolling shaft paints the same masonry course for the whole length.
	# Preserve its depth-axis repetition instead of stacking the entire map into one wall.
	for offset in [-3, -2, -1, 1, 2, 3]:
		if tile_at(Vector3i(key.x, clampi(key.y + offset, 0, size.y - 1), 0)) != id:
			return false
	return true


func is_cave_rim_course(id: int) -> bool:
	if id < XP.TILESET_START or rule_for(id).get("projection") != "overlay":
		return false
	var art := XP.atlas_coord(id)
	return art.y in [4, 5] or art in [Vector2i(4, 8), Vector2i(3, 10)]


func clear_cave_void_pixels(image: Image, rim: Image = null) -> void:
	# XP can paint the backdrop over an empty base layer. Sample the
	# uppermost painted tile, as the floor and cliff outlines both use it.
	var source: Image
	for layer in range(layers.size() - 1, -1, -1):
		var id := tile_at(Vector3i(0, 0, layer))
		if id < 48:
			continue
		if rule_for(id).get("projection") == "void":
			source = assets.tile(id)
		break
	if source == null:
		return
	var void_color := source.get_pixel(16, 16)
	# The outline includes a dithered halo intended for XP's solid backdrop.
	var threshold := void_color.v + 0.38
	var floor_tile := assets.tile(base_id)
	if floor_tile != null and rim != null:
		threshold = minf(threshold, floor_tile.get_pixel(16, 16).v * 0.72)
	for y in range(XP.TILE):
		for x in range(XP.TILE):
			var pixel := image.get_pixel(x, y)
			if pixel.is_equal_approx(void_color) or (rim != null and rim.get_pixel(x, y).a > 0.9 and pixel.v < threshold):
				image.set_pixel(x, y, Color.TRANSPARENT)


func cave_rim_region(cell: Vector2i) -> Rect2:
	var rim_id := 0
	var ids: Array[int] = []
	for layer in range(layers.size()):
		var id := tile_at(Vector3i(cell.x, cell.y, layer))
		if id < 48:
			continue
		# Merge stone underlays with the outline so upper courses cannot
		# repaint an already clipped corner with a square of ground.
		if is_cave_rim_course(id):
			var art := XP.atlas_coord(id)
			if (art.x <= 4 and art.y <= 5) or art == Vector2i(3, 10):
				rim_id = id
			ids.append(id)
		elif layer == 0:
			ids.append(id)
	if rim_id == 0 or rule_for(ids[0])["class"] not in ["ground", "baked_shadow"]:
		return Rect2()
	var token := "cave rim/%s" % str(ids)
	if atlas.regions.has(token):
		return atlas.regions[token]
	var image: Image
	for id in ids:
		var source := assets.tile(id)
		if source == null:
			continue
		if image == null:
			image = source.duplicate()
		else:
			image.blend_rect(source, Rect2i(0, 0, XP.TILE, XP.TILE), Vector2i.ZERO)
	if image == null:
		return Rect2()
	clear_cave_void_pixels(image, assets.tile(rim_id))
	return atlas.insert(token, image)


func place_bridge(id: int, key: Vector3i, offset := Vector2i.ZERO) -> void:
	var cell := Vector2i(key.x, key.y)
	var rebuilt: bool = rule_for(id).get("projection") == "arch_deck" and (
		arch_parapets.has(cell + Vector2i.UP) or arch_parapets.has(cell + Vector2i.UP * 2))
	var region := arch_paving() if rebuilt else tile_region(id, false, true)
	if not region.has_area():
		return
	var level: float = bridge_decks[key]
	var top := Vector3(key.x + offset.x, level + key.z * LAYER_GAP, key.y + offset.y)
	if arch_approaches.has(cell):
		arch_approach_quad(solid, key, region, key.z * LAYER_GAP)
	else:
		solid.quad(top, Vector3.RIGHT, Vector3.BACK, region)
	if key.z != int(first_deck_layer[cell]):
		return
	if rebuilt:
		var sloped := arch_deck_edge(cell)
		if arch_parapets.has(cell + Vector2i.UP):
			var lip := Vector3(key.x, sloped.x + key.z * LAYER_GAP, key.y - ARCH_NORTH_LIP_DEPTH)
			solid.quad(lip, Vector3(1.0, sloped.y - sloped.x, 0), Vector3.BACK * ARCH_NORTH_LIP_DEPTH, region)
			place_arch_parapet(cell.x, lip.z, sloped)
			var bank := cell + Vector2i.LEFT
			if XP.atlas_coord(id).x == 0 and arch_approaches.has(bank):
				var bank_edge: Vector2 = arch_approaches[bank]
				solid.quad(Vector3(bank.x, bank_edge.x + key.z * LAYER_GAP, lip.z),
					Vector3(1.0, bank_edge.y - bank_edge.x, 0), Vector3.BACK * ARCH_NORTH_LIP_DEPTH, region)
				place_arch_parapet(bank.x, lip.z, bank_edge)
		else:
			var frontage := float(key.y + 1)
			var depth := Vector2.ONE * frontage
			var fore := cell + Vector2i.DOWN
			if deck_heights.has(fore) and arch_approaches.has(fore):
				depth.x += 1.0 if arch_approaches.has(fore + Vector2i.LEFT) else 0.0
				depth.y += 1.0 if arch_approaches.has(fore + Vector2i.RIGHT) or XP.atlas_coord(id).x == 7 else 0.0
			place_arch_parapet(cell.x, depth.x, sloped, depth.y - depth.x)
			var bank := cell + Vector2i.LEFT
			if XP.atlas_coord(id).x == 0 and arch_approaches.has(bank):
				place_arch_parapet(bank.x, depth.x, arch_approaches[bank])
	var offsets := [Vector3.RIGHT + Vector3.BACK, Vector3.BACK, Vector3.ZERO, Vector3.RIGHT]
	var across := [Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT]
	if rebuilt:
		region = tile_region(XP.tile_id([1, 50]), false, true)
	var strip := Rect2(region.position + Vector2(0, 25), Vector2(32, 6))
	var arch_front := bridge_arches.has(key + Vector3i(0, 1, 0))
	for i in range(4):
		# The painted arch and rail share the deck's south edge.
		if i == 1 and arch_front:
			continue
		if bridge_water.has(cell) and not Rect2i(Vector2i.ZERO, size).has_point(cell + SIDES[i]):
			continue
		if not deck_heights.has(cell + SIDES[i]):
			if arch_approaches.has(cell):
				var edge: Vector2 = arch_approaches[cell]
				var start: Vector3 = top + offsets[i]
				start.y = lerpf(edge.x, edge.y, offsets[i].x) + key.z * LAYER_GAP
				solid.quad(start, across[i] + Vector3.UP * (edge.y - edge.x) * across[i].x, Vector3.DOWN * 0.12, strip)
				continue
			# The rail may occupy only part of the outer column. Fold its
			# painted edge down instead of extruding a detached, broken strip.
			if not bridge_water.is_empty() and SIDES[i].x != 0 and not rebuilt:
				var painted := assets.tile(id).get_used_rect()
				var rim := painted.end.x if i == 0 else painted.position.x
				if rim > 0 and rim < XP.TILE:
					var sample := Rect2(region.position + Vector2(rim - 4 if i == 0 else rim, 0), Vector2(4, XP.TILE))
					var rail := top + Vector3.RIGHT * (float(rim) / XP.TILE)
					solid.quad(rail, Vector3.DOWN * 0.12, Vector3.BACK, sample, Color("#a3927d"))
					continue
			solid.quad(top + offsets[i], across[i], Vector3.DOWN * 0.12, strip, Color("#a3927d"))


func arch_approach_quad(batch: Meshes.Batch, key: Vector3i, region: Rect2, offset: float) -> void:
	var edge: Vector2 = arch_approaches[Vector2i(key.x, key.y)]
	if region.has_area():
		batch.quad(Vector3(key.x, edge.x + offset, key.y), Vector3(1.0, edge.y - edge.x, 0), Vector3.BACK, region)


func arch_deck_edge(cell: Vector2i) -> Vector2:
	return arch_approaches.get(cell, Vector2.ONE * float(deck_heights[cell]))


func arch_paving() -> Rect2:
	return tile_region(XP.tile_id([3, 47]), false, true)


func place_arch_parapet(x: int, depth: float, edge: Vector2, depth_run := 0.0) -> void:
	var source := tile_region(XP.tile_id([3, 46]), true)
	var top := Vector3(x, edge.x + 0.46, depth)
	var across := Vector3(1.0, edge.y - edge.x, depth_run)
	# Unproject the straight source railing, then shear it by the deck's exact X slope.
	var rail := Rect2(source.position, Vector2(32, 16))
	solid.quad(top, across, Vector3.DOWN * 0.46, rail)
	solid.quad(top - Vector3.BACK * 0.04, across, Vector3.BACK * 0.08,
		Rect2(source.position, Vector2(32, 3)))


func place_fixture(id: int, key: Vector3i, _rule: Dictionary) -> bool:
	for offset in [Vector2i.ZERO, Vector2i.DOWN, Vector2i.UP, Vector2i.LEFT, Vector2i.RIGHT]:
		for layer in range(layers.size() - 1, -1, -1):
			var backing := Vector3i(key.x + offset.x, key.y + offset.y, layer)
			var group: Dictionary = auto_stacks.get(backing, {})
			if group.is_empty() or not group["facade"]:
				continue
			var front := float(group["bottom"]) + 0.79 + float(group["layer"]) * LAYER_GAP
			var base := ground_height(Vector2(group["center"], front))
			var step := 0.90 if layout["space"] == "interior" else 0.80
			var top := base + (int(group["bottom"]) - key.y + 1) * step
			face(id, key, Vector3(key.x, top, front + 0.016), Vector2(1, step))
			return true
	return false


func wall_support(cell: Vector2i, layer: int) -> Dictionary:
	var esc: Dictionary = escarpment_cells.get(cell, {})
	if not esc.is_empty():
		var span: Dictionary = esc["span"]
		if span.has("slope_z0"):
			var course := escarpment_course(span, cell.y)
			return {"front": span["front_z"], "back": span["slope_z0"], "base": span["base_y"],
				"top": span["top_y"], "step": course.y - course.w, "course_top": course.y,
				"course_z": course.x, "course_depth": course.z - course.x, "escarpment": true}
		var rows := maxi(1, int(span["front_row"]) - int(span["back_row"]) + 1)
		var step := maxf(0.12, float(span["top_y"]) - float(span["base_y"])) / rows
		var course_top := float(span["base_y"]) + (int(span["front_row"]) - cell.y + 1) * step
		return {"front": span["front_z"], "base": span["base_y"], "top": span["top_y"], "step": step,
			"course_top": course_top, "escarpment": true}
	var cliff: Dictionary = cliff_cells.get(cell, {})
	if not cliff.is_empty():
		var source := XP.rect(cliff["source"])
		var base := float(cliff.get("base", 0.0))
		var step := (float(cliff["height"]) - base) / source.size.y
		return {"front": cliff["front"], "base": base, "top": cliff["height"], "step": step,
			"course_top": float(cliff["height"]) - (cell.y - source.position.y) * step}
	var part: Dictionary = building_cells.get(cell, {})
	if not part.is_empty() and part["key"].z <= layer and part["rule"]["projection"] != "roof_slope":
		var span: Dictionary = part["span"]
		var edge: Vector3 = span["edge"]
		var step: float = span["step"]
		var course_top: float = float(span["base"]) + (int(span["front_row"]) - cell.y + 1) * step
		return {"front": span["front"], "base": span["base"], "top": edge.y, "step": step, "course_top": course_top,
			"cutaway": span.get("cutaway", false), "rows": span["wall"].size(), "front_row": span["front_row"]}
	var record: Dictionary = authored_facade_cells.get(cell, {})
	if not record.is_empty():
		var source := XP.rect(record["source"])
		var step := float(record["tile_height"])
		return {"front": float(record["front"]) + (layers.size() - 1) * LAYER_GAP, "base": 0.0,
			"top": source.size.y * step, "step": step, "course_top": (source.end.y - cell.y) * step}
	for backing_layer in range(layer, -1, -1):
		var group: Dictionary = auto_stacks.get(Vector3i(cell.x, cell.y, backing_layer), {})
		if group.is_empty() or not group["facade"] or key_is_roof(Vector3i(cell.x, cell.y, backing_layer)):
			continue
		var front := float(group["bottom"]) + 0.79 + float(group["layer"]) * LAYER_GAP
		var base := ground_height(Vector2(group["center"], front))
		return {"front": front, "base": base, "top": base + (group["bottom"] - group["top"] + 1) * 0.80,
			"step": 0.80, "course_top": base + (group["bottom"] - cell.y + 1) * 0.80}
	return {}


func key_is_roof(key: Vector3i) -> bool:
	var rule := rule_for(tile_at(key))
	return rule.get("projection") == "roof" or (rule["class"] == "mass" and "屋瓦" in str(rule.get("name", "")))


func place_wall_mount(id: int, key: Vector3i, rule: Dictionary) -> bool:
	var cell := Vector2i(key.x, key.y)
	for offset in [Vector2i.ZERO, Vector2i.UP]:
		var wall := wall_support(cell + offset, key.z)
		if wall.is_empty():
			continue
		if wall.get("cutaway", false):
			var full_step := INDOOR_WALL_FULL / maxi(1, int(wall["rows"]))
			wall["step"] = full_step
			wall["course_top"] = float(wall["base"]) + (int(wall["front_row"]) - key.y + 1) * full_step
		var slope := float(wall.get("course_depth", 0.0))
		var normal := Vector3(0.0, slope, float(wall["step"])).normalized()
		var top := Vector3(key.x, float(wall["course_top"]), float(wall.get("course_z", wall["front"]))) + normal * WALL_MOUNT_GAP
		var source := upright_image(id)
		if rule.has("depth") and source != null and source.get_used_rect().has_area():
			var bounds := source.get_used_rect()
			var depth := float(rule["depth"])
			var height := minf(float(rule.get("body_height", wall["step"])), bounds.size.y * float(wall["step"]) / XP.TILE)
			var bottom := top.y - bounds.end.y * float(wall["step"]) / XP.TILE
			box(volumes, Vector3(key.x + (bounds.position.x + 1) / 32.0, bottom, top.z - WALL_MOUNT_GAP),
				Vector3(maxf(1.0, bounds.size.x - 2.0) / 32.0, height, depth), Rect2(), Color(rule["color"]))
			top.z += depth
		face(id, key, top, Vector2(1.0, wall["step"]), Vector3.ZERO, slope)
		return true
	return false


func index_surface_details() -> void:
	var ladders := {}
	for layer in range(layers.size()):
		for y in range(size.y):
			for x in range(size.x):
				var key := Vector3i(x, y, layer)
				var id := tile_at(key)
				if id < XP.TILESET_START or authored_tiles.has(key):
					continue
				var rule := rule_for(id)
				var mode: String = rule.get("projection", "")
				if mode not in ["ladder", "planter"] and not rule.get("extrude_down", false):
					continue
				var source := upright_image(id)
				if source == null or not source.get_used_rect().has_area():
					continue
				var cell := Vector2i(x, y)
				if mode == "ladder":
					ladders[cell] = key
				elif mode == "planter" and covered_in_xp(key):
					# Raising an entirely hidden fragment exposes both its top
					# and a disconnected strip of masonry above the overlay.
					continue
				else:
					planter_tiles[cell] = key
	for cell: Vector2i in ladders:
		if ladders.has(cell + Vector2i.UP):
			continue
		var run: Array[Vector3i] = []
		var next := cell
		while ladders.has(next):
			run.append(ladders[next])
			next += Vector2i.DOWN
		index_ladder_run(run)


func index_ladder_run(run: Array[Vector3i]) -> void:
	var first: Vector3i = run.front()
	var last: Vector3i = run.back()
	var depth := last.y + 0.72
	var base := ground_height(Vector2(last.x + 0.5, depth))
	var wall := {}
	for index in range(run.size() - 1, -1, -1):
		var key := run[index]
		var cell := Vector2i(key.x, key.y)
		wall = wall_support(cell, key.z)
		if wall.is_empty():
			wall = wall_support(cell + Vector2i.UP, key.z)
		if not wall.is_empty():
			break
	if rules.get("continuous_cave_walls", false) and wall.get("escarpment", false):
		place_cave_ladder_run(run, wall)
		return
	var image_top := upright_image(tile_at(first)).get_used_rect().position.y / 32.0
	var image_bottom := run.size() - 1 + upright_image(tile_at(last)).get_used_rect().end.y / 32.0
	var step := 0.85
	var stride := 0.0
	if not wall.is_empty():
		depth = float(wall["front"]) + WALL_MOUNT_GAP
		if wall.get("escarpment", false):
			base = float(wall["base"])
		else:
			base = maxf(float(wall["base"]), ground_height(Vector2(last.x + 0.5, depth)))
		step = maxf(0.10, float(wall["top"]) - base) / (image_bottom - image_top)
		var back := float(wall.get("back", wall["front"])) + WALL_MOUNT_GAP
		stride = (depth - back) / (image_bottom - image_top)
		if float(wall["top"]) > base + 0.12:
			for key in run:
				ladder_climbs[Vector2i(key.x, key.y)] = {"y_top": float(first.y), "y_bot": float(last.y + 1),
					"top_y": float(wall["top"]), "base_y": base, "back_z": back, "front_z": depth}
	for key in run:
		var row := image_bottom - (key.y - first.y)
		ladder_columns[key] = Vector4(base + row * step, depth - row * stride, step, stride)


func place_cave_ladder_run(run: Array[Vector3i], wall: Dictionary) -> void:
	var first: Vector3i = run.front()
	var last: Vector3i = run.back()
	var back := float(first.y)
	var front := last.y + 1.0
	var bottom := float(wall["base"])
	var top := float(wall["top"])
	var step := (top - bottom) / run.size()
	var climb := {"y_top": back, "y_bot": front, "top_y": top, "base_y": bottom, "back_z": back, "front_z": front}
	for key in run:
		var at := Vector2i(key.x, key.y)
		var height := top - (key.y - back) * step
		ladder_climbs[at] = climb
		ladder_columns[key] = Vector4(height + 0.06, key.y, step, 1.0)
		for offset in [0, 1]:
			var vertex := at + Vector2i(offset, 0)
			# The edges of the carved course are shared with the surrounding ice.
			cave_wall_vertices[vertex] = height
			cave_wall_vertices[vertex + Vector2i.DOWN] = height - step


func place_ladder(id: int, key: Vector3i, placement: Vector4) -> void:
	var top := Vector3(key.x, placement.x, placement.y)
	var step := placement.z
	face(id, key, top, Vector2(1, step), Vector3.ZERO, placement.w)
	var region := tile_region(id, true)
	var source := upright_image(id)
	var bounds := source.get_used_rect()
	var dip := Vector3(0.0, -step, placement.w) / XP.TILE
	for row in range(bounds.position.y, bounds.end.y):
		var pixels := opaque_row(source, row, bounds)
		if pixels.x == pixels.y:
			continue
		var west := top + dip * row + Vector3(pixels.x / 32.0, 0.0, -LADDER_DEPTH)
		var east := top + dip * row + Vector3(pixels.y / 32.0, 0.0, 0.0)
		solid.quad(west, Vector3.BACK * LADDER_DEPTH, dip,
			Rect2(region.position + Vector2(pixels.x, row), Vector2.ONE))
		solid.quad(east, Vector3.FORWARD * LADDER_DEPTH, dip,
			Rect2(region.position + Vector2(pixels.y - 1, row), Vector2.ONE))


static func opaque_row(source: Image, row: int, bounds: Rect2i) -> Vector2i:
	var first := bounds.position.x
	var last := bounds.end.x
	while first < last and source.get_pixel(first, row).a < 0.5:
		first += 1
	while last > first and source.get_pixel(last - 1, row).a < 0.5:
		last -= 1
	return Vector2i(first, last)


func extrude_low_box(id: int, top: Vector3, scale_factor: float, rule: Dictionary) -> void:
	var source := upright_image(id)
	if source == null:
		return
	var bounds := source.get_used_rect()
	var color := Color(rule["color"])
	var dip := Vector3.DOWN * (scale_factor / XP.TILE)
	var previous := PackedVector3Array()
	for row in range(bounds.position.y, bounds.end.y):
		var pixels := opaque_row(source, row, bounds)
		if pixels.x == pixels.y:
			close_low_box(previous, dip, color)
			previous.clear()
			continue
		var width := (pixels.y - pixels.x) / 32.0
		var depth := minf(float(rule["depth"]), width)
		var bevel := minf(width * minf(0.45, float(rule.get("bevel", 0.0))), depth * 0.5)
		var front := top + Vector3(pixels.x / 32.0, -row * scale_factor / XP.TILE, -0.003)
		var section := PackedVector3Array([front, front + Vector3(bevel, 0, -depth),
			front + Vector3(width - bevel, 0, -depth), front + Vector3(width, 0, 0)])
		if previous.is_empty():
			volumes.triangle(section[0], section[1], section[2], Rect2(), color)
			volumes.triangle(section[0], section[2], section[3], Rect2(), color)
		else:
			for side in range(section.size() - 1):
				volumes.triangle(previous[side + 1], previous[side], section[side], Rect2(), color)
				volumes.triangle(previous[side + 1], section[side], section[side + 1], Rect2(), color)
		previous = section
	close_low_box(previous, dip, color)


func close_low_box(section: PackedVector3Array, dip: Vector3, color: Color) -> void:
	if section.is_empty():
		return
	for side in range(section.size() - 1):
		volumes.quad(section[side + 1], section[side] - section[side + 1], dip, Rect2(), color)
	volumes.triangle(section[0] + dip, section[2] + dip, section[1] + dip, Rect2(), color)
	volumes.triangle(section[0] + dip, section[3] + dip, section[2] + dip, Rect2(), color)


func place_planter(id: int, key: Vector3i, rule: Dictionary) -> void:
	var cell := Vector2i(key.x, key.y)
	var center := surface_anchor(Vector2(cell) + Vector2(0.5, 0.5), key.z)
	var span := terrace_span(cell, key.z)
	var footprint := 1.0
	if not span.is_empty():
		footprint = float(span["front"] - span["back"]) / span["roof"].size()
	var height := float(rule.get("height", 0.32))
	# A suspended platform keeps its painted top at the authored ground level.
	var downward: bool = rule.get("extrude_down", false)
	var rise := key.z * LAYER_GAP if downward else height
	var top := Vector3(key.x, center.y + rise, center.z - footprint * 0.5)
	if not downward:
		solid.quad(top, Vector3.RIGHT, Vector3.BACK * footprint, tile_region(id, true))
	var source := upright_image(id)
	var side_sample := Rect2()
	if rule.has("side_tile"):
		side_sample = tile_region(XP.tile_id(rule["side_tile"]), true)
	var neighbors := {}
	for side: Vector2i in SIDES:
		var near := cell + side
		var neighbor: Vector3i = planter_tiles.get(near, Vector3i(0, 0, -1))
		if neighbor.z < 0:
			continue
		var other := surface_anchor(Vector2(near) + Vector2(0.5, 0.5), neighbor.z)
		var other_id := tile_at(neighbor)
		var adjacent_rule := rule_for(other_id)
		if is_equal_approx(center.y, other.y) and is_equal_approx(height, float(adjacent_rule.get("height", 0.32))) \
				and downward == adjacent_rule.get("extrude_down", false):
			neighbors[side] = upright_image(other_id)
	# Trace the outside of the painted footprint in two-pixel steps.
	for y in range(0, XP.TILE, 2):
		for x in range(0, XP.TILE, 2):
			var sample := Vector2i(x + 1, y + 1)
			var pixel := source.get_pixelv(sample)
			if pixel.a < 0.5:
				continue
			for side: Vector2i in SIDES:
				var next := sample + side * 2
				var adjacent: Image = source
				if not Rect2i(0, 0, XP.TILE, XP.TILE).has_point(next):
					adjacent = neighbors.get(side)
					next -= side * XP.TILE
				if adjacent != null and adjacent.get_pixelv(next).a >= 0.5:
					continue
				var corner := top + Vector3(x / 32.0, 0, y * footprint / XP.TILE)
				var stride := Vector3(side.y / 16.0, 0, -side.x * footprint / 16.0)
				corner += Vector3(float(side.x >= 0 and side.y <= 0) / 16.0, 0,
					float(side.x >= 0 and side.y >= 0) * footprint / 16.0)
				if side_sample.has_area():
					var strip := Rect2(side_sample.position + Vector2(posmod(key.x * 6 + x + y, 24), 8), Vector2(2, 16))
					if downward:
						strip = Rect2(side_sample.position + Vector2(x if side.y else y, 0), Vector2(2, XP.TILE))
					solid.quad(corner, stride, Vector3.DOWN * height, strip)
				else:
					volumes.quad(corner, stride, Vector3.DOWN * height, Rect2(), Color(pixel, 1.0).darkened(0.20))


func place_tabletop_tile(id: int, key: Vector3i, rule: Dictionary, table: Dictionary) -> void:
	var region := tile_region(id)
	if not region.has_area():
		return
	var cell := Vector2i(key.x, key.y)
	var height := float(table["height"])
	var y := ground_height(Vector2(cell) + Vector2(0.5, 0.5))
	var top := Vector3(key.x, y + height, key.y)
	var is_surface := key.z == int(table["layer"])
	var front := not tabletop_continues(cell, Vector2i.DOWN)
	if table["low"] and is_surface:
		if front:
			solid.quad(top, Vector3.RIGHT, Vector3.DOWN * height, region)
		else:
			solid.quad(top, Vector3.RIGHT, Vector3.BACK, region)
		return
	if is_surface and front:
		var front_pixels := Rect2(region.position + Vector2(0, 3), Vector2(XP.TILE, 17))
		var hem := Vector3.DOWN * (height * 0.82)
		var edge := top + Vector3.BACK * 0.37
		solid.quad(top, Vector3.RIGHT, Vector3.BACK * 0.37, Rect2(region.position, Vector2(XP.TILE, 3)))
		solid.quad(edge, Vector3.RIGHT, hem, front_pixels)
		box(volumes, top + Vector3(0, -0.16, 0), Vector3(1, 0.14, 0.34), Rect2(), Color(rule["color"]))
		for side in [-1, 1]:
			if not tabletop_continues(cell, Vector2i(side, 0)):
				var leg := Vector3(key.x + (0.10 if side < 0 else 0.77), y, key.y + 0.24)
				box(volumes, leg, Vector3(0.13, height - 0.11, 0.13), Rect2(), Color(rule["color"]))
				var corner := top + Vector3.RIGHT * (0.0 if side < 0 else 1.0)
				solid.quad(corner, Vector3.BACK * 0.37, hem, front_pixels)
	elif front and rule.get("projection") == "table_skirt":
		solid.quad(top + Vector3.BACK * 0.382, Vector3.RIGHT, Vector3.DOWN * height, region)
	else:
		solid.quad(top + Vector3.UP * LAYER_GAP * (key.z - int(table["layer"])),
			Vector3.RIGHT, Vector3.BACK, region)
		if is_surface:
			var rear := not tabletop_continues(cell, Vector2i.UP)
			var offset := float(rule.get("front_px", 0)) / 32.0 if rear else 0.0
			var hem := Vector3.DOWN * (height * 0.82)
			var cloth := tile_region(XP.tile_id(rule["side_tile"]), true)
			var strip := Rect2(cloth.position + Vector2(0, 4), Vector2(XP.TILE, 11))
			if rear:
				solid.quad(top + Vector3.BACK * offset, Vector3.RIGHT, hem, strip)
			for side in [-1, 1]:
				if not tabletop_continues(cell, Vector2i(side, 0)):
					var corner := top + Vector3((0.0 if side < 0 else 1.0), 0, offset)
					solid.quad(corner, Vector3.BACK * (1.0 - offset), hem, strip)


func tabletop_continues(cell: Vector2i, direction: Vector2i) -> bool:
	var current: Dictionary = tabletop_cells.get(cell, {})
	var adjacent: Dictionary = tabletop_cells.get(cell + direction, {})
	if current.is_empty() or adjacent.is_empty() or not is_equal_approx(float(current["height"]), float(adjacent["height"])):
		return false
	var area: Rect2i = current["atlas_rect"]
	if not area.has_area() or area != adjacent["atlas_rect"]:
		return true
	var from: Vector2i = current["course"]
	var to: Vector2i = adjacent["course"]
	var axis := 0 if direction.x else 1
	var last := area.size[axis] - 1
	if last == 0:
		return true
	# End caps facing one another are two complete stamps, even when adjacent.
	if direction[axis] > 0:
		return from[axis] != last or to[axis] != 0
	return from[axis] != 0 or to[axis] != last


func counter_painted_back(cell: Vector2i) -> bool:
	var here: Dictionary = tabletop_cells.get(cell, {})
	var south: Dictionary = tabletop_cells.get(cell + Vector2i.DOWN, {})
	var art := Rect2i(0, 6, 5, 3)
	return here.get("atlas_rect") == art and south.get("atlas_rect") == art \
		and here.get("course") in [Vector2i(1, 0), Vector2i(1, 1)] and (south["course"] as Vector2i).y == 2


func place_counter(id: int, key: Vector3i, rule: Dictionary, table: Dictionary) -> void:
	if counter_painted_back(Vector2i(key.x, key.y)):
		# XP paints the deck one row behind its fascia. Fold the middle
		# course onto the physical counter and leave staff room behind it.
		return
	var region := tile_region(id)
	if not region.has_area():
		return
	var top := Vector3(key.x, ground_height(Vector2(key.x + 0.5, key.y + 0.5)) + float(table["height"]), key.y)
	var course := (XP.atlas_coord(id) - (rule["atlas_rect"] as Rect2i).position).y
	if course == 2:
		var depth := 0.42
		var face_pixels := Rect2(region.position, Vector2(32, 24))
		var surface := tile_region(XP.tile_id([1, 7]))
		var front := top + Vector3.BACK * depth
		var skirt := Vector3.DOWN * float(table["height"])
		solid.quad(top, Vector3.RIGHT, Vector3.BACK * depth, surface)
		solid.quad(front, Vector3.RIGHT, skirt, face_pixels, Color("#c0a384"))
		for side in [-1, 1]:
			var neighbor: Dictionary = tabletop_cells.get(Vector2i(key.x + side, key.y), {})
			if not neighbor.is_empty() and neighbor.get("course", Vector2i.ZERO).y == 2:
				continue
			var end := top if side < 0 else front + Vector3.RIGHT
			solid.quad(end, Vector3.BACK * depth * -side, skirt, face_pixels, Color("#b09576"))
	else:
		solid.quad(top, Vector3.RIGHT, Vector3.BACK, region)
		for side in [-1, 1]:
			var neighbor: Dictionary = tabletop_cells.get(Vector2i(key.x + side, key.y), {})
			if not neighbor.is_empty():
				continue
			var edge := top + Vector3.RIGHT * float(side > 0)
			var along := Vector3.BACK if side < 0 else Vector3.FORWARD
			var start := edge if side < 0 else edge + Vector3.BACK
			solid.quad(start, along, Vector3.DOWN * float(table["height"]), region, Color(rule["color"]))


func place_seat(id: int, key: Vector3i, rule: Dictionary) -> void:
	var area: Rect2i = rule["atlas_rect"]
	var local := XP.atlas_coord(id) - area.position
	var origin := Spatial.stamp_origin(key, id, rule)
	var base := ground_height(Vector2(origin) + Vector2(1.5, 1.35))
	var backward: bool = rule.get("backward", false)
	var rear := float(origin.y) + (1.63 if backward else 0.80)
	var front := rear + (-0.87 if backward else 0.87)
	var seat := Vector3(key.x, base + float(rule["height"]), rear)
	var pixels := tile_region(id, true)
	if not pixels.has_area():
		return
	if local.y == 0:
		var head := seat + Vector3.UP * 0.43
		face(id, key, head, Vector2(1, 0.59))
		return
	var width := Vector3.RIGHT
	var top := Vector3(key.x, seat.y, minf(rear, front))
	var depth := Vector3.BACK * absf(front - rear)
	var cushion := Rect2(pixels.position + Vector2(1, 4), Vector2(30, 13))
	solid.quad(top, width, depth, cushion)
	surfaces[key] = {"top": top, "across": width, "down": depth}
	var front_pixels := Rect2(pixels.position + Vector2(0, 16), Vector2(32, 16))
	solid.quad(top + depth, width, Vector3.DOWN * float(rule["height"]), front_pixels)


func place_coffee_table(id: int, key: Vector3i, rule: Dictionary) -> void:
	var region := tile_region(id, true)
	if not region.has_area():
		return
	var at := Vector2(key.x + 0.5, key.y + 0.5)
	var top := Vector3(key.x, ground_height(at) + float(rule["height"]), key.y)
	var source := XP.atlas_coord(id) - (rule["atlas_rect"] as Rect2i).position
	if source.y == 0:
		var tabletop := Rect2(region.position + Vector2(0, 19), Vector2(32, 13))
		solid.quad(top + Vector3.BACK * 0.68, Vector3.RIGHT, Vector3.BACK * 0.32, tabletop)
	else:
		var tabletop := Rect2(region.position, Vector2(32, 13))
		var front := Rect2(region.position + Vector2(0, 13), Vector2(32, 19))
		solid.quad(top, Vector3.RIGHT, Vector3.BACK * 0.55, tabletop)
		solid.quad(top + Vector3.BACK * 0.55, Vector3.RIGHT, Vector3.DOWN * float(rule["height"]), front)


func place_awning(id: int, key: Vector3i, rule: Dictionary) -> void:
	var region := tile_region(id, true)
	var height: float = rule["height"]
	var depth: float = rule["depth"]
	var front := key.y + int(rule["rows_ahead"]) + float(rule["anchor"])
	var base := ground_height(Vector2(key.x + 0.5, front))
	var back := Vector3(key.x, base + height + 0.38, front - depth)
	solid.quad(back, Vector3.RIGHT, Vector3(0, -0.38, depth), region)
	var area: Rect2i = rule["atlas_rect"]
	var column := XP.atlas_coord(id).x
	if column in [area.position.x, area.end.x - 1]:
		var x := back.x + (0.05 if column == area.position.x else 0.85)
		box(volumes, Vector3(x, ground_height(Vector2(x, back.z)), back.z), Vector3(0.10, height + 0.33, 0.10),
			Rect2(), Color(rule["color"]))


func place_cliff(id: int, key: Vector3i, cliff: Dictionary) -> void:
	# Map rows are consecutive vertical courses of the same face.
	var area := XP.rect(cliff["source"])
	var rise := float(cliff["height"]) - float(cliff.get("base", 0.0))
	var step := rise / area.size.y
	var y := float(cliff["height"]) - (key.y - area.position.y) * step
	var depth := float(cliff["front"]) + key.z * 0.002
	face(id, key, Vector3(key.x, y, depth), Vector2(1.0, step))


func place_stairs(key: Vector3i) -> void:
	var cell := Vector2i(key.x, key.y)
	# XP may repeat the same stair graphic on multiple eventless map layers.
	for layer in range(key.z + 1, layers.size()):
		if rule_for(tile_at(Vector3i(key.x, key.y, layer))).get("projection") == "stairs":
			return
	var stair: Dictionary = stair_cells[cell]
	var levels: Vector3 = stair["levels"]
	var stair_ids: Array[int] = []
	for layer in range(mini(key.z + 1, layers.size())):
		var under_id := tile_at(Vector3i(key.x, key.y, layer))
		if under_id < 48:
			continue
		var under_mode: String = rule_for(under_id).get("projection", "")
		if under_mode == "void":
			continue
		var img := upright_image(under_id)
		if img != null and img.get_used_rect().has_area():
			stair_ids.append(under_id)
	var stone := tile_region(XP.tile_id(stair["tile"]), true)
	var painted := escarpment_region(stair_ids, XP.tile_id(stair["tile"]), not is_equal_approx(levels.x, levels.y)) \
		if not stair_ids.is_empty() else Rect2()
	if stair.has("source"):
		painted = tile_region(int(stair["source"]), true)
	if is_equal_approx(levels.x, levels.y):
		if painted.has_area():
			ground.quad(Vector3(key.x, levels.x + key.z * LAYER_GAP, key.y), Vector3.RIGHT, Vector3.BACK, painted)
		return
	var left := not stair_cells.has(cell + Vector2i.LEFT)
	var right := not stair_cells.has(cell + Vector2i.RIGHT)
	var narrowed: bool = not stair["full_width"] and left != right
	var offset := 0.50 if narrowed and left else 0.0
	var width := Vector3.RIGHT * (0.50 if narrowed else 1.0)
	var cheek_uv := Rect2(stone.position + Vector2(0, 16), Vector2(XP.TILE, 7))
	var count := stair_treads(stair)
	var reach := float(stair.get("reach", 1.0))
	var stride := reach / count
	for tread in range(count + int(reach < 1.0)):
		var pixels := Rect2(stone.position + Vector2(0, 9), Vector2(XP.TILE, 6))
		var riser := cheek_uv
		var start := tread * stride
		var depth := 1.0 - reach if tread == count else stride
		if painted.has_area():
			pixels = Rect2(painted.position + Vector2(0.5, start * XP.TILE + 0.5), Vector2(XP.TILE - 1, maxf(1.0, depth * XP.TILE - 1.0)))
		var top := stair_height(stair, start + stride * 0.5)
		var before := stair_height(stair, start - stride * 0.5)
		var origin := Vector3(key.x + offset, top, key.y + start)
		solid.quad(origin, width, Vector3.BACK * depth, pixels)
		var rise := top - before
		if not is_zero_approx(rise):
			var edge := origin + (width if rise > 0.0 else Vector3.ZERO)
			solid.quad(edge + Vector3.UP * maxf(-rise, 0.0), -width if rise > 0.0 else width,
				Vector3.DOWN * absf(rise), riser)
		if tread == count - 1 and reach == 1.0:
			var end_rise := levels.y - top
			var edge := origin + Vector3.BACK * depth + (width if end_rise > 0.0 else Vector3.ZERO)
			solid.quad(edge + Vector3.UP * maxf(end_rise, 0.0), -width if end_rise > 0.0 else width,
				Vector3.DOWN * absf(end_rise), riser)
		for side in [-1, 1]:
			if stair_cells.has(cell + Vector2i(side, 0)):
				continue
			var edge := origin if side < 0 else origin + width
			var rim := float(stair.get("rim", levels.z))
			var height := absf(top - rim)
			if height > 0.001:
				var forward: bool = (side < 0) != stair.has("rim")
				edge.z += 0.0 if forward else depth
				edge.y = maxf(top, rim)
				solid.quad(edge, Vector3.BACK * (depth if forward else -depth), Vector3.DOWN * height, cheek_uv, Color("#baab9a"))


func water_tile(id: int, key: Vector3i, rule: Dictionary, edge: Vector2i = Vector2i.ZERO,
		near_bank: bool = false, shore: int = 0) -> void:
	var slot := int(rule.get("slot", 0))
	if not water_groups.has(slot):
		water_groups[slot] = {"rule": rule, "atlas": Meshes.Atlas.new(), "batch": Meshes.Batch.new(), "phase": -1}
	var group: Dictionary = water_groups[slot]
	var water_atlas: Meshes.Atlas = group["atlas"]
	var water: Meshes.Batch = group["batch"]
	var bank_id := id
	var shore_phase := 0
	if edge != Vector2i.ZERO:
		shore_phase = posmod(key.x + key.y, 4) if shore else 0
		var source := id * 9 + (edge.y + 1) * 3 + edge.x + 1 if near_bank else 5000
		bank_id = 10000 + source * 64 + shore * 4 + shore_phase
	if not water_atlas.regions.has(bank_id):
		for phase in range(int(rule["frames"])):
			var image: Image = assets.tile(id, phase)
			if image == null:
				return
			if edge != Vector2i.ZERO:
				var info: Dictionary = assets.tile_info[id]
				var sheet := assets.load_image(info["image_path"])
				var fill := XP.autotile(sheet, 0, phase % int(info["animation_frames"]))
				image = extension_water_texture(image if near_bank else null, edge, fill, shore, shore_phase) \
					if near_bank or shore != 0 else fill
			water_atlas.frames[Vector2i(bank_id, phase)] = image
		water_atlas.insert(bank_id, water_atlas.frames[Vector2i(bank_id, 0)])
	# Keep filtering and frame offsets inside the selected animation cell.
	var region := (water_atlas.regions[bank_id] as Rect2).grow(-0.5)
	var connections := Color.WHITE
	if edge == Vector2i.ZERO:
		for side in range(SIDES.size()):
			var cell: Vector2i = Vector2i(key.x, key.y) + SIDES[side]
			if Rect2i(Vector2i.ZERO, size).has_point(cell):
				var has_water := false
				for layer in range(layers.size()):
					var neighbor := int(layers[layer][cell.y][cell.x])
					has_water = has_water or (neighbor >= 48 and rule_for(neighbor)["class"] == "water")
				connections[side] = 1.0 if has_water else 0.0
	else:
		for side in range(SIDES.size()):
			connections[side] = 0.0 if shore & (1 << side) else 1.0
	var water_cell := Vector2i(clampi(key.x, 0, size.x - 1), clampi(key.y, 0, size.y - 1))
	var water_lift := water_level(water_cell, is_waterfall(id, rule))
	var offset := WATER_OFFSET + key.z * LAYER_GAP
	water.quad(Vector3(key.x, water_lift + offset, key.y), Vector3.RIGHT, Vector3.BACK, region, connections)
	if edge == Vector2i.ZERO and is_waterfall(id, rule):
		waterfall_drops(key, water_lift, water, region)


func is_waterfall(id: int, rule: Dictionary) -> bool:
	if id < 48 or id >= XP.TILESET_START or rule["class"] != "water":
		return false
	if rule.has("waterfall"):
		return rule["waterfall"]
	var info: Dictionary = assets.tile_info.get(id, {})
	return Spatial.has_word(str(info.get("image_name", "")).to_lower(), ["waterfall", "瀑布"])


func water_level(cell: Vector2i, waterfall: bool) -> float:
	return float(elevation_cells.get(cell, 0.0)) if waterfall else foundation_height(cell)


func waterfall_drops(key: Vector3i, height: float, water: Meshes.Batch, region: Rect2) -> void:
	var cell := Vector2i(key.x, key.y)
	var bounds := Rect2i(Vector2i.ZERO, size)
	var offset := WATER_OFFSET + key.z * LAYER_GAP
	var no_bank := Color.WHITE
	for side: Vector2i in SIDES:
		var neighbor := cell + side
		if not bounds.has_point(neighbor):
			continue
		var neighbor_id := tile_at(Vector3i(neighbor.x, neighbor.y, key.z))
		var neighbor_rule := rule_for(neighbor_id)
		var neighbor_layer := key.z
		if neighbor_rule["class"] != "water":
			for layer in range(layers.size() - 1, -1, -1):
				var candidate := tile_at(Vector3i(neighbor.x, neighbor.y, layer))
				var candidate_rule := rule_for(candidate)
				if candidate_rule["class"] == "water":
					neighbor_id = candidate
					neighbor_rule = candidate_rule
					neighbor_layer = layer
					break
		var neighbor_water: bool = neighbor_rule["class"] == "water"
		var neighbor_fall := is_waterfall(neighbor_id, neighbor_rule)
		# The downstream waterfall tile owns the shared north seam.
		# A painted sheet can also span a drop between neighboring columns.
		if (side == Vector2i.DOWN and neighbor_fall) or (side.x != 0 and not neighbor_fall):
			continue
		var neighbor_height := water_level(neighbor, neighbor_fall) + (neighbor_layer - key.z) * LAYER_GAP if neighbor_water \
			else terrain_height(Vector2(neighbor) + Vector2(0.5, 0.5))
		var incoming := side == Vector2i.UP
		var top_y := neighbor_height if incoming else height
		var bot_y := height if incoming else neighbor_height
		if top_y <= bot_y + WATERFALL_MIN_DROP:
			continue
		var flow := Vector3(float(side.x), 0.0, float(side.y)) * (-1.0 if incoming else 1.0)
		var across := Vector3(flow.z, 0.0, -flow.x)
		var front := Vector3(key.x + 0.5, top_y + offset, key.y + 0.5) \
			+ Vector3(side.x, 0.0, side.y) * 0.5 - across * 0.5
		if incoming and not neighbor_water:
			var lip := flow * WATERFALL_SLOPE
			water.quad(front, across, lip, region, no_bank)
			front += lip
		var fall := Vector3.DOWN * (top_y - bot_y) + flow * WATERFALL_SLOPE
		water.quad(front, across, fall, region, no_bank)
		if not incoming and not neighbor_water:
			water.quad(front + fall, across, flow * 0.20, region, no_bank)


func face(id: int, key: Vector3i, top: Vector3, extent: Vector2,
		profile: Vector3 = Vector3.ZERO, slope: float = 0.0, pixels := Rect2()) -> void:
	var cell := Vector2i(key.x, key.y)
	var near_deck := deck_heights.has(cell) or deck_heights.has(cell + Vector2i.UP) \
		or deck_heights.has(cell + Vector2i.DOWN) or deck_heights.has(cell + Vector2i.UP * 2)
	var region := pixels if pixels.has_area() else tile_region(id, true, near_deck)
	if not region.has_area():
		return
	var across := Vector3.RIGHT * extent.x
	var down := Vector3(0.0, -extent.y, slope)
	solid.quad(top, across, down, region, Color.WHITE, Rect2(), profile)
	surfaces[key] = {"top": top, "across": across, "down": down}


func auto_stack_tile(id: int, key: Vector3i, rule: Dictionary, group: Dictionary) -> void:
	var front := float(group["bottom"]) + 0.79
	var base := ground_height(Vector2(group["center"], front))
	var facade: bool = group["facade"]
	var step := 0.80 if facade else 1.0
	var rows_span := maxi(1, int(group["bottom"]) - int(group["top"]) + 1)
	var raised_wall := false
	if facade and layout["space"] == "interior" and not is_cave_style() \
			and bool(indoor_floor_north.get(Vector2i(key.x, int(group["top"])), false)):
		var cutaway_height := INDOOR_WALL_CUTAWAY
		var crown_cell := Vector2i(key.x, int(group["top"]))
		for wall: Dictionary in layout.get("indoor_wall_sections", []):
			if XP.rect(wall["rect"]).has_point(crown_cell):
				cutaway_height = float(wall["height"])
				raised_wall = true
				break
		step = cutaway_height / rows_span
	var total_height := rows_span * step
	var top_y := base + (int(group["bottom"]) - key.y + float(group["foot"])) * step
	var depth := front + LAYER_GAP * int(group["layer"])
	# Preserve XP's overlay order where multiple graphics occupy the same face.
	for layer in range(key.z):
		if auto_stacks.get(Vector3i(key.x, key.y, layer)) == group:
			depth += 0.0025
	var slope := 0.0
	var course := int(group["roof_course"])
	if not facade and course >= int(group["top"]):
		total_height -= (course - int(group["top"]) + 1) * 0.48
	if not facade and course >= key.y:
		var rows := course - key.y + 1
		step = 0.52
		slope = 0.84
		top_y = base + int(group["bottom"]) - course - 1 + float(group["foot"]) + rows * step
		depth -= rows * slope
	var profile := Vector3(base, total_height, float(group["wind"]))
	if facade and (rule.get("projection") == "roof" or (rule["class"] == "mass" and "屋瓦" in str(rule.get("name", "")))):
		slope = 0.90
		depth -= (int(group["roof_row"]) + 1 - key.y) * slope
		for direction in [-1, 1]:
			var neighbor := key + Vector3i(direction, 0, 0)
			if auto_stacks.get(neighbor) == group and rule_for(tile_at(neighbor))["class"] == "panel":
				var top := Vector3(key.x + (1.0 if direction > 0 else -0.92), top_y, depth)
				solid.quad(top, Vector3.RIGHT * 0.92, Vector3(0, -step, slope), tile_region(id, true),
					Color("#d1b99a"), Rect2(), profile)
	if facade and rule["class"] == "wall" and rule.has("depth"):
		var wall_depth := float(rule["depth"])
		var wall_floor := base if int(group["wall_rows"][key.x]) == key.y else top_y - step
		box(solid, Vector3(key.x, wall_floor, front - wall_depth), Vector3(1.0, top_y - wall_floor, wall_depth - 0.022),
			tile_region(id, true), Color(rule["color"]), Vector3(base, total_height, 0))
		facade_fronts[Vector2i(key.x, key.y)] = front
	if facade and layout["space"] == "interior" and not is_cave_style() and key.y == int(group["top"]):
		var north_row := int(group["top"]) - 1
		if north_row >= 0 and not stair_cells.has(Vector2i(key.x, north_row)):
			var north_id := int(layers[0][north_row][key.x])
			if north_id >= 48 and north_id < XP.TILESET_START and rule_for(north_id).get("projection") == "sill":
				var sill_back := float(north_row) + 0.22
				if depth > sill_back + 0.02:
					var cap := Vector3(key.x, top_y - 0.004, sill_back)
					var masonry: Dictionary = layout.get("indoor_wall_cap", {})
					var region := tile_region(XP.tile_id(masonry["tile"]), true) if not masonry.is_empty() else Rect2()
					if region.has_area():
						# Repeat the stonework in world space; partial rows use only their part of the tile.
						for row in range(floori(sill_back), ceili(depth)):
							var start := maxf(sill_back, float(row))
							var length := minf(depth, row + 1.0) - start
							var texels := Rect2(region.position + Vector2(0, (start - row) * XP.TILE),
								Vector2(region.size.x, length * XP.TILE))
							solid.quad(Vector3(cap.x, cap.y, start), Vector3.RIGHT, Vector3.BACK * length,
								texels, Color(masonry["color"]))
						if raised_wall:
							var bottom := base + INDOOR_WALL_CUTAWAY - 0.01
							solid.quad(cap, Vector3.RIGHT, Vector3.DOWN * maxf(0.01, cap.y - bottom),
								region, Color("#707983"))
					else:
						volumes.quad(cap, Vector3.RIGHT, Vector3.BACK * (depth - sill_back),
							Rect2(), Color(rule_for(north_id).get("color", "#886d5a")))
				facade_fronts[Vector2i(key.x, key.y)] = front
	face(id, key, Vector3(key.x, top_y, depth), Vector2(1, step), profile, slope)


func upright_tile(id: int, key: Vector3i, rule: Dictionary) -> void:
	var region := tile_region(id, true)
	if not region.has_area():
		return
	var scale_factor := float(rule.get("scale", 0.86))
	var band := int(rule.get("rows_ahead", 0))
	var anchor := float(rule.get("anchor", 0.58))
	var foot_point := surface_anchor(Vector2(key.x + 0.5, key.y + anchor + band), key.z)
	var z := foot_point.z
	var y := foot_point.y + tabletop_support(Vector2i(key.x, key.y), key.z)
	for mount in layout.get("raised_props", []):
		if XP.rect(mount["rect"]).has_point(Vector2i(key.x, key.y)) and XP.atlas_coord(id) in mount["tiles"].map(XP.grid):
			y += float(mount["height"])
			z += float(mount.get("z_offset", 0))
			break
	if not foot_cache.has(id):
		foot_cache[id] = assets.tile(id).get_used_rect().end.y
	var foot: int = int(rule.get("foot_px", foot_cache[id]))
	var top := y + (band + foot / 32.0) * scale_factor
	var wind := float(rule.get("wind", 0.035 if layout["space"] == "exterior" and spatial.foliage(id) else 0.0))
	var profile := Vector3(y, maxf(0.1, top - y), wind)
	if rule.get("projection") == "band":
		z += 0.18
		face(id, key, Vector3(key.x, top, z + LAYER_GAP * key.z), Vector2(1, scale_factor), profile)
	elif rule["class"] in ["prop", "billboard"] and not rule.has("light") and spatial.light_color_pixel(id).x < 0:
		peek_batch.peek_quad(Vector3(key.x + (1.0 - scale_factor) * 0.5, top, z + LAYER_GAP * key.z),
			scale_factor, scale_factor, region, profile)
	else:
		face(id, key, Vector3(key.x + (1.0 - scale_factor) * 0.5, top, z + LAYER_GAP * key.z), Vector2.ONE * scale_factor, profile)


func stamp_key(key: Vector3i, id: int, rule: Dictionary) -> Vector3i:
	var origin := Spatial.stamp_origin(key, id, rule)
	var area: Rect2i = rule["atlas_rect"]
	return Vector3i(origin.x, origin.y, XP.tile_id([area.position.x, area.position.y]))


func stamp_foot(key: Vector3i, id: int, rule: Dictionary) -> Dictionary:
	var area: Rect2i = rule["atlas_rect"]
	var group := stamp_key(key, id, rule)
	var row := group.y + int(rule.get("foot_row", area.size.y)) - 1
	if rule.get("painted_foot", false):
		var painted: Dictionary = stamp_tiles.get(group, {})
		if not painted.is_empty():
			row = group.y
			for cell: Vector2i in painted:
				row = maxi(row, cell.y)
	@warning_ignore("integer_division")
	var cell := Vector2i(group.x + area.size.x / 2, row)
	var foot_layer := key.z
	if Rect2i(Vector2i.ZERO, size).has_point(cell) and not terrace_span(cell, layers.size()).is_empty():
		# A stamp can cross XP layers. Use the layer of its painted foot for every course.
		for layer in range(layers.size() - 1, -1, -1):
			var foot_key := Vector3i(cell.x, cell.y, layer)
			var foot_id := tile_at(foot_key)
			var foot_rule: Dictionary = rules_by_id.get(foot_id, {})
			if foot_rule.get("atlas_rect") == area and stamp_key(foot_key, foot_id, foot_rule) == group:
				foot_layer = layer
				break
	return {"cell": cell, "layer": foot_layer}


func border_foliage_anchor(anchor: Vector3, area: Rect2i, origin: Vector2i, rule: Dictionary) -> Vector3:
	if layout["space"] != "exterior" or layout.get("sky_void", false) or rules.get("sky_void", false):
		return anchor
	if not (float(rule.get("wind", 0.0)) > 0.02 or "树根" in str(rule.get("name", ""))):
		return anchor
	var point := Vector2(anchor.x, anchor.z)
	var inset := Rect2(Vector2.ONE, Vector2(size) - Vector2.ONE * 2.0)
	if inset.has_point(point):
		return anchor
	var bounds := Rect2i(Vector2i.ZERO, size)
	var foot := Vector2i(point.floor())
	if not bounds.has_point(foot):
		return Vector3(point.x, edge_height(point) - 0.012, point.y)
	if not border_has_water(foot):
		return anchor
	# The painted canopy may hang over water; plant the common pivot on
	# the nearest dry part of its footprint rather than at a cliff decal.
	var best := point
	var distance := INF
	var footprint := Rect2i(origin, area.size).intersection(bounds)
	for y in range(footprint.position.y, footprint.end.y):
		var cell := Vector2i(foot.x, y)
		var candidate := Vector2(point.x, y + 0.80)
		var gap := point.distance_squared_to(candidate)
		if gap < distance and not border_has_water(cell):
			best = candidate
			distance = gap
	var height := ground_height(best) if is_finite(distance) else foundation_height(foot)
	return Vector3(point.x, height, best.y)


func tabletop_support(cell: Vector2i, layer: int) -> float:
	if counter_painted_back(cell):
		return 0.0
	var table: Dictionary = tabletop_cells.get(cell, {})
	return float(table["height"]) if not table.is_empty() and layer > int(table["layer"]) else 0.0


func stack_tile(id: int, key: Vector3i, rule: Dictionary) -> void:
	var area: Rect2i = rule["atlas_rect"]
	var group_key := stamp_key(key, id, rule)
	var origin := Vector2i(group_key.x, group_key.y)
	var local := Vector2i(key.x, key.y) - origin
	var foot_tile := stamp_foot(key, id, rule)
	var foot_row := int(foot_tile.cell.y) - origin.y
	var foot_offset := float(stamp_anchors.get(origin, rule.get("anchor", 0.80)))
	var anchor := surface_anchor(Vector2(origin.x + area.size.x * 0.5, foot_tile.cell.y + foot_offset), foot_tile.layer)
	anchor = border_foliage_anchor(anchor, area, origin, rule)
	var z := anchor.z
	var y := anchor.y + tabletop_support(foot_tile.cell, foot_tile.layer)
	if rule["projection"] == "furniture":
		furniture_tile(id, key, rule, local, Vector3(origin.x, y, z), group_key)
		return
	var scale_factor := float(rule.get("scale", 1.0))
	var foot := float(rule.get("foot_px", 32)) / 32.0
	if rule["projection"] == "low_box":
		scale_factor = float(rule["body_height"]) / maxf(1.0 / XP.TILE, foot_row + foot)
		var top := Vector3(key.x, y + (foot_row - local.y + foot) * scale_factor, z)
		face(id, key, top, Vector2(1.0, scale_factor))
		extrude_low_box(id, top, scale_factor, rule)
		return
	var profile := Vector3(y, (foot_row + foot) * scale_factor, float(rule.get("wind", 0.0)))
	var foliage: bool = layout["space"] == "exterior" and profile.z > 0.02 and profile.y >= 1.3 and not rule.has("depth")
	# A sliver in the last XP row belongs to a tree beyond the south edge.
	# Completing it would plant an entire trunk between the camera and an exit.
	if foliage and origin.y == size.y - 1 and foot_row >= 2:
		return
	if foliage and not foliage_stamps.has(group_key):
		var pivot := Vector3(origin.x + area.size.x * 0.5, y, z)
		foliage_stamps[group_key] = {"batch": Meshes.Batch.new(true), "pivot": pivot}
		add_tree_contact(pivot, minf(area.size.x * 0.34, 1.1))
	if not groups.has(group_key):
		if rule.get("post", false):
			var floor := Vector3(origin.x + 0.471, y + 0.18, z - 0.035)
			box(volumes, floor, Vector3(0.058, maxf(0.14, profile.y - 1.04), 0.07), Rect2(), Color("#35414a"))
		if rule.has("depth"):
			var inset := float(rule.get("inset", 0.1))
			var body_height := float(rule.get("body_height", profile.y * 0.91))
			var depth := float(rule["depth"])
			var width := area.size.x - inset * 2.0
			var back := Vector3(origin.x + inset, y, z - depth)
			var tone := Color(rule["color"])
			box(volumes, back, Vector3(width, body_height, depth - 0.025), Rect2(), tone)
			if rule.has("roof_tile"):
				var tile := tile_region(XP.tile_id(rule["roof_tile"]), true)
				add_stamp_roof(Vector3(origin.x, y + body_height, back.z), area.size.x, depth,
					maxf(0.12, profile.y - body_height - 0.04), tile, tone)
		var seen: Dictionary = stamp_tiles.get(group_key, {})
		var complete_interior := bool(rule.get("complete_interior", false))
		if complete_interior or rule.get("complete_edges", false) or (rule.get("complete_stamp", false) and seen.size() >= 3):
			complete_stack(area, origin, Vector3(origin.x, y, z), scale_factor, foot_row + foot, profile, seen,
				complete_interior, foliage_stamps.get(group_key, {}))
		groups[group_key] = true
	# Atlas offsets recover an instance even when adjacent canopies touch or pieces span layers.
	# Keep full-width columns and use the same scaled height for each row and its stride.
	var seen: Dictionary = stamp_tiles.get(group_key, {})
	if not seen.is_empty() and seen.get(Vector2i(key.x, key.y)) != key:
		return
	var top := Vector3(key.x, y + (foot_row - local.y + foot) * scale_factor, z)
	if foliage:
		var region := tile_region(id, true)
		if region.has_area():
			tree_card(foliage_stamps[group_key], top, scale_factor, region, profile)
			surfaces[key] = {"top": top, "across": Vector3.RIGHT, "down": Vector3.DOWN * scale_factor}
	elif rule.get("glow_base", false) and rule.has("atlas_alias"):
		place_lamp_base(id, key, top, scale_factor)
	else:
		face(id, key, top, Vector2(1, scale_factor), profile)


func place_lamp_base(id: int, key: Vector3i, top: Vector3, scale_factor: float) -> void:
	var token := "lamp base/%d" % id
	var glow_token := "lamp glow/%d" % id
	if not atlas.regions.has(token):
		var image := assets.tile(id)
		var metal := image.duplicate() as Image
		var glow := image.duplicate() as Image
		for y in range(XP.TILE):
			for x in range(XP.TILE):
				var pixel := image.get_pixel(x, y)
				if x >= 9 and x <= 22 and pixel.a > 0.96:
					glow.set_pixel(x, y, Color.TRANSPARENT)
				else:
					metal.set_pixel(x, y, Color.TRANSPARENT)
		atlas.insert(token, metal)
		atlas.insert(glow_token, glow)
	face(id, key, top, Vector2(1, scale_factor), Vector3.ZERO, 0.0, atlas.regions[token])
	var floor_y := ground_height(Vector2(key.x + 0.5, key.y + 0.5))
	ground.quad(Vector3(key.x, floor_y + key.z * LAYER_GAP, key.y), Vector3.RIGHT, Vector3.BACK, atlas.regions[glow_token])


func add_tree_contact(pivot: Vector3, radius: float) -> void:
	const TOKEN := "tree contact shadow"
	if not atlas.regions.has(TOKEN):
		var image := Image.create_empty(32, 32, false, Image.FORMAT_RGBA8)
		for y in range(32):
			for x in range(32):
				var distance := (Vector2(x + 0.5, y + 0.5) - Vector2(16, 16)).length() / 16.0
				image.set_pixel(x, y, Color(0.12, 0.16, 0.09, 0.42 * (1.0 - smoothstep(0.18, 1.0, distance))))
		atlas.insert(TOKEN, image)
	var top := pivot + Vector3(-radius, 0.025, -radius * 0.62)
	shadow_overlay.quad(top, Vector3.RIGHT * radius * 2.0, Vector3.BACK * radius * 1.24, atlas.regions[TOKEN])


func tree_card(stamp: Dictionary, top: Vector3, scale_factor: float, region: Rect2, profile: Vector3) -> void:
	var batch: Meshes.Batch = stamp["batch"]
	var local := top - (stamp["pivot"] as Vector3)
	var wind := Vector3(0, profile.y, profile.z)
	var down := Vector3.DOWN * scale_factor
	batch.quad(local, Vector3.RIGHT, down, region, Color.WHITE, Rect2(), wind)


func add_stamp_roof(left: Vector3, width: float, depth: float, rise: float, texture: Rect2, tone: Color) -> void:
	if not texture.has_area():
		return
	var roof_pixels := Rect2(texture.position + Vector2(2, 1), Vector2(28, 16))
	var half := Vector3(width * 0.5, rise, 0.0)
	var right := left + Vector3.RIGHT * width
	solid.quad(left, half, Vector3.BACK * depth, roof_pixels)
	solid.quad(left + half, right - left - half, Vector3.BACK * depth, roof_pixels, Color("#bf9e8f"))
	volumes.triangle(left + half, left, right, Rect2(), tone)


func complete_stack(area: Rect2i, origin: Vector2i, anchor: Vector3, scale_factor: float, foot: float,
		profile: Vector3, seen: Dictionary, complete_interior := false, foliage := {}) -> void:
	var bounds := Rect2i(Vector2i.ZERO, size)
	if not complete_interior and bounds.encloses(Rect2i(origin, area.size)):
		return
	for row in range(area.size.y):
		for column in range(area.size.x):
			var cell := origin + Vector2i(column, row)
			if seen.has(cell) or (not complete_interior and bounds.has_point(cell)):
				continue
			var source := area.position + Vector2i(column, row)
			var region := tile_region(XP.tile_id([source.x, source.y]), true)
			if region.has_area():
				var top := Vector3(cell.x, anchor.y + (foot - row) * scale_factor, anchor.z)
				if foliage.is_empty():
					solid.quad(top, Vector3.RIGHT, Vector3.DOWN * scale_factor, region, Color.WHITE, Rect2(), profile)
				else:
					tree_card(foliage, top, scale_factor, region, profile)


func rail_tile(id: int, key: Vector3i, rule: Dictionary) -> void:
	var region := tile_region(id, true)
	if not region.has_area():
		return
	var anchor := surface_anchor(Vector2(key.x + 0.48, key.y + 0.55), key.z)
	var x := anchor.x
	var z := anchor.z
	var y := anchor.y
	var height := float(rule["scale"])
	var color := Color(rule["color"])
	box(volumes, Vector3(x - 0.07, y, z - 0.07), Vector3(0.14, height, 0.14), Rect2(), color)
	for lift in [0.30, 0.68]:
		box(volumes, Vector3(x - 0.046, y + lift * height, z - 0.54), Vector3(0.093, 0.115, 1.08), Rect2(), color.darkened(0.13))


func furniture_tile(id: int, key: Vector3i, rule: Dictionary, local: Vector2i, front: Vector3, group_key: Vector3i) -> void:
	var area: Rect2i = rule["atlas_rect"]
	var depth := float(rule["depth"])
	var height := float(rule["height"])
	var is_bed: bool = rule.get("headboard", false)
	var color := Color(rule["color"])
	var back := front.z - depth
	var top_y := front.y + height
	var region := tile_region(id)
	if not region.has_area():
		return
	if not groups.has(group_key):
		var inset := 0.13
		var support_width: float = area.size.x - 2.0 * inset
		box(volumes, Vector3(front.x + inset, top_y - 0.14, back + 0.06), Vector3(support_width, 0.12, depth - 0.14), Rect2(), color)
		for x in [front.x + inset + 0.08, front.x + inset + support_width - 0.18]:
			for z in [back + 0.1, front.z - 0.18]:
				box(volumes, Vector3(x, front.y, z), Vector3(0.10, height - 0.035, 0.11), Rect2(), color.darkened(0.12))
		groups[group_key] = true
	match local.y:
		0:
			if is_bed:
				solid.quad(Vector3(key.x, top_y + 0.41, back), Vector3.RIGHT, Vector3.DOWN * 0.58, region)
			else:
				var strip := Rect2(region.position + Vector2(0, 19), Vector2(32, 13))
				solid.quad(Vector3(key.x, top_y, back), Vector3.RIGHT, Vector3.BACK * 0.30, strip)
		1:
			var outset := 0.0 if is_bed else 0.30
			solid.quad(Vector3(key.x, top_y, back + outset), Vector3.RIGHT, Vector3.BACK * (depth - outset), region)
			if is_bed and key.z + 1 < layers.size():
				var cover := tile_at(key + Vector3i(0, 0, 1))
				if cover >= 48 and rule_for(cover).get("projection") == "tabletop":
					solid.quad(Vector3(key.x, top_y + 0.008, back), Vector3.RIGHT, Vector3.BACK * depth, tile_region(cover))
		2:
			var crop := Rect2(region.position, Vector2(32, rule["front_px"]))
			solid.quad(Vector3(key.x, top_y, front.z), Vector3.RIGHT, Vector3.DOWN * height, crop)


func facade_tile(id: int, key: Vector3i) -> bool:
	var record: Dictionary = authored_facade_cells.get(Vector2i(key.x, key.y), {})
	if record.is_empty():
		return false
	var source := XP.rect(record["source"])
	var step := float(record["tile_height"])
	var front := float(record["front"]) + key.z * LAYER_GAP
	face(id, key, Vector3(key.x, (source.end.y - key.y) * step, front), Vector2(1, step),
		Vector3(0.0, source.size.y * step, 0.0))
	return true


func box(batch: Meshes.Batch, corner: Vector3, extent: Vector3, region: Rect2, color: Color,
		profile: Vector3 = Vector3.ZERO) -> void:
	if profile.y <= 0.0:
		profile = Vector3(corner.y, extent.y, 0.0)
	var top := corner + Vector3.UP * extent.y
	var x := Vector3.RIGHT * extent.x
	var z := Vector3.BACK * extent.z
	var dip := Vector3.DOWN * extent.y
	batch.quad(top, x, z, region, color, Rect2(), profile)
	batch.quad(top + z, x, dip, region, color, Rect2(), profile)
	batch.quad(top + x, -x, dip, region, color, Rect2(), profile)
	batch.quad(top, z, dip, region, color, Rect2(), profile)
	batch.quad(top + x + z, -z, dip, region, color, Rect2(), profile)


func build_facade(record: Dictionary) -> void:
	var source := XP.rect(record["source"])
	var front := float(record["front"])
	var depth := float(record["depth"])
	var back := front - depth
	var height := source.size.y * float(record["tile_height"])
	var width := float(source.size.x)
	var left := float(source.position.x)
	var right := left + width
	var body := tile_region(XP.tile_id(record["body_tile"]))
	var color := Color(record["color"])
	var profile := Vector3(0.0, height, 0.0)
	if not record.has("roof"):
		box(volumes, Vector3(left, 0, back), Vector3(width, height, depth - 0.012), Rect2(), color)
		if record.has("floor_tile"):
			var flooring := tile_region(XP.tile_id(record["floor_tile"]))
			for x in range(source.size.x):
				ground.quad(Vector3(left + x, -0.003, front - 0.16), Vector3.RIGHT, Vector3.BACK * (ceilf(front) - front + 0.18), flooring)
		return
	for x in range(source.size.x):
		for y in range(source.size.y):
			var top := (y + 1) * float(record["tile_height"])
			var down := Vector3.DOWN * float(record["tile_height"])
			solid.quad(Vector3(left + x, top, front - 0.017), Vector3.RIGHT, down, body, color, Rect2(), profile)
			solid.quad(Vector3(right - x, top, back), Vector3.LEFT, down, body, color, Rect2(), profile)
	for segment in range(ceili(depth)):
		var span := minf(1.0, depth - segment)
		for y in range(source.size.y):
			var top := (y + 1) * float(record["tile_height"])
			var down := Vector3.DOWN * float(record["tile_height"])
			solid.quad(Vector3(left, top, back + segment), Vector3.BACK * span, down, body, color, Rect2(), profile)
			solid.quad(Vector3(right, top, front - segment), Vector3.FORWARD * span, down, body, color, Rect2(), profile)
	build_roof(record["roof"], Vector3(left, height, back), Vector3(right, height, front))


func build_roof(roof: Dictionary, rear_left: Vector3, front_right: Vector3) -> void:
	var overhang := float(roof["overhang"])
	var peak := rear_left.y + float(roof["height"])
	var midpoint := (rear_left.x + front_right.x) * 0.5
	var ridge := Vector3(midpoint, peak, rear_left.z - overhang)
	var eave := rear_left.y - (peak - rear_left.y) * overhang / (midpoint - rear_left.x)
	var left_eave := Vector3(rear_left.x - overhang, eave, ridge.z)
	var right_eave := Vector3(front_right.x + overhang, eave, ridge.z)
	var span := Vector3.BACK * (front_right.z - ridge.z + overhang)
	var trim := tile_region(XP.tile_id(roof["trim"]))
	var gable := tile_region(XP.tile_id(roof["gable"]))
	for slope in [[left_eave, ridge, roof["left"]], [ridge, right_eave, roof["right"]]]:
		var outer: Vector3 = slope[0]
		var across: Vector3 = slope[1] - slope[0]
		var shingles := tile_region(XP.tile_id(slope[2]))
		var columns := ceili(across.length())
		var rows := ceili(span.length())
		for z in range(rows):
			for x in range(columns):
				var top := outer + across * x / columns + span * z / rows
				solid.quad(top, across / columns, span / rows, shingles)
		var thick := Vector3.DOWN * float(roof["thickness"])
		for x in range(columns):
			var edge := outer + across * x / columns
			solid.quad(edge + span, across / columns, thick, trim, Color("#d9b583"))
			solid.quad(edge + across / columns, -across / columns, thick, trim)
		solid.quad(outer + across + thick, -across, span, shingles, Color("#977a5d"))
	var base_y := rear_left.y - 0.013
	var right := front_right.x
	var left := rear_left.x
	for z in [rear_left.z, front_right.z]:
		var apex := Vector3(midpoint, peak, z)
		var left_base := Vector3(left, base_y, z)
		var right_base := Vector3(right, base_y, z)
		if z == front_right.z:
			solid.triangle(apex, right_base, left_base, gable, Color.WHITE)
		else:
			solid.triangle(apex, left_base, right_base, gable, Color("#b9926a"))
	if roof.has("ridge"):
		var cap := tile_region(XP.tile_id(roof["ridge"]))
		var belt := Rect2(cap.position + Vector2(12, 0), Vector2(8, 32))
		for segment in range(ceili(span.length())):
			var start := ridge + Vector3.BACK * segment
			var length := minf(1.0, span.length() - segment)
			solid.quad(start + Vector3(-0.064, -0.029, 0), Vector3(0.064, 0.060, 0), Vector3.BACK * length, belt)
			solid.quad(start + Vector3(0, 0.031, 0), Vector3(0.064, -0.060, 0), Vector3.BACK * length, belt)
	if roof.has("chimney"):
		var chimney: Dictionary = roof["chimney"]
		var origin := XP.vec3(chimney["position"])
		var dimensions := XP.vec3(chimney["size"])
		var region := tile_region(XP.tile_id(chimney["tile"]))
		var pixels := Rect2(XP.rect(chimney["pixels"]))
		region = Rect2(region.position + pixels.position, pixels.size)
		box(solid, origin, dimensions, region, Color("#b49272"))
		box(solid, origin + Vector3(-0.075, dimensions.y - 0.075, -0.075), Vector3(dimensions.x + 0.15, 0.15, dimensions.z + 0.15), region, Color("#e6c597"))


func is_ground_event(graphic: String) -> bool:
	return graphic in layout.get("ground_event_graphics", [])


func is_event_deck(tile: int) -> bool:
	return tile >= XP.TILESET_START and rules_by_id.get(tile, {}).get("projection") == "deck"


func event_deck_height(cell: Vector2i) -> float:
	# A switched span can join permanent piers, or sit directly over panorama.
	# Never register it as permanent geometry when the page is inactive.
	var level := ground_height(Vector2(cell) + Vector2(0.5, 0.5))
	for side: Vector2i in SIDES:
		level = maxf(level, deck_heights.get(cell + side, level))
	return level + layers.size() * LAYER_GAP


func place_ground_event(sprite: Sprite3D) -> void:
	# XP anchors the full frame at the bottom of its cell, including transparent margins.
	sprite.rotation.x = -PI * 0.5
	sprite.position = Vector3.BACK * (0.5 - sprite.get_item_rect().size.y * sprite.pixel_size * 0.5)
	sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func build_events(pack: Dictionary = {}) -> void:
	var positions: Dictionary = {}
	for definition in layout.get("event_positions", []):
		positions[int(definition["id"])] = definition
	var figures := {}
	for event in map["events"]:
		var page := XP.default_page(event)
		if page.is_empty() or int(page["opacity"]) == 0:
			continue
		var name: String = page["character_name"]
		var cell := Vector2i(event["x"], event["y"])
		if not event_is_visible(event, cell):
			continue
		if not name.is_empty():
			var texture: Texture2D = assets.character(name, int(page["character_hue"]))
			if texture == null:
				continue
			var event_id := int(event["id"])
			var definition: Dictionary = positions.get(event_id, fixture_placement(cell, name))
			var flat := is_ground_event(name)
			var foot := Vector2(cell) + Vector2(0.5, 0.5 if flat else 0.64)
			var anchor := XP.vec3(definition["position"]) if definition.has("position") else actor_surface_point(foot)
			var scale_factor := float(definition.get("scale", 1.0))
			var sprite := XP.sprite(texture, int(page["direction"]), int(page["pattern"]), scale_factor)
			if definition.has("wall_step"):
				fit_wall_event(sprite, definition["wall_step"])
			if flat:
				place_ground_event(sprite)
				XP.set_actor_material(sprite, false, "translucent")
				anchor.y += 0.024
			sprite.modulate.a = float(page["opacity"]) / 255.0
			sprite.alpha_scissor_threshold *= sprite.modulate.a
			sprite.name = "Event%d" % event_id
			figures[event_id] = {"sprite": sprite, "anchor": anchor}
		elif int(page.get("tile_id", 0)) >= XP.TILESET_START:
			place_tile(int(page["tile_id"]), Vector3i(cell.x, cell.y, layers.size()))
	apply_static_composites(figures, pack)
	for figure: Dictionary in figures.values():
		var sprite: Sprite3D = figure["sprite"]
		sprite.position += figure["anchor"]
		add_child(sprite)


func apply_static_composites(figures: Dictionary, pack: Dictionary) -> void:
	var groups := Composites.resolve_static_events(int(map["map_id"]), pack.get("composite_events", []), map["events"])
	for root_id: int in groups:
		var root: Dictionary = figures.get(root_id, {})
		var members: Array = groups[root_id]["members"]
		if root.is_empty() or not members.all(func(member: Dictionary) -> bool: return figures.has(int(member["event_id"]))):
			continue
		var root_sprite: Sprite3D = root["sprite"]
		var sprites: Array[Sprite3D] = [root_sprite]
		XP.set_actor_material(root_sprite, true, "opaque" if root_sprite.modulate.a >= 1.0 else "translucent")
		for member: Dictionary in members:
			var figure: Dictionary = figures[int(member["event_id"])]
			var sprite: Sprite3D = figure["sprite"]
			var offset := Vector2(XP.grid(member["pixel_offset"]))
			XP.place_actor_figure(sprite, Vector3.ZERO, root_sprite.pixel_size, offset)
			XP.set_actor_material(sprite, true, "opaque" if sprite.modulate.a >= 1.0 else "translucent")
			sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			figure["anchor"] = root["anchor"]
			sprites.append(sprite)
		Composites.set_bounds(sprites)


func event_is_visible(event: Dictionary, cell: Vector2i) -> bool:
	if layout["space"] != "interior" or not cutout.has(cell):
		return true
	if is_event_deck(int(XP.default_page(event).get("tile_id", 0))):
		return true
	return layout.get("event_positions", []).any(func(definition: Dictionary) -> bool:
		return int(definition["id"]) == int(event["id"]))


func fit_wall_event(sprite: Sprite3D, step: float) -> void:
	# Match the vertical compression of the painted courses behind this page.
	sprite.scale.y = step
	sprite.position.y = (sprite.position.y + 0.031) * step


func fixture_placement(cell: Vector2i, graphic: String) -> Dictionary:
	if graphic in layout.get("wall_event_graphics", []):
		var wall := wall_support(cell, layers.size())
		if wall.has("step") and wall.has("course_top"):
			return {"position": [cell.x + 0.5, wall["course_top"] - wall["step"], wall["front"] + 0.05],
				"wall_step": wall["step"]}
	if not Spatial.has_word(graphic.to_lower(), ["door", "门", "扉"]):
		return {}
	for offset in [Vector2i.ZERO, Vector2i.UP]:
		if facade_fronts.has(cell + offset):
			var x := cell.x + 0.5
			var front := float(facade_fronts[cell + offset]) + 0.037
			return {"position": [x, ground_height(Vector2(x, front)), front]}
	return {}


func infer_lights() -> void:
	for event in map["events"]:
		var active := XP.default_page(event)
		var kind := Spatial.emitter_kind(event["name"])
		if kind.is_empty():
			for page in event["pages"]:
				kind = Spatial.emitter_kind(page["character_name"])
				if not kind.is_empty():
					break
		if kind.is_empty():
			continue
		var foot := Vector2(event["x"] + 0.5, event["y"] + 0.5)
		var definition := inferred_light(kind, Vector3(foot.x, ground_height(foot) + 0.98, foot.y))
		definition["event_id"] = event["id"]
		definition["enabled"] = not active.is_empty() and (not Spatial.emitter_kind(active["character_name"]).is_empty()
			or not Spatial.emitter_kind(event["name"]).is_empty())
		definition["event_named"] = not Spatial.emitter_kind(event["name"]).is_empty()
		add_inferred_light(definition)
	if not layout.get("lights", []).is_empty():
		return
	for key: Vector3i in surfaces:
		if not Rect2i(Vector2i.ZERO, size).has_point(Vector2i(key.x, key.y)) or key.z >= layers.size():
			continue
		var id := tile_at(key)
		var rule := rule_for(id)
		var kind: String = rule.get("light", "")
		var pixels := Vector2i(16, 15)
		if kind.is_empty():
			if room_geometry != null and furniture_tiles.has(key):
				continue
			if rule["class"] not in ["panel", "prop"] or rule.get("wind", 0.0) > 0.0:
				continue
			pixels = spatial.light_color_pixel(id)
			if pixels.x < 0:
				continue
			kind = "lamp"
		elif rule.has("atlas_rect"):
			var area: Rect2i = rule["atlas_rect"]
			@warning_ignore("integer_division")
			if XP.atlas_coord(id) != area.position + area.size / 2:
				continue
		var surface: Dictionary = surfaces[key]
		var position: Vector3 = surface["top"] + surface["across"] * (pixels.x / 32.0) + surface["down"] * (pixels.y / 32.0)
		var definition := inferred_light(kind, position + Vector3.BACK * 0.14)
		if kind == "lamp":
			definition["emissive"] = [{"cell": [key.x, key.y, key.z], "rects": [[clampi(pixels.x - 3, 0, 26), clampi(pixels.y - 3, 0, 26), 6, 6]]}]
			definition["emission"] = [0.03, 0.28, 0.83]
		elif layout["space"] == "exterior":
			definition["pane_tile"] = id
			definition["emissive"] = [{"cell": [key.x, key.y, key.z], "rects": [[0, 0, 32, 32]]}]
			definition["emission"] = [0, 0.14, 0.67]
		add_inferred_light(definition)


func inferred_light(kind: String, at: Vector3) -> Dictionary:
	var window := kind == "window"
	var indoor: bool = layout["space"] == "interior"
	var light := {"kind": "spot" if window else "omni", "position": [at.x, maxf(at.y, 0.5), at.z],
		"color": "#ffd293" if indoor and window else "#ffb76d", "range": 6.5 if window else 4.3,
		"energy": ([2.6, 0.46, 0.05] if indoor else [0, 0.46, 2.65]) if window else [0.08, 0.4, 1.85],
		"shadow": window and indoor}
	if window:
		light.merge({"direction": [-0.15, -0.69, 1.0], "angle": 30.0, "gobo": true, "beam": indoor})
	return light


func add_inferred_light(definition: Dictionary) -> void:
	if auto_lights.size() >= 18:
		return
	var position := XP.vec3(definition["position"])
	for other in layout.get("lights", []) + auto_lights:
		if position.distance_squared_to(XP.vec3(other["position"])) < 2.1:
			return
	auto_lights.append(definition)


func update_occlusion(screen_position: Vector2, depth: float, radius: float) -> void:
	for material in surface_materials:
		material.set_shader_parameter("reveal_center", Vector3(screen_position.x, screen_position.y, depth))
		material.set_shader_parameter("reveal_radius", radius)


func finish_meshes() -> void:
	var texture := atlas.texture()
	var pixel_material := Meshes.material(texture)
	var surface := ShaderMaterial.new()
	surface.shader = SURFACE
	surface.set_shader_parameter("tiles", texture)
	surface.set_shader_parameter("pixel_normals", true)
	if not peek_batch.indices.is_empty():
		peek_material = ShaderMaterial.new()
		peek_material.shader = SURFACE
		peek_material.set_shader_parameter("tiles", texture)
		peek_material.set_shader_parameter("pixel_normals", true)
		peek_material.set_shader_parameter("peek_enabled", true)
		surface_materials.append(peek_material)
		peek_batch.emit(self, peek_material, atlas.size)
	# Bind all features before the first material assignment to avoid compiling a transient shader.
	atlas.bind_pbr([pixel_material, surface, peek_material])
	ground.emit(self, pixel_material, atlas.size, false)
	if not panorama_ground.indices.is_empty():
		# Panorama cutouts apply to the map underlay, not the continuation of painted ground.
		var slope := surface.duplicate() as ShaderMaterial
		slope.set_shader_parameter("ground_surface", true)
		panorama_ground.emit(self, slope, atlas.size, false)
	surface_materials.append(surface)
	for batch in [solid, volumes]:
		if batch.indices.is_empty():
			continue
		var material := surface
		if batch == volumes:
			material = ShaderMaterial.new()
			material.shader = SURFACE
			surface_materials.append(material)
		batch.emit(self, material, atlas.size if batch == solid else Vector2i.ONE)
	border_canopy_mesh = border_canopies.emit(self, surface, atlas.size)
	for stamp: Dictionary in foliage_stamps.values():
		var instance: MeshInstance3D = stamp["batch"].emit(self, surface, atlas.size)
		if instance != null:
			instance.position = stamp["pivot"]
			instance.set_instance_shader_parameter("canopy", true)
			stamp["instance"] = instance
	set_process(not foliage_stamps.is_empty())
	if not shadows.indices.is_empty():
		shadow_material = ShaderMaterial.new()
		shadow_material.shader = SHADOW
		shadow_material.set_shader_parameter("tiles", texture)
		shadows.emit(self, shadow_material, atlas.size, false)
	if not shadow_overlay.indices.is_empty():
		overlay_material = Meshes.material(texture)
		overlay_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		shadow_overlay.emit(self, overlay_material, atlas.size, false)
	for group: Dictionary in water_groups.values():
		var water_atlas: Meshes.Atlas = group["atlas"]
		var water_material := ShaderMaterial.new()
		water_material.shader = WATER
		var phases := int(group["rule"]["frames"])
		water_material.set_shader_parameter("tiles", water_atlas.texture(phases))
		water_material.set_shader_parameter("phase_width", water_atlas.page_size.x)
		water_material.set_shader_parameter("ripple", float(group["rule"]["ripple"]))
		group["batch"].emit(self, water_material, water_atlas.size, false)
		group["material"] = water_material


func update_peek(yaw: float) -> void:
	if peek_material != null:
		peek_material.set_shader_parameter("peek_yaw", yaw * 0.46)


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var view := camera.global_basis.z
	var tilt := deg_to_rad(24.0) * smoothstep(0.50, 0.84, view.y)
	var tilt_axis := Vector3(view.z, 0, -view.x).normalized()
	if tilt_axis.is_zero_approx():
		return
	var turn := atan2(view.x, view.z)
	# Turn the whole stamp together so a single unbroken face also works in side views.
	var facing := Basis(Vector3.UP, turn)
	var canopy := Basis(tilt_axis, -tilt) * facing
	for stamp: Dictionary in foliage_stamps.values():
		var instance: MeshInstance3D = stamp.get("instance")
		if instance != null:
			instance.basis = canopy


func update_glints(enabled: bool, events: Dictionary = {}) -> void:
	glints.update_hints(enabled, events)


func update_weather(shadow: float, water_color: Color, time: float) -> void:
	if shadow_material != null:
		shadow_material.set_shader_parameter("strength", shadow)
	if overlay_material != null:
		overlay_material.albedo_color.a = shadow
	for group: Dictionary in water_groups.values():
		var water_material: ShaderMaterial = group["material"]
		var water_rule: Dictionary = group["rule"]
		water_material.set_shader_parameter("reflection_tint", water_color)
		var phase := int(time * float(water_rule["fps"])) % int(water_rule["frames"])
		if phase != int(group["phase"]):
			group["phase"] = phase
			water_material.set_shader_parameter("phase", phase)


func emitter_mesh(entries: Array, material: ShaderMaterial, flame: bool) -> MeshInstance3D:
	var batch := Meshes.Batch.new()
	for entry in entries:
		var key := to_key(entry["cell"])
		if not surfaces.has(key):
			push_error("Emissive anchor has no surface at " + str(key))
			continue
		var surface: Dictionary = surfaces[key]
		var across: Vector3 = surface["across"]
		var down: Vector3 = surface["down"]
		for pixels in entry["rects"]:
			var rect := Rect2(XP.rect(pixels))
			var top: Vector3 = surface["top"] + across * (rect.position.x / 32.0) + down * (rect.position.y / 32.0)
			var height := rect.size.y
			if flame and entries.size() > 1:
				height += float(entries[1]["rects"][0][3])
			batch.quad(top + Vector3.BACK * 0.011, across * (rect.size.x / 32.0), down * (height / 32.0), Rect2(Vector2.ZERO, Vector2.ONE))
		if flame:
			break
	return batch.emit(self, material, Vector2i.ONE, false)
