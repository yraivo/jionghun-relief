extends RefCounted

const XP = preload("res://xp_assets.gd")
const CARDINAL := [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]
const BUILDING_MODES := ["building_wall", "gable", "roof_slope"]
const SURFACE_OBJECT_MODES := ["stack", "furniture", "rail", "band", "planter", "low_box"]
const L1_LIBRARY := "res://../packs/shared_l1/rtp_autotiles.json"
static var shared_autotiles: Dictionary
var asset_profiles: Dictionary = {}

var assets: XP
var size: Vector2i
var layers: Array
var passage: Array
var foliage_cache: Dictionary = {}
var luminous_cache: Dictionary = {}
var slot_profiles: Dictionary = {}


func _init(source: XP) -> void:
	assets = source
	size = Vector2i(source.map_data["width"], source.map_data["height"])
	layers = source.map_data["cells"]["tile_ids"]
	passage = source.map_data["cells"]["passage_mask"]


func map_layout(tileset: Dictionary, authored: Dictionary) -> Dictionary:
	var interior := is_interior(tileset)
	var spawn := walkable_center(tileset)
	var start: Variant = assets.map_data.get("player_start")
	if start is Dictionary and int(start["map_id"]) == int(assets.map_data["map_id"]):
		spawn = Vector2i(start["x"], start["y"])
	var target := Vector2(spawn) + Vector2(0.5, 0.5)
	var short_side := mini(size.x, size.y)
	var camera := {"target": [target.x, 0.85, target.y - 0.7],
		"distance": clampf(8.0 + short_side * 0.55, 13.5, 22.0) if interior else clampf(16.0 + short_side * 0.34, 20.0, 28.0)}
	var result := {"space": "interior" if interior else "exterior", "spawn": [spawn.x, spawn.y], "camera": camera}
	if not interior and tileset.has("base_tile"):
		result["base_tile"] = tileset["base_tile"]
	# Preserve authored stage settings, including special_stage, sky_void and skip_elevation_solver.
	result.merge(authored, true)
	return result


static func is_karin_stage(map_data: Dictionary, layout: Dictionary) -> bool:
	return str(layout.get("special_stage", "")) == "karin_tower" \
		or (int(map_data.get("map_id", 0)) == 116 and str(map_data.get("tileset", {}).get("name", "")).contains("加林塔"))


func is_interior(tileset: Dictionary) -> bool:
	if tileset.has("space"):
		return tileset["space"] == "interior"
	var info: Dictionary = assets.map_data["tileset"]
	var name := (str(info["name"]) + " " + str(info["image_name"])).to_lower()
	if has_word(name, ["室内", "★内", "内 ", "indoor", "interior"]):
		return true
	if has_word(name, ["室外", "外 ", "outdoor", "exterior", "forest", "grassland", "field", "ocean", "树林"]):
		return false
	if has_word(name, ["room", "house", "inn", "cave", "dungeon", "cabin", "山洞", "洞窟", "洞穴", "迷宫", "迷宮"]):
		return true
	var edge := 0
	var enclosed := 0
	for y in range(size.y):
		for x in range(size.x):
			if x not in [0, size.x - 1] and y not in [0, size.y - 1]:
				continue
			edge += 1
			var id := int(layers[0][y][x])
			if id < 48 or (int(passage[y][x]) & 15) == 15 or dark_tile(id):
				enclosed += 1
	return enclosed >= edge * (0.73 if size.x * size.y < 1100 else 0.92)


func dark_tile(id: int) -> bool:
	var image := assets.tile(id)
	if image == null:
		return true
	for point in [Vector2i(8, 8), Vector2i(24, 8), Vector2i(16, 16), Vector2i(8, 24), Vector2i(24, 24)]:
		var pixel := image.get_pixelv(point)
		if pixel.a > 0.5 and pixel.v > 0.25:
			return false
	return true


