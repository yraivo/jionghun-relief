extends RefCounted
## Opt-in XP room reconstruction. Derive outlines from the source's complete
## set of shapes; a wall cap is not a terrain height or a collision override.
const XP = preload("res://xp_assets.gd")

var slots := {}
var columns := {}
var mounts := {}
var flights: Array[Vector2i] = []


# XP can paint a gallery over a single continuous wall stamp. A platform
# between two authored courses supplies the two floor levels and the actual
# depth of the walkway. Claim the stamps before automatic facade grouping.
static func build_galleries(w) -> void:
	for platform: Dictionary in w.layout.get("platforms", []):
		var deck := XP.rect(platform["rect"])
		var height := float(platform["height"])
		var bounds := Rect2i(Vector2i.ZERO, w.size)
		if not bounds.encloses(deck) or w.layers.size() < 2 or height <= 0.0:
			continue
		var rear := {}
		var front := {}
		for wall: Dictionary in w.layout.get("indoor_wall_sections", []):
			var area := XP.rect(wall["rect"])
			if not bounds.encloses(area) or area.position.x < deck.position.x or area.end.x > deck.end.x:
				continue
			if area.end.y == deck.position.y and area.size.x == deck.size.x:
				rear = wall
			elif area.position.y == deck.end.y and is_equal_approx(wall["height"], height):
				front = wall
		if rear.is_empty() or front.is_empty():
			continue
		var mesh_id: int = w.layers[1][deck.position.y][deck.get_center().x]
		var mesh: Rect2 = w.tile_region(mesh_id)
		if not mesh.has_area() or w.base_id < XP.TILESET_START:
			continue
		var lower := XP.rect(front["rect"])
		var side := XP.atlas_coord(w.layers[0][lower.position.y][lower.position.x])
		var support := platform.merged({"side_tile": [side.x, side.y]})
		gallery_wall(w, deck, XP.rect(rear["rect"]), height, rear["height"])
		gallery_wall(w, deck, lower, 0.0, height)
		for y in range(deck.position.y, deck.end.y):
			for x in range(deck.position.x, deck.end.x):
				var cell := Vector2i(x, y)
				if w.stair_cells.has(cell):
					continue
				w.platform_cells[cell] = support
				w.authored_tiles[Vector3i(x, y, 0)] = true
				w.ground.quad(Vector3(x, height, y), Vector3.RIGHT, Vector3.BACK, mesh)
				# The front strip includes the rail and its shadow below the lip.
				var edge := Vector3i(x, y, 1)
				var id: int = w.tile_at(edge)
				if y == deck.end.y - 1 and id >= XP.TILESET_START:
					w.authored_tiles[edge] = true
					w.face(id, edge, Vector3(x, height + 0.55, deck.end.y + 0.04), Vector2(1, 0.78))
		for stair: Dictionary in w.layout.get("stairs", []):
			var run := XP.rect(stair["rect"])
			if not bounds.encloses(run) or not deck.has_point(run.position) or run.end.x > deck.end.x \
					or run.end.y <= deck.end.y or not is_equal_approx(float(stair["height"]), height):
				continue
			# A painted stair overlay must own the treads even when the
			# tileset also uses these pieces as flat floor trim.
			for y in range(run.position.y, run.end.y):
				for x in range(run.position.x, run.end.x):
					var step: Dictionary = w.stair_cells[Vector2i(x, y)]
					for z in range(w.layers.size() - 1, 0, -1):
						var key := Vector3i(x, y, z)
						if w.tile_at(key) >= XP.TILESET_START:
							step["key"] = key
							step["full_width"] = true
							break


static func gallery_wall(w, deck: Rect2i, area: Rect2i, base: float, height: float) -> void:
	var step := height / area.size.y
	var depth := deck.end.y if base == 0.0 else deck.position.y
	var floor_uv: Rect2 = w.tile_region(w.base_id)
	for y in range(area.position.y, area.end.y):
		for x in range(deck.position.x, deck.end.x):
			var top := Vector3(x, base + (area.end.y - y) * step, depth + 0.01)
			if base == 0.0:
				if w.stair_cells.has(Vector2i(x, y)):
					continue
				# The wall now stands at the platform edge. Continue the
				# lower floor through the rows used to paint its front.
				w.ground.quad(Vector3(x, base, y), Vector3.RIGHT, Vector3.BACK, floor_uv)
				if x < area.position.x or x >= area.end.x:
					# At the returns XP overlays side aisles on the same
					# wall. Keep the aisles flat and repeat only the end pier.
					var pier := Vector3i(x, y, 0)
					var source_x := clampi(x, area.position.x, area.end.x - 1)
					w.authored_tiles[pier] = true
					w.face(w.layers[0][y][source_x], pier, top, Vector2(1, step))
					continue
			for z in w.layers.size():
				var key := Vector3i(x, y, z)
				var id: int = w.tile_at(key)
				if id < XP.TILESET_START:
					continue
				w.authored_tiles[key] = true
				w.face(id, key, top + Vector3.BACK * (0.01 * z), Vector2(1, step))


