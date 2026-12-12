extends RefCounted
## Reconstruct contiguous XP desk and bar surfaces. Infer only from unclaimed
## upper-layer graphics, passage, atlas continuity and alpha silhouettes.

const XP = preload("res://xp_assets.gd")


static func piece(w, x: int, y: int, z: int) -> Dictionary:
	var key := Vector3i(x, y, z)
	if not Rect2i(Vector2i.ZERO, w.size).has_point(Vector2i(x, y)):
		return {}
	var id := int(w.tile_at(key))
	if id < XP.TILESET_START or w.furniture_tiles.has(key) or w.authored_tiles.has(key) or w.upper_floor_tiles.has(key):
		return {}
	# An old automatic projection may be replaced. Keep explicit pack rules intact.
	if w.rules_by_id.has(id) and not w.rules_by_id[id].get("automatic_furniture", false):
		return {}
	var t: Dictionary = w.assets.tile_info[id]
	return {"id": id, "key": key, "mask": int(t["passage"]) & 15, "order": int(t["priority"])}


# Desk and shelf stamps may have identical passage bits and alpha outlines.
# A tabletop is smooth along its painted planks. A bookcase crosses shelves,
# spines and trims, so it normally has several strong vertical transitions.
static func smooth_surface(im: Image) -> bool:
	var delta := 0.0
	var pairs := 0
	for x in range(8, 25, 4):
		for y in range(3, 18, 3):
			var a := im.get_pixel(x, y)
			var b := im.get_pixel(x, y + 3)
			if minf(a.a, b.a) < 0.75:
				continue
			pairs += 1
			delta += maxf(absf(a.r - b.r), maxf(absf(a.g - b.g), absf(a.b - b.b)))
	return pairs >= 16 and delta < pairs * 0.08


static func candidates(w) -> Dictionary:
	var result := {}
	for y in range(w.size.y - 1):
		for x in range(w.size.x):
			if int(w.layers[0][y + 1][x]) < 48:
				continue
			for z in range(1, w.layers.size()):
				var head := piece(w, x, y, z)
				if head.is_empty() or head["order"] != 1 or head["mask"] not in [0, 1]:
					continue
				var img: Image = w.upright_image(head["id"])
				if img == null:
					continue
				var bounds := img.get_used_rect()
				if bounds.position.y < 12 or bounds.position.y > 24 or bounds.end.y != 32 or bounds.size.x < 21:
					continue
				for layer in range(1, w.layers.size()):
					var center := piece(w, x, y + 1, layer)
					if center.is_empty() or center["order"] != 0 or center["mask"] not in [8, 15]:
						continue
					var bar: bool = center["mask"] == 8
					if not bar and center["id"] != head["id"] + 8:
						continue
					var leg := piece(w, x, y + 2, layer)
					if leg.get("id", 0) != center["id"] + 8 or leg.get("order") != 0:
						leg = {}
					var shape: Image = w.upright_image(center["id"])
					if shape == null or (not bar and not smooth_surface(shape)):
						continue
					var outline := shape.get_used_rect()
					if outline.position.y != 0 or outline.size.x < 17 or outline.size.y < 12:
						continue
					if bar and (outline.size.y >= 30 or shape.get_pixel(16, 19).a > 0.5):
						continue
					result[Vector2i(x, y)] = {"top": head, "mid": center, "leg": leg, "bar": bar,
						"bounds": bounds, "outline": outline}
					break
	return result


static func claim(w, part: Dictionary, height: float, support := true) -> void:
	var key: Vector3i = part["key"]
	w.furniture_tiles[key] = true
	if support:
		w.tabletop_cells[Vector2i(key.x, key.y)] = {"layer": key.z, "height": height, "model": true}


static func arm(w, end: Dictionary, step: int) -> Array:
	var start: Vector3i = end["mid"]["key"]
	var rows := []
	for i in range(1, 6):
		var part := piece(w, start.x, start.y + step * i, start.z)
		if part.is_empty() or part["order"] != 0 or part["mask"] != 15:
			break
		var img: Image = w.upright_image(part["id"])
		if img == null:
			break
		var uv := img.get_used_rect()
		if uv.size.y != 32 or uv.size.x < 18 or (uv.size.x > 30 and i != 1):
			break
		rows.append(part)
	return rows