func walkable_center(tileset: Dictionary = {}) -> Vector2i:
	var sill_slots := {}
	for record: Dictionary in tileset.get("autotiles", []):
		if record.get("projection") == "sill":
			sill_slots[int(record["slot"])] = true
	var center := Vector2(size - Vector2i.ONE) * 0.5
	var best := Vector2i(center)
	var score := INF
	for y in range(size.y):
		for x in range(size.x):
			var base := int(layers[0][y][x])
			if base < 48 or (int(passage[y][x]) & 15) == 15 or dark_tile(base):
				continue
			@warning_ignore("integer_division")
			if base < XP.TILESET_START and (sill_slots.has(base / 48)
					or has_word(str(assets.tile_info.get(base, {}).get("image_name", "")).to_lower(), ["wall", "墙"])):
				continue
			var cell := Vector2i(x, y)
			var distance := Vector2(cell).distance_squared_to(center)
			if distance < score:
				score = distance
				best = cell
	return best


func autotile_rule(id: int, info: Dictionary) -> Dictionary:
	var name := str(info.get("image_name", "")).to_lower()
	var frames := int(info.get("animation_frames", 1))
	if has_word(name, ["shadow", "影子", "阴影", "陰影"]):
		return {"class": "baked_shadow"}
	if has_word(name, ["water", "ocean", "river", "pool", "湖", "瀑布", "流水", "海面"]) or (frames > 1 and blue_water(id)):
		return {"class": "water", "frames": frames, "fps": 5.0, "ripple": 0.044}
	if has_word(name, ["wall", "undulation", "cliff", "墙", "城壁", "崖"]):
		return {"class": "mass", "projection": "terrain", "height": 0.56, "color": "#807261"}
	return {"class": "ground"}


func resolved_autotile(id: int, info: Dictionary, tileset: Dictionary, authored: Dictionary) -> Dictionary:
	var shared := shared_autotile(id, info)
	# A known asset replaces the heuristic profile as a whole; L2 can then refine it.
	var result := shared.duplicate(true)
	if result.is_empty():
		result = autotile_rule(id, info) if tileset.is_empty() else tileset.duplicate(true)
	if tileset.has("class") and tileset["class"] != result.get("class") and not tileset.has("projection"):
		result.erase("projection")
	if result.get("projection") != tileset.get("projection", result.get("projection")):
		result.erase("side_rows")
	result.merge(tileset, true)
	if shared.has("side_rows") and result.get("projection") == "terrain" and not tileset.get("override_shared", false):
		if float(result.get("height", 0.0)) < float(shared["height"]):
			result["height"] = shared["height"]
		if not tileset.has("side") or int(tileset["side"]["pixels"][3]) < 32:
			result["side_rows"] = shared["side_rows"]
		else:
			result.erase("side_rows")
	elif tileset.has("side"):
		result.erase("side_rows")
	if authored.has("side"):
		result.erase("side_rows")
	result.merge(authored, true)
	result["slot"] = int(info.get("slot", tileset.get("slot", authored.get("slot", 0))))
	if str(info.get("image_name", "")).begins_with("Plants-Grass-CutGreen") and result["class"] == "ground":
		result["soft_edge"] = 7.0
	if result["class"] == "water":
		result["frames"] = int(result.get("frames", info.get("animation_frames", 1)))
	return result


func atlas_assemblies() -> Array:
	# Older tileset packs omit these atlas courses. Identify the sheet, then use
	# atlas offsets and painted cells to recover instances on every map using it.
	var sheet := str(assets.map_data["tileset"].get("image_path", "")).get_file()
	match sheet:
		"0-通用房间.png":
			return [
				{"class": "prop", "projection": "counter", "automatic_furniture": true, "rects": [[0, 6, 5, 3]], "height": 0.84,
					"color": "#69472e"},
				{"class": "prop", "projection": "seat", "rects": [[0, 287, 3, 2]], "height": 0.48},
				{"class": "prop", "projection": "seat", "rects": [[0, 289, 3, 2]], "height": 0.48, "backward": true},
				{"class": "prop", "projection": "coffee_table", "rects": [[4, 149, 3, 2]], "height": 0.43},
				{"class": "prop", "projection": "stack", "rects": [[0, 259, 2, 3]], "scale": 0.62},
				{"class": "prop", "projection": "stack", "rects": [[4, 262, 1, 2]], "scale": 0.65},
				{"class": "prop", "projection": "stack", "rects": [[6, 138, 2, 3]], "scale": 0.59},
				{"class": "prop", "projection": "stack", "rects": [[6, 134, 1, 2]], "scale": 0.72,
					"foot_px": 30, "light": "lamp"},
				{"class": "prop", "projection": "stack", "rects": [[1, 209, 1, 2]], "scale": 0.46,
					"foot_px": 24, "light": "lamp"},
			]
		"0-杜王町.png":
			return [
				{"class": "panel", "projection": "stack", "rects": [[0, 48, 1, 4]], "foot_px": 30,
					"painted_foot": true, "scale": 0.67, "light": "lamp", "post": true},
				{"class": "panel", "projection": "stack", "rects": [[0, 102, 1, 4]], "foot_px": 31,
					"scale": 0.68, "light": "lamp", "painted_foot": true, "glow_base": true, "post": true,
					"aliases": [{"coord": [2, 103], "as": [0, 105]}]},
			]
	return []