static func boundary_slots(used: Array, base: Array, explicit: Dictionary, overrides: Dictionary) -> Dictionary:
	var candidates := {}
	var excluded := {}
	for info: Dictionary in used:
		var id := int(info["tile_id"])
		if id < 48 or id >= XP.TILESET_START:
			continue
		var slot := int(id / 48)
		if explicit.has(slot) or overrides.has(slot) or int(info["priority"]) != 5:
			excluded[slot] = true
			continue
		var passage := int(info["passage"])
		# Require both the traversable lip and solid core of an XP outline.
		# This is a data signature, not a new passage bit.
		if passage == 16 or passage == 31:
			candidates[slot] = int(candidates.get(slot, 0)) | (1 if passage == 16 else 2)
		else:
			excluded[slot] = true
	var found := {}
	for row: Array in base:
		for id in row:
			var slot := int(id / 48)
			if candidates.get(slot) == 3 and not excluded.has(slot):
				found[slot] = true
	return found


func configure(world) -> void:
	slots = boundary_slots(world.map["used_tiles"], world.layers[0], world.rules_by_slot, world.map_rules_by_slot)
	for slot: int in slots:
		world.map_rules_by_slot[slot] = {"class": "wall", "projection": "sill", "height": 0.3, "color": "#76645c"}


func is_border(id: int) -> bool:
	return id >= 48 and id < XP.TILESET_START and slots.has(int(id / 48))


func find_columns(world) -> void:
	if slots.is_empty() or not world.layout.get("facades", []).is_empty():
		return
	# Some sheets have a third masonry row. Only accept a continuation
	# in the same atlas column, stopping before the first floor.
	for cell: Vector2i in world.auto_indoor_walls.keys():
		if cell.y == 0 or not is_border(int(world.layers[0][cell.y-1][cell.x])):
			continue
		var rows := 1
		if world.auto_indoor_walls.has(cell + Vector2i.DOWN):
			rows = 2
			if cell.y + 2 < world.size.y:
				var id := int(world.layers[0][cell.y+2][cell.x])
				var prev := int(world.layers[0][cell.y+1][cell.x])
				var info: Dictionary = world.assets.tile_info.get(id, {})
				if id == prev + 8 and not world.rules_by_id.has(id) and int(info.get("priority", 5)) == 0 \
						and (int(info.get("passage", 0)) & 15) == 15:
					var img: Image = world.assets.tile(id)
					if img != null and img.detect_alpha() == Image.ALPHA_NONE:
						world.auto_indoor_walls[cell + Vector2i.DOWN * 2] = world.auto_indoor_walls[cell]
						rows = 3
		columns[cell] = rows


func project(world) -> void:
	# Partition walls must retain their faces, including the continuous
	# artwork of a cabinet that ends one row beyond the wall's footprint.
	for start: Vector2i in columns:
		var rows: int = columns[start]
		if rows < 2 or start.y + rows >= world.size.y:
			continue
		for layer in range(1, world.layers.size()):
			var key := Vector3i(start.x, start.y, layer)
			if not continues(world, key, rows + 1):
				continue
			if is_stair_channel(world, key, rows):
				var flight := stair_materials(world, key, rows + 1)
				if not flight.is_empty():
					# The flanking graphics are narrow overlays in separate XP
					# cells. Only the open middle column carries the actor.
					var sample := XP.atlas_coord(world.tile_at(key))
					var area := Rect2i(start, Vector2i(1, rows + 1))
					world.register_stairs(area, 1.35, 0.0, [sample.x, sample.y], true)
					flights.append(start)
					for j in range(rows + 1):
						var record: Dictionary = world.stair_cells[start + Vector2i(0, j)]
						record["key"] = key + Vector3i(0, j, 0)
						record["parts"] = flight[j]
						# Emit the complete staircase in one pass. Leave the
						# wall, floor and ornaments behind each rail untouched.
						for part: Vector3i in flight[j]:
							world.authored_tiles[part] = true
							mounts.erase(part)
					for dx in [-1,1]:
						bind_rail_neighbor(world, start + Vector2i(dx, 0))
					continue
			for j in range(rows + 1):
				var k := key + Vector3i(0, j, 0)
				mounts[k] = {"start":start, "row":j, "rows":rows+1}
	for k: Vector3i in mounts.keys():
		if world.stair_cells.has(Vector2i(k.x,k.y)):
			mounts.erase(k)
		else:
			world.authored_tiles[k] = true