# Recognize both halves of a one-cell dining chair next to a matched desk.
# The top can be stamped on the table or on a different layer from its feet.
static func take_seat(w, foot_cell: Vector2i, away: Vector2i, seats: Array) -> void:
	for layer in range(1, w.layers.size()):
		var leg := piece(w, foot_cell.x, foot_cell.y, layer)
		if leg.is_empty() or leg["order"] != 0 or leg["mask"] not in [0, 8]:
			continue
		var lower: Image = w.upright_image(leg["id"])
		if lower == null:
			continue
		var bounds := lower.get_used_rect()
		if bounds.position.y != 0 or bounds.size.x < 14 or bounds.size.x > 25 or bounds.size.y < 14 or bounds.size.y > 26:
			continue
		for z in range(1, w.layers.size()):
			var head := piece(w, foot_cell.x, foot_cell.y-1, z)
			if head.get("id", -1) != leg["id"]-8 or head["order"] != 1 or head["mask"] not in [0, 1]:
				continue
			var upper: Image = w.upright_image(head["id"])
			if upper == null:
				continue
			var top := upper.get_used_rect()
			if top.end.y != 32 or top.position.y < 7 or top.size.x < 13 or top.size.x > 25:
				continue
			if absi(top.get_center().x - bounds.get_center().x) > 3:
				continue
			w.furniture_tiles[leg["key"]] = true
			w.furniture_tiles[head["key"]] = true
			seats.append({"cell": foot_cell, "away": away, "head": head["id"]})
			return


static func chairs(w, cell: Vector2i, width: int) -> Array:
	var seats := []
	for j in range(width):
		take_seat(w, cell+Vector2i(j,0), Vector2i.UP, seats)
		take_seat(w, cell+Vector2i(j,2), Vector2i.DOWN, seats)
	take_seat(w, cell+Vector2i(-1,1), Vector2i.LEFT, seats)
	take_seat(w, cell+Vector2i(width,1), Vector2i.RIGHT, seats)
	return seats


# Decorative pieces on XP's painted rear lip need a common physical pivot.
# Merge a split lower fragment only when both edges meet across the atlas.
static func collect_prop(w, part: Dictionary, depth: float, props: Array) -> void:
	var key: Vector3i = part["key"]
	if key.z + 1 >= w.layers.size():
		return
	var prop := piece(w, key.x, key.y, key.z + 1)
	if prop.is_empty():
		return
	var image: Image = w.upright_image(prop["id"])
	if image == null:
		return
	var bounds := image.get_used_rect()
	if not bounds.has_area():
		return
	var images := [prop]
	w.furniture_tiles[prop["key"]] = true
	var foot := bounds.end.y
	if foot == 32:
		var next := piece(w, key.x, key.y + 1, key.z + 1)
		if next.get("id", 0) == prop["id"] + 8:
			var lower: Image = w.upright_image(next["id"])
			if lower != null and lower.get_used_rect().position.y == 0:
				foot += lower.get_used_rect().end.y
				images.append(next)
				w.furniture_tiles[next["key"]] = true
	props.append({"images": images, "z": depth, "foot": foot, "bounds": bounds})