func shared_autotile(id: int, info: Dictionary) -> Dictionary:
	if shared_autotiles.is_empty():
		var library := L1_LIBRARY if OS.has_feature("editor") else OS.get_executable_path().get_base_dir().get_base_dir().path_join("packs/shared_l1/rtp_autotiles.json")
		shared_autotiles = XP.read_json(library)
	if int(shared_autotiles.get("version", 0)) != 1:
		return {}
	var relative := str(info.get("image_path", ""))
	if relative.is_empty():
		return {}
	if not slot_profiles.has(relative):
		var path := assets.game_dir.path_join(relative).simplify_path()
		if not path.begins_with(assets.game_dir + "/") or not FileAccess.file_exists(path):
			return {}
		if not asset_profiles.has(path):
			asset_profiles[path] = shared_autotiles["images"].get(FileAccess.get_sha256(path), "")
		slot_profiles[relative] = asset_profiles[path]
	var profile: String = slot_profiles[relative]
	if profile.is_empty():
		var image := assets.tile(id)
		if image == null:
			return {}
		var rgba := image.get_data()
		for alpha in range(3, rgba.size(), 4):
			if rgba[alpha] == 0:
				rgba[alpha - 3] = 0
				rgba[alpha - 2] = 0
				rgba[alpha - 1] = 0
		var digest := HashingContext.new()
		digest.start(HashingContext.HASH_SHA256)
		digest.update(rgba)
		profile = shared_autotiles["cells"].get(digest.finish().hex_encode(), "")
	return shared_autotiles["rules"].get(profile, {})


func blue_water(id: int) -> bool:
	var image := assets.tile(id)
	if image == null:
		return false
	var count := 0
	for y in range(4, 32, 8):
		for x in range(4, 32, 8):
			var pixel := image.get_pixel(x, y)
			count += int(pixel.a > 0.6 and pixel.b > pixel.r * 1.19 and pixel.g > pixel.r * 1.14)
	return count >= 7


func foliage(id: int) -> bool:
	if foliage_cache.has(id):
		return foliage_cache[id]
	var image := assets.tile(id)
	var opaque := 0
	var leaves := 0
	if image != null:
		for y in range(2, 32, 4):
			for x in range(2, 32, 4):
				var pixel := image.get_pixel(x, y)
				if pixel.a > 0.55:
					opaque += 1
					leaves += int(pixel.g > pixel.r * 1.12 and pixel.g > pixel.b * 1.22 and pixel.g > 0.27)
	foliage_cache[id] = leaves > 2 and leaves >= opaque * 0.49
	return foliage_cache[id]


func light_color_pixel(id: int) -> Vector2i:
	if luminous_cache.has(id):
		return luminous_cache[id]
	var image := assets.tile(id)
	var center := Vector2i.ZERO
	var warm := 0
	var dark := 0
	if image != null:
		for y in range(1, 32, 2):
			for x in range(1, 32, 2):
				var pixel := image.get_pixel(x, y)
				if pixel.a < 0.8:
					continue
				dark += int(pixel.v < 0.49)
				if pixel.r > 0.95 and pixel.g > 0.70 and pixel.b < 0.42:
					center += Vector2i(x, y)
					warm += 1
	luminous_cache[id] = Vector2i(Vector2(center) / warm) if warm >= 3 and warm <= 26 and dark >= 9 else Vector2i(-1, -1)
	return luminous_cache[id]