# A slim object can straddle wall and floor underneath two transparent
# rail overlays. Reunite the two pieces only where their opaque edges join.
func bind_rail_neighbor(world, start: Vector2i) -> void:
	for z in range(1, world.layers.size()):
		var top := Vector3i(start.x, start.y + 1, z)
		var bottom := top + Vector3i(0,1,0)
		var id: int = world.tile_at(top)
		if id < XP.TILESET_START or world.tile_at(bottom) != id + 8:
			continue
		if not continues(world, top, 2):
			continue
		var upper: Image = world.upright_image(id)
		var lower: Image = world.upright_image(id + 8)
		if upper == null or lower == null or upper.get_used_rect().size.x > XP.TILE * 0.4:
			continue
		for x in range(XP.TILE):
			if minf(upper.get_pixel(x, XP.TILE - 1).a, lower.get_pixel(x, 0).a) >= 0.7:
				var foot := lower.get_used_rect().end.y / float(XP.TILE)
				mounts[top] = {"start":start, "row":0, "rows":2, "foot":foot}
				mounts[bottom] = {"start":start, "row":1, "rows":2, "foot":foot}
				break


static func continues(world, key: Vector3i, rows: int) -> bool:
	var first: int = world.tile_at(key)
	if first < XP.TILESET_START:
		return false
	for n in range(rows):
		var k := key + Vector3i(0,n,0)
		var id: int = world.tile_at(k)
		if id != first + n * 8 or world.rules_by_id.has(id) or world.authored_tiles.has(k) \
				or world.upper_floor_tiles.has(k) or world.furniture_tiles.has(k) or world.stair_cells.has(Vector2i(k.x, k.y)):
			return false
	return true


# A tileset can mark an entire three-by-three stamp as stairs, even when
# the two outer columns are only narrow rails over wallpaper and flooring.
# Retain the existing rise and landing of the open middle column.
static func index_wall_stairs(world) -> void:
	for start: Vector2i in world.stair_cells.keys():
		if not world.stair_cells.has(start) or world.stair_cells.has(start + Vector2i.UP) \
				or not world.sill_heights.has(start + Vector2i.UP):
			continue
		var head: Dictionary = world.stair_cells[start]
		if head.has("key") or head["levels"].x <= 0.0 or head["levels"].z != 0.0:
			continue
		for z in range(1, world.layers.size()):
			var key := Vector3i(start.x, start.y, z)
			if world.rules_by_id.get(world.tile_at(key), {}).get("projection") != "stairs" \
					or not is_stair_channel(world, key, 2, true):
				continue
			var flight := stair_materials(world, key, 3)
			if flight.is_empty():
				continue
			for j in range(3):
				var row := start + Vector2i(0, j)
				var stair: Dictionary = world.stair_cells[row]
				stair["key"] = flight[j][1]
				stair["parts"] = flight[j]
				for part: Vector3i in flight[j]:
					world.authored_tiles[part] = true
					var cell := Vector2i(part.x, part.y)
					if cell != row and world.stair_cells.has(cell):
						world.stair_cells.erase(cell)
						world.elevation_cells.erase(cell)
			head["wall_flight"] = true
			break


static func stair_piece(world, head: Vector3i, dx: int, dy: int) -> Vector3i:
	# A rail can cross a lamp or poster and resume on another XP layer.
	var expected: int = world.tile_at(head) + dx + 8 * dy
	for z in range(1, world.layers.size()):
		var k := Vector3i(head.x + dx, head.y + dy, z)
		if world.tile_at(k) == expected and (not world.rules_by_id.has(expected) \
				or world.rules_by_id[expected].get("projection") == "stairs") \
				and not world.authored_tiles.has(k) and not world.furniture_tiles.has(k) and not world.upper_floor_tiles.has(k):
			return k
	return Vector3i(-1,-1,-1)