static func index(w) -> Array:
	var instances := []
	if w.layout["space"] != "interior" or w.is_cave_style():
		return instances
	var cells := candidates(w)
	var seen := {}
	for c: Vector2i in cells:
		if seen.has(c):
			continue
		var items := []
		var cursor := c
		var bars := 0
		var legs := 0
		while cells.has(cursor):
			var item: Dictionary = cells[cursor]
			if items.size() > 0 and (abs(item["bounds"].position.y - items[0]["bounds"].position.y) > 2
					or abs(item["top"]["id"] - items[-1]["top"]["id"]) > 1):
				break
			items.append(item)
			seen[cursor] = true
			bars += int(item["bar"])
			legs += int(not item["leg"].is_empty())
			cursor.x += 1
		if items.size() < 2 or items.size() > 12:
			continue
		if not bars and legs < 2 and (items.front()["bounds"].position.x == 0 or items.back()["bounds"].end.x == 32
				or items.front()["bounds"].end.x != 32 or items.back()["bounds"].position.x != 0):
			continue
		if not bars and legs < 2 and items.size() < 3 and not items.all(func(item): return item["top"]["mask"] == 0):
			continue
		var extension := []
		var height := 0.68 if bars else 0.60
		if bars:
			# The inside corner of an L-shaped bar shares its cell with the long arm.
			if items.front()["bounds"].position.x == 0 and c.x > 0:
				var z: int = items.front()["mid"]["key"].z
				var corner := piece(w, c.x-1, c.y, z)
				var face := piece(w, c.x-1, c.y+1, z)
				if corner.get("mask") == 15 and face.get("mask") == 8 and face["id"] == corner["id"] + 8:
					c = c + Vector2i.LEFT
					var start_y: int = items.front()["bounds"].position.y
					items.push_front({"top": corner, "mid": face, "bar": true,
						"leg":{}, "bounds": Rect2i(4, start_y, 28, 32-start_y)})
			for edge: Dictionary in [items.front(), items.back()]:
				var dir := -1 if edge["bar"] else 1
				var extra := arm(w, edge, dir)
				if not extra.is_empty():
					if dir < 0:
						extra.pop_front()
					extension = extra
					break
			# A lone short banner or bench can have the same profile as a bar.
			if extension.is_empty():
				continue
		for item in items:
			# A stamp may be duplicated on an adjacent layer.
			var first: Vector3i = item["top"]["key"]
			for z in range(1, w.layers.size()):
				if int(w.layers[z][first.y][first.x]) == item["top"]["id"]:
					w.furniture_tiles[Vector3i(first.x, first.y, z)] = true
			claim(w, item["top"], height)
			claim(w, item["mid"], height)
			if not bars and not item["leg"].is_empty():
				claim(w, item["leg"], height, false)
		for extra in extension:
			claim(w, extra, height)
		var seats := [] if bars else chairs(w, c, items.size())
		instances.append({"props": [], "cell": c, "parts": items, "extension": extension, "height": height,
			"counter": bars > 0, "seats": seats})
	# Resolve accessories only after the entire room's seating has been
	# claimed. A split chair on the front course is not food on the desk.
	var seat_tops := {}
	for inst in instances:
		for seat in inst["seats"]:
			seat_tops[seat["head"]] = true
	for inst in instances:
		var props: Array = inst["props"]
		var cell: Vector2i = inst["cell"]
		for item in inst["parts"]:
			collect_prop(w, item["top"], cell.y + (1.28 if inst["counter"] else 1.29), props)
			collect_prop(w, item["mid"], cell.y + (1.54 if inst["counter"] else 1.73), props)
		for extra in inst["extension"]:
			collect_prop(w, extra, extra["key"].y + 0.54, props)
		for i in range(props.size()-1,-1,-1):
			var stamp: Dictionary = props[i]["images"][0]
			var key: Vector3i = stamp["key"]
			if key.y == cell.y+1 and seat_tops.has(stamp["id"]) and props[i]["images"].size() == 1:
				# The matching seat is missing or belongs to an event.
				# A cropped crest alone cannot justify a new chair over a void.
				props.remove_at(i)
	return instances


static func panel(w, part: Dictionary, x: float, z: float, y: float, depth: float, v: int, h: int, clip: Rect2i) -> void:
	var uv: Rect2 = w.tile_region(part["id"], true)
	var piece_uv := Rect2(uv.position + Vector2(clip.position.x, v), Vector2(clip.size.x, h))
	var top := Vector3(x + clip.position.x / 32.0, y, z)
	var width := Vector3.RIGHT * clip.size.x / 32.0
	w.solid.quad(top, width, Vector3.BACK * depth, piece_uv)


# Cut the stock for the visible sides out of each object's original planks.
# Prefer a narrow opaque strip over stretching an entire table onto each leg.
static func grain(w, parts: Array) -> Rect2:
	var piece_id: int = parts[parts.size() >> 1]["mid"]["id"]
	var uv: Rect2 = w.tile_region(piece_id, true)
	return Rect2(uv.position + Vector2(8,1), Vector2(16,5))


static func post(w, p: Vector3, h: float, s: float, grain_uv: Rect2) -> void:
	var inset := 0.016
	var ring := Vector3(s, 0.058, s)
	w.box(w.solid, p, ring, grain_uv, Color("#8f6f5d"))
	w.box(w.solid, p + Vector3(inset,0.058,inset),
		Vector3(s-2*inset, h-0.116, s-2*inset), grain_uv, Color("#d4ab87"))
	w.box(w.solid, p + Vector3.UP * (h - 0.058), ring, grain_uv, Color("#e4bc91"))