func connected_stacks(candidates: Dictionary) -> Dictionary:
	var resolved := {}
	var visited := {}
	for seed: Vector3i in candidates:
		if visited.has(seed):
			continue
		var group: Array[Vector3i] = [seed]
		visited[seed] = true
		var cursor := 0
		var roof_row := -1
		var repeated_course := -1
		var bottom := seed.y
		var top := seed.y
		var left := seed.x
		var right := seed.x
		var greenery := false
		var has_object := false
		var is_facade := false
		var front_layer := seed.z
		var body_count := 0
		var wall_rows := {}
		while cursor < group.size():
			var key := group[cursor]
			cursor += 1
			var part: Dictionary = candidates[key]
			var facade: bool = part["facade"]
			is_facade = is_facade or facade
			has_object = has_object or not part.get("ground", false)
			body_count += int(part.get("body", false))
			if facade and part["roof"]:
				roof_row = maxi(roof_row, key.y)
			if part.get("body", false) and part["priority"] > 0:
				var above: Dictionary = candidates.get(key + Vector3i(0, -1, 0), {})
				if above.get("id", -1) == part["id"]:
					repeated_course = maxi(repeated_course, key.y)
			if part["wall"]:
				wall_rows[key.x] = maxi(int(wall_rows.get(key.x, -1)), key.y)
			bottom = maxi(bottom, key.y)
			top = mini(top, key.y)
			left = mini(left, key.x)
			right = maxi(right, key.x)
			front_layer = maxi(front_layer, key.z)
			greenery = greenery or (not facade and foliage(part["id"]))
			for direction in [Vector2i.ZERO] + CARDINAL:
				for layer in range(layers.size()):
					var next := Vector3i(key.x + direction.x, key.y + direction.y, layer)
					if visited.has(next) or not candidates.has(next):
						continue
					if joins(part, candidates[next], direction) and (direction != Vector2i.ZERO
							or not (part.get("floor_object", false) and candidates[next].get("floor_object", false))
							or part["id"] == candidates[next]["id"]):
						visited[next] = true
						group.append(next)
		if not has_object or (group.size() == 1 and not is_facade):
			continue
		var foot := 0.0
		for key in group:
			if key.y == bottom:
				foot = maxf(foot, float(candidates[key].get("foot", 32)) / XP.TILE)
		var masonry := body_count >= 6 and right - left >= 2 and bottom - top >= 2
		var record := {"top": top, "bottom": bottom, "center": (left + right + 1.0) * 0.5,
			"roof_row": roof_row, "wall_rows": wall_rows, "facade": is_facade,
			"masonry": masonry, "roof_course": repeated_course if masonry and repeated_course <= bottom - 3 else -1,
			"layer": front_layer, "foot": 1.0 if is_facade else foot, "wind": 0.042 if greenery else 0.0}
		for key in group:
			resolved[key] = record
	return resolved


static func joins(first: Dictionary, next: Dictionary, direction: Vector2i) -> bool:
	var offset := XP.atlas_coord(next["id"]) - XP.atlas_coord(first["id"])
	if first["facade"] or next["facade"]:
		return first["facade"] and next["facade"]
	if direction != Vector2i.ZERO and offset == direction:
		return true
	return direction == Vector2i.ZERO and not first.get("ground", false) and not next.get("ground", false)


static func stamp_origin(key: Vector3i, id: int, rule: Dictionary) -> Vector2i:
	var area: Rect2i = rule["atlas_rect"]
	var atlas_cell: Vector2i = rule.get("atlas_alias", XP.atlas_coord(id))
	return Vector2i(key.x, key.y) - (atlas_cell - area.position)


func passage_open(cell: Vector2i, next: Vector2i) -> bool:
	var bounds := Rect2i(Vector2i.ZERO, size)
	if not bounds.has_point(cell) or not bounds.has_point(next):
		return false
	var direction := [Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP].find(next - cell)
	return direction >= 0 and not (int(passage[cell.y][cell.x]) & (1 << direction)) \
		and not (int(passage[next.y][next.x]) & (1 << (3 - direction)))


func has_indoor_stair_art() -> bool:
	return str(assets.map_data["tileset"].get("image_path", "")).get_file() == "0-通用房间.png"