static func is_stair_channel(world, key: Vector3i, rows: int, registered := false) -> bool:
	if rows != 2 or key.x < 1 or key.x + 1 >= world.size.x or key.y + 3 >= world.size.y:
		return false
	var passage: Array = world.map["cells"]["passage_mask"]
	var first: int = world.tile_at(key)
	if (int(passage[key.y][key.x]) & 15) != 8 or (first - XP.TILESET_START) % 8 in [0,7]:
		return false
	for n in range(3):
		if (int(passage[key.y+n][key.x]) & 1) or (int(passage[key.y+n+1][key.x]) & 8):
			return false
		if registered and world.stair_cells.get(Vector2i(key.x, key.y+n), {}).get("levels", Vector3.INF).z != 0.0:
			return false
	for dx in [-1,1]:
		var side := key + Vector3i(dx,0,0)
		for n in range(rows + 1):
			var rail := stair_piece(world, key, dx, n)
			if rail.z < 0 or (world.stair_cells.has(Vector2i(side.x, side.y + n)) \
					and (not registered or world.rule_for(world.tile_at(rail)).get("projection") != "stairs")):
				return false
		for j in range(rows):
			if (int(passage[key.y+j][side.x]) & 15) != 15:
				return false
	return true


func shape(span: Dictionary) -> void:
	var cell := Vector2i(span["x"],span["back_row"])
	if not columns.has(cell) or not span["roof"].is_empty() or span["wall"].size() != columns[cell]:
		return
	# Compress the depth of the painted bands, not their visible face.
	# A broad horizontal lid can hide the NPC standing one row in front.
	var rows: int = columns[cell]
	var height := minf(2.45, 0.89 * rows)
	span["back"] = float(span["front"]) - 0.62
	span["step"] = height / rows
	span["edge"] = Vector3.ONE * (float(span["base"]) + height)
	span["cutaway"] = false
	span["room_edge"] = true


func emit_mounts(world) -> void:
	for key: Vector3i in mounts:
		var mount: Dictionary = mounts[key]
		var start: Vector2i = mount["start"]
		var part: Dictionary = world.building_cells.get(start,{})
		var span: Dictionary = part.get("span",{})
		var id: int = world.tile_at(key)
		if not span.get("room_edge",false):
			world.authored_tiles.erase(key)
			world.place_tile(id,key)
			continue
		var size_y := float(mount["rows"])
		var extent := minf(2.55, size_y * 0.8)
		var offset := (1.0 - float(mount.get("foot", 1.0))) * extent / size_y
		var front := float(span["front"]) + 0.12 + key.z * 0.016
		world.face(id,key,Vector3(key.x,float(span["base"])-offset+extent*(1.0-float(mount["row"])/size_y),front),
			Vector2(1.0,extent/size_y))

func emit_frame(world) -> void:
	if columns.is_empty():
		return
	# Derive a local return edge from the end of each run, excluding doors
	# and every cell XP can enter. Leave the room's walking plane intact.
	var ends := {}
	var grid: Array = world.layers[0]
	var occupied := {}
	for event: Dictionary in world.map["events"]:
		occupied[Vector2i(event["x"], event["y"])] = true
	for start: Vector2i in columns:
		var part: Dictionary = world.building_cells.get(start,{})
		if part.is_empty() or not part["span"].get("room_edge",false):
			continue
		var front := start.y + int(columns[start]) - 1
		for dx in [-1,1]:
			var flank := Vector2i(start.x+dx,front)
			if flank.x < 0 or flank.x >= world.size.x:
				continue
			var tex: Rect2 = world.tile_region(int(grid[front][start.x]), true)
			for y in range(front, world.size.y):
				var c := Vector2i(flank.x,y)
				var next := Vector2i(start.x,y)
				if not is_border(int(grid[y][c.x])) or occupied.has(c) or world.stair_cells.has(c) \
						or (int(world.spatial.passage[y][c.x]) & 15) != 15:
					break
				if y > front and (is_border(int(grid[y][next.x])) or world.cutout.has(next) \
						or world.building_cells.has(next)):
					break
				if not ends.has(c):
					ends[c] = {"texture":tex,"lo":0.0 if dx == 1 else 0.62,"hi":0.38 if dx == 1 else 1.0}
				else:
					ends[c]["lo"] = 0.0
					ends[c]["hi"] = 1.0
	for c: Vector2i in ends:
		var e: Dictionary = ends[c]
		var uv: Rect2 = e["texture"]
		if not uv.has_area():
			continue
		var top := Vector3(c.x + e["lo"], 0.86, c.y)
		var across := Vector3.RIGHT * float(e["hi"] - e["lo"])
		var down := Vector3.DOWN * top.y
		world.solid.quad(top, across, Vector3.BACK, Rect2(uv.position,Vector2(32,7)), Color("#c3b9aa"))
		world.solid.quad(top, Vector3.BACK, down, uv, Color("#cac4bf"))
		world.solid.quad(top+across+Vector3.BACK, Vector3.FORWARD, down, uv, Color("#cac4bf"))
		if not ends.has(c + Vector2i.DOWN):
			world.solid.quad(top+Vector3.BACK, across, down, uv)
		if not ends.has(c + Vector2i.UP):
			world.solid.quad(top+across, -across, down, uv)
	for start in flights:
		emit_flight(world, start)