static func chair(w, seat: Dictionary, grain_uv: Rect2) -> void:
	var c: Vector2i = seat["cell"]
	var back: Vector2i = seat["away"]
	var center := Vector3(c.x + 0.5, w.ground_height(Vector2(c)+Vector2.ONE*0.5), c.y + 0.5)
	var normal := Vector3(back.x, 0, back.y)
	var across := normal.cross(Vector3.UP)
	var pale := Color("#eed5b6")
	var rich := Color("#b18560")
	for s in [-1,1]:
		for t in [-1,1]:
			var p := center + Vector3(s*0.225-0.039,0,t*0.225-0.039)
			w.box(w.solid, p, Vector3(0.078,0.32,0.078), grain_uv, rich)
	w.box(w.solid, center - Vector3(0.31,-0.32,0.31), Vector3(0.62,0.084,0.62), grain_uv, pale)
	w.box(w.volumes, center + Vector3(-0.20,0.404,-0.20), Vector3(0.40,0.018,0.40), Rect2(), Color("#684428"))
	w.solid.quad(center + Vector3(-0.19,0.425,-0.19), Vector3.RIGHT*0.38, Vector3.BACK*0.38,
		grain_uv, Color("#ffe4b8"))
	var axis := center + normal*0.258 + Vector3.UP*0.404
	for side in [-1,1]:
		var offset: Vector3 = across * side * 0.225
		w.box(w.solid, axis + offset - Vector3(0.044,0,0.044), Vector3(0.088,0.48,0.088), grain_uv, rich)
		w.box(w.solid, axis + offset - Vector3(0.052,-0.48,0.052), Vector3(0.104,0.049,0.104), grain_uv, pale)
	var rail := Vector3(0.36,0.12,0.07) if back.y else Vector3(0.07,0.12,0.36)
	w.box(w.solid, axis + Vector3.UP*0.397 - rail*0.5, rail, grain_uv, pale)
	for t in [-1,0,1]:
		w.box(w.solid, axis + across*t*0.106 - Vector3(0.023,0,0.023), Vector3(0.046,0.337,0.046), grain_uv, rich)


# Open-backed trim contacts the stock on one plane without a duplicate
# contact polygon, including when viewed from underneath a raised counter.
static func relief(batch, p: Vector3, size: Vector3, uv: Rect2, tint: Color) -> void:
	var x := Vector3.RIGHT * size.x
	var y := Vector3.UP * size.y
	var z := Vector3.BACK * size.z
	batch.quad(p+y, x, z, uv, tint)
	batch.quad(p+y+z, x, -y, uv, tint)
	batch.quad(p+y, z, -y, uv, tint)
	batch.quad(p+y+x+z, -z, -y, uv, tint)
	batch.quad(p+z, x, -z, uv, tint)


static func supports(w, p: Vector3, width: float, depth: float, height: float,
		grain_uv: Rect2, counter: bool) -> void:
	# The moulded edge sits below the painted surface. Keep the relief below
	# that edge, so a character standing on the rear lane remains legible.
	var h := height - 0.136
	var gold := Color("#ecba68")
	var honey := Color("#c68d62")
	var dark := Color("#805846")
	w.box(w.solid, p + Vector3(0.018, h, 0.018), Vector3(width-0.036, 0.066, depth-0.036), grain_uv, dark)
	w.box(w.solid, p + Vector3.UP*(h+0.066), Vector3(width, 0.064, depth), grain_uv, honey)
	var line := Vector3(width-0.015,0.021,0.008)
	relief(w.volumes, p + Vector3(0.0075,height-0.051,depth), line, Rect2(), Color("#ae7740"))
	if not counter:
		var apron := Vector3(width-0.462,0.092,0.072)
		w.box(w.solid, p+Vector3(0.231,h-0.098,depth-0.197), apron, grain_uv, Color("#b89173"))
		for x in [0.096, width-0.235]:
			for z in [0.07, depth-0.209]:
				post(w, p+Vector3(x,0,z), h, 0.139, grain_uv)
		return
	# Raised-panel front with recessed stiles. Use one panel per full width
	# of stock and oak end caps so the narrow arm reads correctly off axis.
	w.box(w.solid, p+Vector3(0.024,0,0.036), Vector3(width-0.048,0.08,depth-0.072), grain_uv, dark)
	w.box(w.solid, p+Vector3(0.055,0.08,0.06), Vector3(width-0.11,h-0.08,depth-0.12), grain_uv, Color("#b08461"))
	var count := maxi(1, roundi(width))
	var gap := (width-0.16)/count
	var front := p+Vector3(0.08,0.08,depth-0.06)
	for k in range(count+1):
		relief(w.solid, front + Vector3(gap*k-0.046,0.011,0), Vector3(0.092,h-0.101,0.047), grain_uv, honey)
	for k in range(count):
		var panel_at := front+Vector3(gap*k+0.101,0.078,0)
		relief(w.solid, panel_at, Vector3(gap-0.202, h-0.237, 0.022), grain_uv, Color("#e8be91"))
		relief(w.volumes, panel_at+Vector3(gap*0.5-0.138, h*0.5-0.142, 0.022),
			Vector3(0.074,0.050,0.024), Rect2(), gold)
	for side in [0.016,width-0.061]:
		w.box(w.solid, p+Vector3(side,0.116,0.126), Vector3(0.044,h-0.162,depth-0.252), grain_uv, honey)


