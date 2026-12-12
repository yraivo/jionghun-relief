extends RefCounted
## Derive reusable furniture instances from complete XP stamps. No changes to
## the RGSS passage grid, event layers or interaction locations.
const XP = preload("res://xp_assets.gd")


static func available(w, k: Vector3i) -> bool:
	var id: int = w.tile_at(k)
	var c := Vector2i(k.x, k.y)
	return id >= XP.TILESET_START and not (w.rules_by_id.has(id) or w.authored_tiles.has(k) \
		or w.furniture_tiles.has(k) or w.upper_floor_tiles.has(k) or w.stair_cells.has(c) \
		or w.authored_facade_cells.has(c) or w.cutout.has(c))


static func column(w, k: Vector3i, rows: int) -> bool:
	var id: int = w.tile_at(k)
	for y in rows:
		var piece := k + Vector3i(0, y, 0)
		if not available(w, piece) or w.tile_at(piece) != id + 8 * y:
			return false
		var img: Image = w.upright_image(id + 8 * y)
		if img == null:
			return false
		var bounds := img.get_used_rect()
		if bounds.size.x < 19 or bounds.size.y < 6 or (y > 0 and bounds.position.y != 0) \
				or (y < rows - 1 and bounds.end.y != 32):
			return false
	var head: Dictionary = w.assets.tile_info[id]
	var below: Dictionary = w.assets.tile_info[id + 8]
	var wall: bool = w.auto_indoor_walls.has(Vector2i(k.x, k.y + rows - 2))
	if rows == 2:
		# A short wall unit, backed by a blocked wall. The lower drawing
		# extends over the floor but is not a second row of collision.
		return wall and int(head.priority) == 0 and int(below.priority) == 0 \
			and int(head.passage) & 15 == 15 and int(below.passage) & 15 == 0 \
			and not w.auto_indoor_walls.has(Vector2i(k.x, k.y + 1))
	if int(w.assets.tile_info[id + 16].priority) != 0:
		return false
	return wall or (int(head.priority) >= 1 and int(below.priority) == 1 \
		and int(w.map.cells.passage_mask[k.y + 2][k.x]) & 15 == 15)


# Locate the books / bottles as bands of dense vertical edges alternating
# with low-contrast horizontal shelf boards. The painted shelf positions
# determine the joinery; different sheets need not have the same pitch.
static func courses(images: Array) -> Array:
	var runs := []
	var start := -1
	var width := images.size() * 32
	for y in range(24, 97):
		var transitions := 0
		var opaque := 0
		if y < 96:
			for col in images.size():
				var img: Image = images[col][y >> 5]
				var prev := img.get_pixel(0, y % 32)
				for x in range(1, 32):
					var p := img.get_pixel(x, y % 32)
					if minf(p.a, prev.a) >= 0.6:
						opaque += 1
						if maxf(absf(prev.r-p.r), maxf(absf(prev.b-p.b), absf(prev.g-p.g))) > 0.156:
							transitions += 1
					prev = p
		if opaque > width * 0.69 and transitions >= width * 0.225:
			if start < 0:
				start = y
		elif start >= 0:
			if y - start >= 4:
				runs.append(Vector2i(start, y))
			start = -1
	if runs.size() < 3:
		return []
	for j in range(1, runs.size()):
		var pitch: int = runs[j].x - runs[j-1].x
		if pitch < 7 or pitch > 22:
			return []
	return runs


static func identify(w, k: Vector3i, columns: int, rows: int) -> Dictionary:
	var images := []
	for col in columns:
		var stack := []
		for y in rows:
			stack.append(w.upright_image(w.tile_at(k + Vector3i(col, y, 0))))
		images.append(stack)
	var item := {"key": k, "width": columns, "kind": "shelving"}
	if rows == 3:
		var runs := courses(images)
		if runs.is_empty():
			return {}
		item["courses"] = runs
	else:
		# Accept an unbroken, horizontal worktop with solid facing panels.
		# A painting or a pair of thin lamps must never become a worktop.
		var skyline := []
		for stack in images:
			var bottom: Image = stack[1]
			var cap: Image = stack[0]
			var foot := bottom.get_used_rect().end.y
			if foot < 18 or foot > 29:
				return {}
			for x in range(4, 29, 5):
				if cap.get_pixel(x, 29).a < 0.7 or bottom.get_pixel(x, 4).a < 0.7:
					return {}
			skyline.append(cap.get_used_rect().position.y)
		if skyline.max() - skyline.min() < 5 or skyline.max() < 10:
			return {}
		item["kind"] = "worktop"
	return item