func match_tiles(origin: Vector2i, pattern: Array, reserved: Dictionary = {}) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	var bounds := Rect2i(Vector2i.ZERO, size)
	for y in range(pattern.size()):
		for x in range(pattern[y].size()):
			var cell := origin + Vector2i(x, y)
			if not bounds.has_point(cell):
				return []
			var found := false
			var expected: Variant = pattern[y][x]
			var ids: Array = expected if expected is Array else [int(expected)]
			for layer in range(layers.size() - 1, -1, -1):
				var key := Vector3i(cell.x, cell.y, layer)
				if int(layers[layer][cell.y][cell.x]) in ids and not reserved.has(key):
					keys.append(key)
					found = true
					break
			if not found:
				return []
	return keys


func volumetric_furniture(reserved: Dictionary, authored_models: Array = []) -> Array[Dictionary]:
	var sheet := str(assets.map_data["tileset"].get("image_path", ""))
	var reference_path := sheet.get_base_dir().path_join("0-通用房间.png")
	var result: Array[Dictionary] = []
	if not FileAccess.file_exists(assets.game_dir.path_join(reference_path)):
		return result
	var reference := assets.load_image(reference_path)
	if reference == null:
		return result
	var aliases := {}
	var source_tiles := {}
	if sheet != reference_path:
		for id: int in assets.tile_info:
			if id >= XP.TILESET_START:
				var image := assets.tile(id)
				if image != null:
					var rgba := furniture_signature(image)
					if not source_tiles.has(rgba):
						source_tiles[rgba] = []
					source_tiles[rgba].append(id)
	var claims := {}
	for template: Dictionary in furniture_templates():
		if template.get("opt_in", false) and not authored_models.has(template["name"]):
			continue
		var pattern: Array = []
		var optional: Array = template.get("left_course", [])
		for row: Array in template["pattern"] + optional:
			for id: int in row:
				if not aliases.has(id):
					var crop := Rect2i(XP.atlas_coord(id) * XP.TILE, Vector2i.ONE * XP.TILE)
					aliases[id] = [id] if sheet == reference_path else source_tiles.get(furniture_signature(reference.get_region(crop)), [])
		for row: Array in template["pattern"]:
			pattern.append(row.map(func(id: int) -> Array: return aliases[id]))
		if pattern[0][0].is_empty():
			continue
		for y in range(size.y - pattern.size() + 1):
			for x in range(size.x - pattern[0].size() + 1):
				var origin := Vector2i(x, y)
				var keys := match_tiles(origin, pattern, reserved)
				if keys.is_empty():
					continue
				var model := template
				if not optional.is_empty():
					var course := optional.map(func(row: Array) -> Array: return [aliases[row[0]]])
					var extra := match_tiles(origin + Vector2i.LEFT, course, reserved)
					if not extra.is_empty():
						keys.append_array(extra)
						model = template.merged(template["extended"], true)
				result.append({"origin": origin, "keys": keys, "model": model, "source": reference})
				for key in keys:
					claims[key] = int(claims.get(key, 0)) + 1
	return result.filter(func(instance: Dictionary) -> bool:
		for key: Vector3i in instance["keys"]:
			if claims[key] > 1:
				push_warning("Ambiguous furniture on map %s at %s" % [assets.map_data["map_id"], key])
				return false
		return true)


static func furniture_signature(image: Image) -> PackedByteArray:
	var rgba := image.get_data()
	for alpha in range(3, rgba.size(), 4):
		if rgba[alpha] == 0:
			rgba[alpha - 3] = 0
			rgba[alpha - 2] = 0
			rgba[alpha - 1] = 0
	return rgba