# Isolate the opaque rail strip next to the open centre. Solid adjacent
# stamps are walls or a wider flight, not a three-piece banister.
static func rail_band(image: Image, side: int) -> Rect2i:
	if image == null:
		return Rect2i()
	var box := image.get_used_rect()
	if box.size.x < 4 or box.size.x > 13 or box.size.y < 20:
		return Rect2i()
	if (side == -1 and box.end.x < 30) or (side == 1 and box.position.x > 2):
		return Rect2i()
	var band := Rect2i(box.position.x, box.position.y + 2, box.size.x, 5)
	for y in range(box.position.y + 2, box.end.y - 5):
		var filled := true
		for x in range(box.position.x, box.end.x):
			if image.get_pixel(x,y).a < 0.7:
				filled = false
				break
		if filled and y >= band.position.y + band.size.y - 1:
			return band
		if not filled:
			band.position.y = y + 1
	return Rect2i()


static func stair_materials(world, key: Vector3i, count: int) -> Array:
	var parts := []
	for row in range(count):
		var section: Array[Vector3i] = []
		for dx in [-1,0,1]:
			var k := stair_piece(world, key, dx, row)
			if k.z < 0:
				return []
			var image: Image = world.upright_image(world.tile_at(k))
			if image == null:
				return []
			if dx != 0 and not rail_band(image, dx).has_area():
				return []
			if dx == 0 and wood_bands(image).x < 0:
				return []
			section.append(k)
		parts.append(section)
	return parts


# Each painted step already contains a light board and a shadowed riser.
# Use opaque bands only so the transparent foot of the stamp cannot cut
# a hole in the final tread.
static func wood_bands(image: Image) -> Vector2i:
	var high := -1.0
	var low := INF
	var bands := Vector2i(-1, -1)
	var run := 0
	var luma := PackedFloat32Array()
	for y in range(XP.TILE):
		var value := 0.0
		for x in range(XP.TILE):
			var c := image.get_pixel(x, y)
			if c.a < 0.7:
				run = -1
				break
			value += c.get_luminance()
		luma.append(value)
		run += 1
		if run >= 3:
			var shade := luma[y] + luma[y-1] + luma[y-2]
			if shade < low:
				low = shade
				bands.y = y - 2
			if run >= 5:
				var grain := shade + luma[y-3] + luma[y-4]
				if grain > high:
					high = grain
					bands.x = y - 4
	return bands