static func index(w) -> Array:
	var found := []
	if not w.layout.get("facades", []).is_empty():
		return found
	for rows in [3, 2]:
		for z in range(1, w.layers.size()):
			for y in range(w.size.y - rows + 1):
				var x := 0
				while x < w.size.x:
					var k := Vector3i(x, y, z)
					x += 1
					if not available(w, k) or not column(w, k, rows):
						continue
					var prev: int = w.tile_at(k)
					while x < w.size.x:
						var next := Vector3i(x, y, z)
						var id: int = w.tile_at(next)
						if id < prev or id > prev + 1 or (id >> 3) != (prev >> 3) or not column(w, next, rows):
							break
						x += 1
						prev = id
					var count := x - k.x
					if count < (3 if rows == 2 else 2):
						continue
					var item := identify(w, k, count, rows)
					if item.is_empty():
						continue
					for dx in count:
						for dy in rows:
							w.furniture_tiles[k + Vector3i(dx, dy, 0)] = true
					found.append(item)
	# Some authors draw only the crown of a cutaway in front of a room.
	# Restore the body only if this very atlas run already occurs on a
	# complete shelving unit, and every support has a stationary blocker.
	var models := {}
	for model in found:
		if model.kind == "shelving":
			var head: Vector3i = model.key
			models[w.tile_at(head)] = model
	if not models.is_empty():
		find_cutaways(w, models, found)
	return found


static func find_cutaways(w, models: Dictionary, found: Array) -> void:
	var blockers := {}
	var empty_images := {}
	for event in w.map.events:
		var page := XP.default_page(event)
		if event.pages.size() == 1 and not page.is_empty() and not page.through \
				and int(page.move_type) == 0 and not page.get("interact_hint") \
				and int(page.tile_id) == 0 and not page.get("loot_hint", false):
			var name: String = page.character_name
			if name.is_empty():
				continue
			if not empty_images.has(name):
				var sheet: Image = w.assets.named_image("Characters", name)
				empty_images[name] = sheet != null and not sheet.get_used_rect().has_area()
			if empty_images[name]:
				blockers[Vector2i(event.x, event.y)] = true
	for cell: Vector2i in blockers:
		if cell.x == 0 or cell.y == 0 or blockers.has(cell + Vector2i.LEFT):
			continue
		for z in range(1, w.layers.size()):
			var k := Vector3i(cell.x, cell.y-1, z)
			var id: int = w.tile_at(k)
			if not models.has(id):
				continue
			var model: Dictionary = models[id]
			var width := 0
			var ids := []
			while blockers.has(cell + Vector2i.RIGHT * width):
				var key := k + Vector3i(width, 0, 0)
				if key.x >= w.size.x or not available(w, key) or w.tile_at(key + Vector3i(0,1,0)) != 0:
					break
				var next: int = w.tile_at(key)
				if next < id or next >= id + model.width or (width > 0 and next-ids.back() not in [0,1]):
					break
				ids.append(next)
				width += 1
			if width < model.width or ids.back() != id+model.width-1 or blockers.has(cell+Vector2i.RIGHT*width):
				continue
			for dx in width:
				w.furniture_tiles[k + Vector3i(dx,0,0)] = true
			found.append({"kind":"cutaway", "key":k, "width":width, "courses":model.courses})
			break