static func furniture_templates() -> Array[Dictionary]:
	var wood := "#705038"
	var blue := "#306582"
	return [
		{"name": "bookcase", "atlas": [0, 206], "pattern": [[2032, 2033], [2040, 2041], [2048, 2049]],
			"boxes": [
				furniture_box("cabinet", [0.12, 0, 2.12], [1.88, 1.82, 2.91], "#634945",
					[5, 14, 54, 31], [5, 47, 54, 48], [6, 14, 43, 23]),
			]},
		{"name": "canopy_bed", "atlas": [2, 203], "pattern": [[2010, 2011], [2018, 2019], [2026, 2027]],
			"boxes": [
				furniture_box("frame", [0.07, 0.14, 0.56], [1.93, 0.30, 2.91], wood),
				furniture_box("mattress", [0.15, 0.30, 0.66], [1.85, 0.54, 2.84], "#e2ddd3",
					[24, 55, 16, 24], [19, 78, 26, 15], [19, 78, 26, 15]),
				furniture_box("headboard", [0.07, 0.14, 0.43], [1.93, 0.93, 0.62], wood,
					[6, 15, 51, 8], [8, 17, 48, 24]),
				furniture_box("canopy", [0.02, 1.69, 0.39], [1.98, 1.86, 2.91], wood,
					[1, 3, 62, 42], [1, 40, 62, 8], [1, 40, 62, 8]),
				furniture_box("post", [0.08, 0, 0.48], [0.19, 1.70, 0.59], wood),
				furniture_box("post", [1.81, 0, 0.48], [1.92, 1.70, 0.59], wood),
				furniture_box("post", [0.08, 0, 2.77], [0.19, 1.70, 2.88], wood),
				furniture_box("post", [1.81, 0, 2.77], [1.92, 1.70, 2.88], wood),
			],
			"overlays": [
				{"at": [0.08, 1.69, 2.893], "across": [0.70, 0, 0], "down": [0, -1.36, 0], "pixels": [1, 48, 23, 46], "curtain": true},
				{"at": [1.22, 1.69, 2.893], "across": [0.70, 0, 0], "down": [0, -1.36, 0], "pixels": [39, 48, 23, 46], "curtain": true},
			]},
		{"name": "upright_piano", "atlas": [6, 18], "pattern": [[534, 535], [542, 543]],
			"boxes": [
				furniture_box("cabinet", [0.31, 0, 0.78], [1.69, 1.35, 1.30], "#483633",
					[1, 2, 41, 11], [], [37, 15, 4, 17]),
				furniture_box("music_desk", [0.31, 0.74, 1.29], [1.69, 1.29, 1.38], "#483633",
					[], [1, 15, 41, 17]),
				furniture_box("front_panel", [0.31, 0.03, 1.29], [1.69, 0.58, 1.38], "#483633",
					[], [1, 43, 41, 10]),
				furniture_box("keyboard", [0.35, 0.58, 1.38], [1.65, 0.74, 1.60], "#4b3833",
					[1, 34, 40, 7], [1, 41, 40, 4]),
			],
			"left_course": [[533], [541]],
			"extended": {"atlas": [5, 18], "boxes": [
				furniture_box("music_desk", [-0.34, 0.74, 1.26], [1.34, 1.34, 1.38], "#483633",
					[], [21, 15, 54, 17]),
				furniture_box("front_panel", [-0.34, 0.03, 1.26], [1.34, 0.58, 1.38], "#483633",
					[], [21, 43, 54, 12]),
				furniture_box("cabinet", [-0.34, 0, 0.78], [1.34, 1.35, 1.37], "#483633",
					[22, 2, 52, 11], [], [70, 15, 4, 17]),
				furniture_box("keyboard", [-0.19, 0.58, 1.37], [1.19, 0.74, 1.59], "#4b3833",
					[26, 33, 44, 7], [26, 40, 44, 3]),
			]}},
		sofa_template(false, blue),
		sofa_template(true, blue),
		{"name": "forward_vanity", "opt_in": true, "atlas": [7, 107], "pattern": [[1247], [1255]],
			"boxes": [
				furniture_box("drawers", [0.10, 0.54, 0.98], [0.90, 0.86, 1.53], "#805436",
					[3, 32, 25, 10], [3, 39, 25, 10]),
				furniture_box("leg", [0.12, 0.0, 1.34], [0.22, 0.58, 1.46], wood),
				furniture_box("leg", [0.78, 0.0, 1.34], [0.88, 0.58, 1.46], wood),
				furniture_box("stool", [0.32, 0.11, 1.59], [0.69, 0.29, 1.89], blue,
					[11, 50, 11, 6], [11, 54, 11, 6]),
				furniture_box("stool_base", [0.37, 0.0, 1.64], [0.64, 0.15, 1.84], wood),
			],
			"overlays": [{"at": [0.04, 1.83, 1.02], "across": [0.92, 0, 0], "down": [0, -1.00, 0],
				"pixels": [0, 0, 32, 32]}]},
		{"name": "cropped_table", "atlas": [4, 39], "pattern": [[700, 702], [708, 710], [708, 710]],
			"support": 0.84,
			"boxes": [
				furniture_box("tabletop", [0.03, 0.66, 0.07], [1.97, 0.84, 2.90], "#e6e8e4",
					[6, 17, 84, 47], [6, 66, 84, 12], [6, 66, 84, 12]),
				furniture_box("leg", [0.14, 0, 0.18], [0.29, 0.68, 0.34], wood),
				furniture_box("leg", [1.71, 0, 0.18], [1.86, 0.68, 0.34], wood),
				furniture_box("leg", [0.14, 0, 2.63], [0.29, 0.68, 2.79], wood),
				furniture_box("leg", [1.71, 0, 2.63], [1.86, 0.68, 2.79], wood),
			]},
	]