static func emit(w, instances: Array) -> void:
	for inst in instances:
		var c: Vector2i = inst["cell"]
		var parts: Array = inst["parts"]
		var height: float = inst["height"]
		var counter: bool = inst["counter"]
		# The rear strip overlaps the XP standing cell. Keep the slab in
		# front of the occupant's feet and preserve the interaction lane.
		var back := c.y + (1.145 if counter else 1.14)
		var lip := 0.26 if counter else 0.34
		var base: float = w.ground_height(Vector2(c.x + 0.5, c.y + 1.5))
		var y := base + height
		var grain_uv := grain(w, parts)
		for seat in inst["seats"]:
			chair(w, seat, grain_uv)
		var left: float = c.x + parts.front()["bounds"].position.x / 32.0
		var right: float = c.x + parts.size() - 1 + parts.back()["bounds"].end.x / 32.0
		var depth := 0.60 if counter else 1.0
		supports(w, Vector3(left, base, back), right-left, depth, height, grain_uv, counter)
		for j in range(parts.size()):
			var item: Dictionary = parts[j]
			var cut: Rect2i = item["bounds"]
			panel(w, item["top"], c.x+j, back, y, lip, cut.position.y, cut.size.y, cut)
			panel(w, item["mid"], c.x+j, back+lip, y, depth-lip, 0, 12 if counter else 27, cut)
			if counter and (not item["bar"] or (j == 0 and not inst["extension"].is_empty() and inst["extension"][0]["key"].y < c.y)):
				var north: bool = item["bar"]
				var end_z := float(c.y) if north else back + depth
				var arm_length: int = inst["extension"].size()
				var extension_origin := Vector3(c.x+j+0.13, base, end_z - arm_length if north else end_z + 0.012)
				var end_depth := back-c.y if north else (c.y + 2.0 - end_z)
				supports(w, extension_origin, 0.76, end_depth+arm_length-0.012, height, grain_uv, true)
				panel(w, item["top"] if north else item["mid"], c.x+j, end_z, y, end_depth, 0 if north else 12, 19 if north else 20, Rect2i(4, 0, 24, 32))
			var key: Vector3i = item["mid"]["key"]
			var over := piece(w, key.x, key.y, key.z + 1) if key.z + 1 < w.layers.size() else {}
			if not over.is_empty() and w.rule_for(over["id"])["class"] == "ground" and over["mask"] == 0:
				var rect := Rect2i(0, 0, 32, 32)
				panel(w, over, key.x, back + lip, y + 0.009, depth - lip, 0, 32, rect)
		for extra: Dictionary in inst["extension"]:
			var key: Vector3i = extra["key"]
			panel(w, extra, key.x, key.y, y, 1.0, 0, 32, Rect2i(4, 0, 24, 32))

		for prop in inst["props"]:
			var scale := 0.80 if counter else 0.91
			var bounds: Rect2i = prop["bounds"]
			# A low, wide accessory is shown on a shallow slanted plane.
			# Preserve its original silhouette and leave upright bottles at full height.
			if not counter and prop["images"].size() == 1 and bounds.size.x >= 1.35 * bounds.size.y:
				var page: Dictionary = prop["images"][0]
				var key: Vector3i = page["key"]
				var uv: Rect2 = w.tile_region(page["id"], true)
				var size := Vector2(bounds.size) * scale / 32.0
				var anchor := Vector3(key.x+0.5-size.x*0.5,y+0.075,prop["z"]-size.y*0.5)
				w.face(page["id"], key, anchor, Vector2(size.x,0.062), Vector3.ZERO,
					size.y, Rect2(uv.position+Vector2(bounds.position),Vector2(bounds.size)))
				continue
			var top := y + scale * float(prop["foot"]) / 32.0
			for image: Dictionary in prop["images"]:
				var key: Vector3i = image["key"]
				var corner := Vector3(key.x + (1.0 - scale) * 0.5, top, prop["z"])
				w.face(image["id"], key, corner, Vector2.ONE * scale)
				top -= scale