static func cutaway(w, obj: Dictionary) -> void:
	var k: Vector3i = obj.key
	var front := float(k.y) + 1.82
	var base: float = w.ground_height(Vector2(k.x+0.5, k.y+1.5))
	var extent := float(obj.width) - 0.26
	var pos := Vector3(k.x+0.13,base+0.015,front-0.61)
	var first: int = w.tile_at(k)
	var source: Image = w.upright_image(first)
	var tint := source.get_pixel(16,23).darkened(0.20)
	tint.a = 1.0
	block(w, pos, Vector3(extent,0.71,0.57), tint.darkened(0.38))
	var row: int = obj.courses[-2].x
	var last: int = mini(96, obj.courses[-1].y + 4)
	panel(w,obj,row,last,Vector3(k.x,base+0.69,front),Vector3.DOWN*0.65, true)
	panel(w,obj,12,29,Vector3(k.x,base+0.732,front-0.63),Vector3.BACK*0.69)
	block(w,pos+Vector3(0,0.68,0.59),Vector3(extent,0.056,0.084),tint)
	block(w,pos+Vector3(0,0.004,0.58),Vector3(extent,0.064,0.065),tint.darkened(0.22))


# Draw a continuous section of the source over the requested vertical or
# horizontal surface. Split only where the underlying atlas changes cell.
static func panel(w, obj: Dictionary, begin: int, end: int, corner: Vector3, down: Vector3, borrowed := false) -> void:
	var k: Vector3i = obj.key
	for x in range(obj.width):
		var row := begin
		while row < end:
			var stop := mini(end, ((row >> 5) + 1) * 32)
			var id: int = w.tile_at(k + Vector3i(x,0,0)) + 8 * (row >> 5) if borrowed else w.tile_at(k + Vector3i(x, row >> 5, 0))
			var uv: Rect2 = w.tile_region(id, true)
			var crop := Rect2(uv.position + Vector2(0, row % 32), Vector2(32, stop - row))
			var at := corner + Vector3.RIGHT*x + down * (float(row-begin)/(end-begin))
			w.solid.quad(at, Vector3.RIGHT, down * (float(stop-row)/(end-begin)), crop)
			row = stop


static func block(w, pos: Vector3, dims: Vector3, color: Color) -> void:
	w.box(w.volumes, pos, dims, Rect2(), color)


# A rail joins the two posts. Its end and rear faces are hidden inside
# the joinery. Emitting closed boxes there causes pairs of coplanar faces.
static func rail(w, at: Vector3, span: float, height: float, depth: float, color: Color) -> void:
	var top := at + Vector3.UP * height
	var across := Vector3.RIGHT * span
	var run := Vector3.BACK * depth
	w.volumes.quad(top, across, run, Rect2(), color)
	w.volumes.quad(top + run, across, Vector3.DOWN * height, Rect2(), color)