static func furniture_box(name: String, low: Array, high: Array, color: String,
		top: Array = [], front: Array = [], side: Array = []) -> Dictionary:
	return {"name": name, "bounds": AABB(XP.vec3(low), XP.vec3(high) - XP.vec3(low)),
		"color": Color(color), "top": top, "front": front, "side": side}


static func sofa_template(mirror: bool, color: String) -> Dictionary:
	var col := 1 if mirror else 0
	return {"name": "side_sofa", "atlas": [4 + col, 131], "pattern": [[1436 + col], [1444 + col], [1452 + col]],
		"mirror": mirror, "boxes": [
			furniture_box("base", [0.06, 0.11, 0.17], [0.94, 0.33, 2.83], "#25485e"),
			furniture_box("seat", [0.15, 0.33, 0.17], [0.94, 0.45, 2.83], color, [10, 32, 15, 42]),
			furniture_box("backrest", [0.05, 0.11, 0.17], [0.23, 0.92, 2.83], color,
				[6, 27, 4, 48], [], [10, 35, 17, 32]),
			furniture_box("armrest", [0.22, 0.45, 0.17], [0.91, 0.66, 0.37], color, [10, 25, 16, 7]),
			furniture_box("armrest", [0.22, 0.45, 2.63], [0.91, 0.66, 2.83], color, [10, 69, 16, 7]),
			furniture_box("feet", [0.10, 0, 0.22], [0.88, 0.11, 0.38], "#503a2c"),
			furniture_box("feet", [0.10, 0, 2.62], [0.88, 0.11, 2.78], "#503a2c"),
		]}


static func stands_on_surface(rule: Dictionary) -> bool:
	var mode: String = rule.get("projection", "")
	return mode in SURFACE_OBJECT_MODES or (mode.is_empty() and rule["class"] in ["prop", "billboard"])


static func building_columns(cells: Dictionary, bounds: Vector2i) -> Dictionary:
	var columns := {}
	for x in range(bounds.x):
		var spans: Array[Dictionary] = []
		var span: Dictionary = {}
		for y in range(bounds.y - 1, -1, -1):
			var cell := Vector2i(x, y)
			if not cells.has(cell):
				span = {}
				continue
			var part: Dictionary = cells[cell]
			var roof: bool = part["rule"]["projection"] == "roof_slope"
			if span.is_empty() or (not roof and not span["roof"].is_empty()):
				span = {"x": x, "front_row": y, "back_row": y, "wall": [], "roof": []}
				spans.append(span)
			span["back_row"] = y
			span["roof" if roof else "wall"].append(part)
			if part["rule"].get("projection") == "building_wall" and part["rule"].has("height") and part["rule"].has("wall_edge"):
				span = {}
		if not spans.is_empty():
			columns[x] = spans
	return columns


static func is_bridge_deck(info: Dictionary, rule: Dictionary, spans_gap: bool) -> bool:
	return spans_gap and int(info.get("priority", 1)) == 0 and (int(info.get("passage", 15)) & 15) != 15 \
		and rule.get("projection", "") == "" and rule["class"] in ["ground", "prop"]


static func has_word(name: String, words: Array) -> bool:
	for word in words:
		if str(word) in name:
			return true
	return false


static func emitter_kind(name: String) -> String:
	name = name.to_lower()
	if has_word(name, ["window", "窗", "窓"]):
		return "window"
	if has_word(name, ["torch", "candle", "lamp", "lantern", "campfire", "brazier", "火把", "火炬", "篝火", "壁炉", "灯笼", "烛", "燭", "街灯", "路灯"]):
		return "lamp"
	return ""