static func emit_flight(w, start: Vector2i) -> void:
	for j in range(3):
		var cell := start + Vector2i(0,j)
		var info: Dictionary = w.stair_cells[cell]
		var parts: Array = info["parts"]
		var id: int = w.tile_at(parts[1])
		var texture: Rect2 = w.tile_region(id, true)
		var bands := wood_bands(w.upright_image(id))
		var tread_uv := Rect2(texture.position + Vector2(0,bands.x), Vector2(XP.TILE,5))
		var face_uv := Rect2(texture.position + Vector2(0,bands.y), Vector2(XP.TILE,3))
		var levels: Vector3 = info["levels"]
		var count: int = w.stair_treads(info)
		for n in range(count):
			var z := float(n) / count
			var depth := 1.0 / count
			var top: float = w.stair_height(info, z + depth * 0.5)
			var drop := (levels.x - levels.y) / count
			# A narrow expansion joint keeps tread cheeks off the
			# adjacent wall faces when the stairs pass through a wall.
			var width := Vector3.RIGHT * 0.98
			var edge := Vector3(start.x + 0.01, top, cell.y + z + depth)
			w.solid.quad(edge + Vector3.FORWARD * depth, width, Vector3.BACK * depth, tread_uv)
			w.solid.quad(edge, width, Vector3.DOWN * 0.035, tread_uv, Color("#ffedc6"))
			var riser := drop * 0.5 if j == 2 and n == count - 1 else drop
			w.solid.quad(edge + Vector3.DOWN * 0.035, width, Vector3.DOWN * (riser - 0.035), face_uv)
			if j == 0 and n == 0 and cell.y > 0 and (int(w.map["cells"]["passage_mask"][cell.y-1][cell.x]) & 15) == 15:
				w.box(w.solid, Vector3(start.x,0,cell.y-0.3), Vector3(1.0,levels.x,0.3), tread_uv, Color("#8d6d5b"))
			for dx in [-1,1]:
				var side := edge + (width if dx > 0 else Vector3.FORWARD * depth)
				w.solid.quad(side, Vector3.FORWARD * dx * depth, Vector3.DOWN * top, tread_uv, Color("#947560"))
		for dx in [-1,1]:
			var rail_id: int = w.tile_at(parts[dx+1])
			var strip := rail_band(w.upright_image(rail_id), dx)
			var rail_uv: Rect2 = w.tile_region(rail_id, true)
			var trim := Rect2(rail_uv.position + Vector2(strip.position), Vector2(strip.size))
			emit_rail(w, dx, cell, levels, j, trim)


static func emit_rail(w, dx: int, cell: Vector2i, levels: Vector3, row: int, trim: Rect2) -> void:
	# Stop the rail before the final half-cell, allowing lateral passage
	# into the shop at the foot of the staircase.
	var x := cell.x + 0.5 + dx * 0.445
	var length := 0.35 if row == 2 else 1.0
	var run := Vector3(0, levels.y - levels.x, 1.0) * length
	var across := Vector3.RIGHT * 0.10
	var tip := Vector3(x - 0.05, levels.x + 0.45, cell.y)
	for offset in [0.0,0.39]:
		var thickness := Vector3.DOWN * (0.11 if offset == 0.0 else 0.21)
		var left: Vector3 = tip + Vector3.DOWN * float(offset)
		w.solid.quad(left, across, run, trim)
		w.solid.quad(left, run, thickness, trim, Color("#bc9680"))
		w.solid.quad(left+across+run, -run, thickness, trim, Color("#bc9680"))
		if row == 2:
			w.solid.quad(left+run, across, thickness, trim)
	for i in range(2 if row < 2 else 1):
		var t := 0.5 * i
		var level := lerpf(levels.x, levels.y, t)
		var foot := Vector3(x-0.035, level, cell.y+t-0.035)
		w.box(w.solid, foot, Vector3(0.07,0.37,0.07), trim, Color("#e2be96"))
	if row == 0:
		w.box(w.solid, Vector3(x-0.08, levels.x-0.08, cell.y-0.08), Vector3(0.16,0.56,0.16), trim, Color("#bd936a"))
		w.box(w.solid, Vector3(x-0.10, levels.x+0.48, cell.y-0.1), Vector3(0.2,0.09,0.2), trim, Color("#ffdf9c"))
	if row == 2:
		var post := Vector3(x,0,cell.y+length)
		w.box(w.solid, post-Vector3(0.09,0,0.09), Vector3(0.18,0.77,0.18), trim, Color("#b68d6d"))
		w.box(w.solid, post-Vector3(0.12,0,0.12), Vector3(0.24,0.27,0.24), trim, Color("#957457"))
		w.box(w.solid, post+Vector3(-0.10,0.66,-0.10), Vector3(0.20,0.035,0.20), trim, Color("#fbc56a"))
		w.box(w.solid, post+Vector3(-0.12,0.77,-0.12), Vector3(0.24,0.08,0.24), trim, Color.WHITE)
		w.box(w.solid, post+Vector3(-0.085,0.85,-0.085), Vector3(0.17,0.075,0.17), trim, Color("#dfc398"))