static func shelving(w, obj: Dictionary, base: float, front: float) -> void:
	var k: Vector3i = obj.key
	var courses_: Array = obj.courses
	var crown: int = courses_[0].x - 4
	var foot: int = mini(96, courses_.back().y + 6)
	var first: Image = w.upright_image(w.tile_at(k + Vector3i(0, 1, 0)))
	var last: Image = w.upright_image(w.tile_at(k + Vector3i(obj.width-1, 1, 0)))
	var left := maxf(0.03, first.get_used_rect().position.x / 32.0)
	var right := minf(0.97, last.get_used_rect().end.x / 32.0)
	var span: float = obj.width - 1 + right - left
	var attached: bool = w.auto_indoor_walls.has(Vector2i(k.x, k.y+1))
	var depth := 0.35 if attached else 0.72
	var height := clampf((foot - crown) * 0.035, 1.61, 1.97)
	var bottom := base + 0.025
	var top := bottom + height
	var factor := height / (foot - crown)
	var at := Vector3(k.x + left, bottom, front - depth)
	var row: int = courses_[0].y
	var sample: Image = w.upright_image(w.tile_at(k + Vector3i(0, row >> 5, 0)))
	var wood := sample.get_pixel(16, row % 32)
	wood.a = 1.0
	wood = wood.darkened(0.34).srgb_to_linear()
	var bright := wood.lerp(Color("#bb8244").srgb_to_linear(), 0.5)
	var dark := wood.darkened(0.54)
	# Recessed case, paired uprights, sill, a stepped crown and proud shelves.
	block(w, at, Vector3(span, height, depth - 0.046), dark)
	block(w, at + Vector3(-0.017, 0.005, -0.01), Vector3(span+0.034, 0.115, depth+0.075), wood.darkened(0.23))
	block(w, at + Vector3(-0.023, height-0.106, -0.015), Vector3(span+0.046, 0.095, depth+0.092), wood)
	block(w, at + Vector3(-0.032, height-0.015, -0.032), Vector3(span+0.064, 0.04, depth+0.13), bright)
	for side in [0.0, span-0.1]:
		var upright := at + Vector3(side, 0.12, depth-0.04)
		block(w, upright, Vector3(0.10, height-0.23, 0.109), wood.darkened(0.15))
		block(w, upright + Vector3(0.027,0.02,0.11), Vector3(0.026, height-0.27, 0.016), bright)
	panel(w, obj, crown, foot, Vector3(k.x,top,front), Vector3.DOWN * height)
	for course: Vector2i in courses_:
		var ledge := Vector3(at.x+0.10, top - float(course.y-crown)*factor - 0.04, front-0.021)
		rail(w, ledge, span-0.20, 0.044, 0.084, wood)
		rail(w, ledge + Vector3(0, 0.033, 0.084), span-0.20, 0.015, 0.012, bright)
	# The top row may carry boxes, books or decorative trim. Keep its silhouette.
	var texture: Image = w.upright_image(w.tile_at(k))
	var top_px := texture.get_used_rect().position.y
	var depth_px := maxi(2, mini(10, crown-top_px-1))
	var cap_row := maxi(0,mini(31, crown - depth_px))
	panel(w, obj, cap_row, cap_row+depth_px, Vector3(k.x, top+0.034, front-depth),
		Vector3.BACK*(depth+0.065))
	var peak := clampf((crown-top_px) * 0.023, 0.08, 0.36)
	panel(w, obj, 0, crown, Vector3(k.x, top + peak + 0.04, front - depth*0.62),
		Vector3.DOWN * peak)


static func worktop(w, obj: Dictionary, base: float, front: float) -> void:
	var k: Vector3i = obj.key
	var width: int = obj.width
	var back := front - 0.59
	var top := base + 0.82
	var img: Image = w.upright_image(w.tile_at(k + Vector3i(0, 1, 0)))
	var tint := img.get_pixel(10, 14)
	tint.a = 1.0
	var edge := tint.lightened(0.25)
	var foot := clampi(img.get_used_rect().end.y + 32, 50, 61)
	block(w, Vector3(k.x,base,back), Vector3(width-0.03,0.72,0.574), tint.darkened(0.48))
	block(w, Vector3(k.x-0.01,top-0.09,back), Vector3(width,0.083,0.63), edge.darkened(0.12))
	panel(w, obj, 0, 18, Vector3(k.x,top+0.66,back+0.115), Vector3.DOWN*0.66)
	panel(w, obj, 18, 37, Vector3(k.x,top,back), Vector3.BACK*0.62)
	panel(w, obj, 37, foot, Vector3(k.x,top-0.092,front), Vector3.DOWN*0.655)
	for x in range(1, width):
		block(w, Vector3(k.x+x-0.021,base+0.035,front+0.005), Vector3(0.042,0.66,0.028), tint.darkened(0.38))


static func emit(w, instances: Array) -> void:
	for item: Dictionary in instances:
		var k: Vector3i = item.key
		if item.kind == "cutaway":
			cutaway(w,item)
			continue
		var y := k.y + (1 if item.kind == "worktop" else 2)
		var wall: Dictionary = w.building_cells.get(Vector2i(k.x, y-1), {})
		var front := float(y) + 0.87
		if not wall.is_empty():
			front = float(wall.span.front) + (0.55 if item.kind == "worktop" else 0.24)
		var base: float = w.ground_height(Vector2(k.x + 0.5, y + 0.5))
		if item.kind == "worktop":
			worktop(w, item, base, front)
		else:
			shelving(w, item, base, front)
