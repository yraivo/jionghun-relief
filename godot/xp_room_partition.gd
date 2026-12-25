extends RefCounted

enum Context { SOFT, CLEAR, FOCUS }

const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const SIDES := [Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP]
const BLOCK_BITS := [1, 2, 4, 8]
const MIN_AUTO_ROOM_CELLS := 8
const DOOR_HOLD_SECONDS := 0.085
const TELEPORT_DISTANCE := 2.5

var rooms: Dictionary = {}
var floor_rooms: Dictionary = {}
var owners: Dictionary = {}
var portals: Array[Dictionary] = []
var active_room := 0
var has_context := false
var tuning: Dictionary

var _painted: Dictionary
var _walls: Dictionary
var _visible_rooms := {}
var _walk := {}
var _furniture := {}
var _passage: Array
var _thresholds := {}
var _peek_cells := {}
var _last_point := Vector2.INF
var _pending_room := 0
var _pending_seconds := 0.0
var _last_frame: Dictionary = {}
var _transition_from: Dictionary = {}
var _transition_time := 0.0
var _bound_geometry := false
var _meshes: Array[Dictionary] = []
var _mask_room := -1
var _mask_peek: Dictionary = {}
var _mask_soft := false


func setup(stage: World, options: Dictionary) -> void:
	var walls := {}
	var painted := {}
	for y in stage.size.y:
		for x in stage.size.x:
			var cell := Vector2i(x, y)
			if stage.cutout.has(cell) and not stage.stair_cells.has(cell):
				continue
			for layer in stage.layers.size():
				var id := stage.tile_at(Vector3i(x, y, layer))
				if id < 48 or not stage.assets.tile_info.get(id, {}).get("drawable", true):
					continue
				var rule := stage.rule_for(id)
				if rule.get("projection") == "void":
					continue
				painted[cell] = true
				if rule["class"] == "wall":
					walls[cell] = true
			if stage.sill_heights.has(cell) or stage.auto_indoor_walls.has(cell):
				walls[cell] = true
			if stage.stair_cells.has(cell):
				walls.erase(cell)
	for coords: Array in options.get("floor_cells", []):
		walls.erase(XP.grid(coords))
	build(stage.map, painted, walls, options)
	if not has_context and rooms.size() > 1:
		link_open_rooms()


func build(data: Dictionary, painted: Dictionary, walls: Dictionary, options: Dictionary = {}) -> void:
	tuning = options
	_painted = painted
	_walls = walls
	_passage = data["cells"]["passage_mask"]
	var cuts := {}
	var gates: Array[Dictionary] = []
	for definition: Dictionary in options.get("portals", []):
		var gate: Array[Vector2i] = []
		for coords: Array in definition["cells"]:
			var cell := XP.grid(coords)
			if painted.has(cell) and int(_passage[cell.y][cell.x]) & 15 != 15:
				gate.append(cell)
				cuts[cell] = true
		if not gate.is_empty():
			gates.append({"cells": gate, "door_event": int(definition.get("door_event", 0)),
				"context": bool(definition.get("context", false))})
	for cell: Vector2i in painted:
		if walls.has(cell) and not cuts.has(cell):
			continue
		if int(_passage[cell.y][cell.x]) & 15 == 15:
			_furniture[cell] = true
		else:
			_walk[cell] = true

	for gate in automatic_gates(cuts):
		if gate.any(func(cell: Vector2i) -> bool: return cuts.has(cell)):
			continue
		var candidate := cuts.duplicate()
		for cell: Vector2i in gate:
			candidate[cell] = true
		var pieces := components(candidate)
		var large := {}
		for index in pieces.size():
			if pieces[index]["walk"].size() >= MIN_AUTO_ROOM_CELLS:
				for cell: Vector2i in pieces[index]["walk"]:
					large[cell] = index
		if gate_sides(gate, large).size() >= 2:
			cuts = candidate
			gates.append({"cells": gate, "door_event": 0})

	var groups := components(cuts)
	groups.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return reading_order(a["seed"], b["seed"]))
	merge_components(groups, options.get("merge", []))
	for index in groups.size():
		var room_id := index + 1
		var group: Dictionary = groups[index]
		var bounds := Rect2i(group["floor"][0], Vector2i.ONE)
		for cell: Vector2i in group["floor"]:
			floor_rooms[cell] = room_id
			bounds = bounds.merge(Rect2i(cell, Vector2i.ONE))
		var center := Vector2(bounds.get_center())
		var anchor: Vector2i = group["seed"]
		for cell: Vector2i in group["walk"]:
			if Vector2(cell).distance_squared_to(center) < Vector2(anchor).distance_squared_to(center):
				anchor = cell
		var exits: Array[Vector2i] = []
		for cell: Vector2i in group["walk"]:
			for direction in SIDES.size():
				var next: Vector2i = cell + SIDES[direction]
				if (next.x < 0 or next.y < 0 or next.x >= _passage[0].size() or next.y >= _passage.size()) \
						and int(_passage[cell.y][cell.x]) & BLOCK_BITS[direction] == 0:
					exits.append(cell)
					break
		rooms[room_id] = {"bounds": bounds, "anchor": anchor, "walk": group["walk"], "exits": exits}
	attach_walls()
	var door_events := find_doors(data.get("events", []))
	for gate in gates:
		var branches := gate_sides(gate["cells"], floor_rooms)
		if branches.size() < 2:
			continue
		gate["branches"] = branches
		gate["peek"] = {}
		if gate["door_event"] == 0:
			for cell: Vector2i in gate["cells"]:
				if door_events.has(cell):
					gate["door_event"] = door_events[cell]
					break
		for cell: Vector2i in gate["cells"]:
			_thresholds[cell] = gate
			owners[cell] = branches.keys()
		for room_id in branches:
			var nearby := connected_peek(branches[room_id], room_id) if gate.get("context", false) and gate["cells"].size() == 1 \
				else doorway_peek(branches[room_id], room_id)
			gate["peek"][room_id] = nearby
			_peek_cells.merge(nearby)
		portals.append(gate)
		has_context = has_context or gate.get("context", false)


# A short neck is useful for camera framing, but need not be a closed door.
# Keep a continuous painted set together, including inaccessible ledges
# sharing the same walls. Where doors exist, only link reciprocal passages
# (including traversable sill pixels) and stop at the door itself.
func link_open_rooms() -> void:
	var seen := {}
	for gate in portals:
		if gate.has("context") or gate["door_event"] != 0:
			for cell: Vector2i in gate["cells"]:
				seen[cell] = true
	var doors := not seen.is_empty()
	for start: Vector2i in _walk:
		if seen.has(start):
			continue
		var queue: Array[Vector2i] = [start]
		seen[start] = true
		var linked := {}
		var cursor := 0
		while cursor < queue.size():
			var cell := queue[cursor]
			cursor += 1
			if floor_rooms.has(cell):
				var id: int = floor_rooms[cell]
				if not linked.has(id):
					linked[id] = true
					linked.merge(_visible_rooms.get(id, {}))
			for direction in SIDES.size():
				var next: Vector2i = cell + SIDES[direction]
				if not seen.has(next) and _painted.has(next) and (not doors or reciprocal(cell, next, direction)):
					seen[next] = true
					queue.append(next)
		for id in linked:
			_visible_rooms[id] = linked


func room_visible(id: int) -> bool:
	return id == active_room or _visible_rooms.get(active_room, {}).has(id)


static func reading_order(a: Vector2i, b: Vector2i) -> bool:
	return a.y < b.y or (a.y == b.y and a.x < b.x)


func reciprocal(cell: Vector2i, next: Vector2i, direction: int) -> bool:
	return int(_passage[cell.y][cell.x]) & BLOCK_BITS[direction] == 0 \
		and int(_passage[next.y][next.x]) & BLOCK_BITS[3 - direction] == 0


func solid_side(cell: Vector2i) -> bool:
	return _walls.has(cell) or not _painted.has(cell)


func automatic_gates(cuts: Dictionary) -> Array[Array]:
	var result: Array[Array] = []
	for axis: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN]:
		var across := Vector2i(axis.y, axis.x)
		var runs := {}
		for cell: Vector2i in _walk:
			if cuts.has(cell) or not solid_side(cell - across):
				continue
			var other := cell + across
			var width := 1
			if _walk.has(other) and not cuts.has(other):
				width = 2
			var far := cell + across * width
			if solid_side(far) and (_walls.has(cell - across) or _walls.has(far)):
				runs[cell] = width
		for cell: Vector2i in runs:
			var width: int = runs[cell]
			if runs.get(cell - axis) == width:
				continue
			var gate: Array[Vector2i] = []
			var cursor := cell
			while runs.get(cursor) == width:
				for column in width:
					gate.append(cursor + across * column)
				cursor += axis
			if gate.size() <= 3 * width:
				result.append(gate)
	return result


func components(cuts: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var seen := cuts.duplicate()
	for cell: Vector2i in _painted:
		if seen.has(cell) or not (_walk.has(cell) or _furniture.has(cell)):
			continue
		var queue: Array[Vector2i] = [cell]
		var walkable: Array[Vector2i] = []
		var seed := Vector2i.MAX
		seen[cell] = true
		var cursor := 0
		while cursor < queue.size():
			var from := queue[cursor]
			cursor += 1
			if _walk.has(from):
				walkable.append(from)
				if reading_order(from, seed):
					seed = from
			for direction in SIDES.size():
				var next: Vector2i = from + SIDES[direction]
				if seen.has(next) or not (_walk.has(next) or _furniture.has(next)):
					continue
				# Furniture may divide the walkable floor, but a wall or void never joins it.
				if _walk.has(from) and _walk.has(next) and not reciprocal(from, next, direction):
					continue
				queue.append(next)
				seen[next] = true
		if not walkable.is_empty():
			result.append({"floor": queue, "walk": walkable, "seed": seed})
	return result


func gate_sides(gate: Array, membership: Dictionary) -> Dictionary:
	var branches := {}
	for cell: Vector2i in gate:
		for index in SIDES.size():
			var next: Vector2i = cell + SIDES[index]
			if not _walk.has(next) or not membership.has(next) or gate.has(next) or not reciprocal(cell, next, index):
				continue
			var id: int = membership[next]
			if not branches.has(id):
				branches[id] = []
			if not branches[id].has(next):
				branches[id].append(next)
	return branches


static func merge_components(groups: Array[Dictionary], merges: Array) -> void:
	for anchors: Array in merges:
		var indices: Array[int] = []
		for coords: Array in anchors:
			var cell := XP.grid(coords)
			for index in groups.size():
				if groups[index]["walk"].has(cell) and not indices.has(index):
					indices.append(index)
					break
		indices.sort()
		if indices.size() < 2:
			continue
		var keep := int(indices.pop_front())
		indices.reverse()
		for index in indices:
			groups[keep]["floor"].append_array(groups[index]["floor"])
			groups[keep]["walk"].append_array(groups[index]["walk"])
			groups.remove_at(index)


func attach_walls() -> void:
	var distances := {}
	var queue: Array[Vector3i] = []
	for cell: Vector2i in floor_rooms:
		var id: int = floor_rooms[cell]
		owners[cell] = [id]
		distances[cell] = 0
		queue.append(Vector3i(cell.x, cell.y, id))
	var cursor := 0
	while cursor < queue.size():
		var claim := queue[cursor]
		cursor += 1
		var cell := Vector2i(claim.x, claim.y)
		var distance: int = distances[cell] + 1
		for side: Vector2i in SIDES:
			var next := cell + side
			if not _painted.has(next) or int(distances.get(next, distance)) < distance:
				continue
			if not owners.has(next):
				owners[next] = []
				distances[next] = distance
			if not owners[next].has(claim.z):
				owners[next].append(claim.z)
				queue.append(Vector3i(next.x, next.y, claim.z))


static func find_doors(events: Array) -> Dictionary:
	var doors := {}
	for event: Dictionary in events:
		for page: Dictionary in event["pages"]:
			var graphic := str(page.get("character_name", "")).to_lower()
			if "door" in graphic or "门" in graphic or "扉" in graphic:
				doors[Vector2i(event["x"], event["y"])] = int(event["id"])
				break
	return doors


func doorway_peek(entrances: Array, room_id: int) -> Dictionary:
	var nearby := {}
	for cell: Vector2i in entrances:
		nearby[cell] = 1.0
		for direction in SIDES.size():
			var next: Vector2i = cell + SIDES[direction]
			if _walk.has(next) and floor_rooms.get(next) == room_id and reciprocal(cell, next, direction) and not nearby.has(next):
				nearby[next] = 0.52
	return nearby


func connected_peek(entrances: Array, room_id: int) -> Dictionary:
	var nearby := {}
	var frontier := entrances.duplicate()
	for cell: Vector2i in frontier:
		nearby[cell] = 1.0
	var weights := [0.96, 0.82, 0.63, 0.44, 0.26]
	for weight: float in weights:
		var following: Array[Vector2i] = []
		for cell: Vector2i in frontier:
			for direction in SIDES.size():
				var next: Vector2i = cell + SIDES[direction]
				if floor_rooms.get(next) != room_id or nearby.has(next):
					continue
				if _furniture.has(next):
					nearby[next] = weight * 0.8
				elif _walk.has(next) and reciprocal(cell, next, direction):
					nearby[next] = weight
					following.append(next)
		frontier = following
	return nearby


func reset() -> void:
	active_room = 0
	_last_point = Vector2.INF
	_pending_room = 0
	_pending_seconds = 0.0
	_last_frame = {}
	_transition_from = {}


# An event can stop the player on the far lip of a multi-cell doorway.
# The lip touching exactly one walkable branch already belongs to that side.
func threshold_side(cell: Vector2i, gate: Dictionary) -> int:
	var side := 0
	for room_id: int in gate["branches"]:
		for entrance: Vector2i in gate["branches"][room_id]:
			if cell.distance_squared_to(entrance) == 1:
				if side != 0 and side != room_id:
					return 0
				side = room_id
	return side


func cutaway_door(cell: Vector2i, event_id: int) -> bool:
	var gate: Dictionary = _thresholds.get(cell, {})
	if not gate.get("context", false) or gate["door_event"] != event_id:
		return false
	var side := threshold_side(cell, gate)
	return side > 0 and side != active_room and gate["branches"].has(active_room)


func select_room(point: Vector2, delta: float, override := 0, event_states: Dictionary = {}) -> int:
	var cell := Vector2i(point.floor())
	var warp := _last_point.distance_squared_to(point) > TELEPORT_DISTANCE * TELEPORT_DISTANCE
	_last_point = point
	var candidate := int(floor_rooms.get(cell, 0))
	var claims: Array = owners.get(cell, [])
	var gate: Dictionary = _thresholds.get(cell, {})
	if gate.get("context", false) and gate["cells"].size() > 1 and event_states.has(gate["door_event"]):
		candidate = threshold_side(cell, gate)
	if candidate == 0 and not claims.is_empty():
		candidate = active_room if claims.has(active_room) and not warp else int(claims[0])
	if rooms.has(override):
		candidate = override
		warp = warp or candidate != active_room
	if candidate == 0 and (active_room == 0 or warp):
		candidate = nearest_room(point)
	if candidate == 0 or candidate == active_room:
		_pending_room = 0
		if warp:
			_last_frame = {}
			_transition_from = {}
		return active_room
	var connected := portals.any(func(gate: Dictionary) -> bool:
		return gate["branches"].has(active_room) and gate["branches"].has(candidate))
	if not warp and connected:
		if _pending_room != candidate:
			_pending_room = candidate
			_pending_seconds = 0.0
		_pending_seconds += delta
		if _pending_seconds < DOOR_HOLD_SECONDS:
			return active_room
		_transition_from = _last_frame
		_transition_time = 0.0
	else:
		_transition_from = {}
		_last_frame = {}
	active_room = candidate
	_pending_room = 0
	return active_room


func nearest_room(point: Vector2) -> int:
	var best := INF
	var result := 0
	for id in rooms:
		for cell: Vector2i in rooms[id]["walk"]:
			var distance := point.distance_squared_to(Vector2(cell) + Vector2(0.5, 0.5))
			if distance < best:
				best = distance
				result = id
	return result


func frame_room(foot: Vector3, head: Vector3, pitch: float, yaw: float, fov: float, aspect: float,
		zoom: float, delta: float, view_yaw := NAN) -> Dictionary:
	var room: Dictionary = rooms[active_room]
	var area := Rect2(room["bounds"])
	var horizontal := Vector3(sin(yaw), 0.0, cos(yaw))
	var right := Vector3.UP.cross(horizontal)
	var span_x := area.size.dot(Vector2(absf(right.x), absf(right.z)))
	var span_depth := area.size.dot(Vector2(absf(horizontal.x), absf(horizontal.z)))
	var half_angle := tan(fov * 0.5)
	var width := (span_x + 1.25) / (2.0 * half_angle * aspect * 0.84)
	var height := (span_depth * sin(pitch) + 1.65) / (2.0 * half_angle * 0.82)
	var distance := clampf(maxf(width, height), float(tuning.get("min_distance", 12.5)),
		float(tuning.get("max_distance", 19.5))) * zoom
	var point := Vector2(foot.x, foot.z)
	var margin := Vector2(distance * half_angle * aspect * 0.71,
		distance * half_angle * 0.58 / maxf(0.25, sin(pitch)))
	margin = margin.min(area.size * 0.5)
	var aim := (point - Vector2(horizontal.x, horizontal.z) * 0.55).clamp(area.position + margin, area.end - margin)
	if floor_rooms.get(Vector2i(aim.floor())) != active_room:
		var nearest := INF
		var desired := aim
		for cell: Vector2i in room["walk"]:
			var center := Vector2(cell) + Vector2(0.5, 0.5)
			var squared := center.distance_squared_to(desired)
			if squared < nearest:
				nearest = squared
				aim = center
	var target := Vector3(aim.x, foot.y + 0.68, aim.y)
	if tuning.has("target_offset"):
		var offset: Array = tuning["target_offset"]
		target += Vector3(offset[0], 0.0, offset[1])
	if not _transition_from.is_empty():
		var duration := maxf(0.001, float(tuning.get("transition_seconds", 0.30)))
		_transition_time = minf(duration, _transition_time + delta)
		var weight := smoothstep(0.0, duration, _transition_time)
		target = (_transition_from["target"] as Vector3).lerp(target, weight)
		distance = lerpf(float(_transition_from["distance"]), distance, weight)
		if _transition_time >= duration:
			_transition_from = {}
	elif not _last_frame.is_empty() and delta > 0.0:
		target = (_last_frame["target"] as Vector3).lerp(target, 1.0 - exp(-delta * 10.0))
	# Keep the root's full silhouette and nearby thresholds inside the perspective safe area.
	var safe_points: Array[Vector3] = [foot, head]
	var exits: Array = room["exits"].duplicate()
	for gate in portals:
		exits.append_array(gate["branches"].get(active_room, []))
	for cell: Vector2i in exits:
		var entrance := Vector2(cell) + Vector2(0.5, 0.5)
		if point.distance_squared_to(entrance) <= 9.0:
			safe_points.append(Vector3(entrance.x, foot.y, entrance.y))
	if is_finite(view_yaw):
		horizontal = Vector3(sin(view_yaw), 0.0, cos(view_yaw))
		right = Vector3.UP.cross(horizontal)
	var backwards := horizontal * cos(pitch) + Vector3.UP * sin(pitch)
	var up := backwards.cross(right)
	var low := -Vector2.INF
	var high := Vector2.INF
	for safe in safe_points:
		var relative := safe - target
		var depth := maxf(0.1, distance - backwards.dot(relative))
		var offset := Vector2(right.dot(relative), up.dot(relative))
		var limit := Vector2(aspect * 0.87, 0.80) * (depth * half_angle)
		var next_low := low.max(offset - limit)
		var next_high := high.min(offset + limit)
		if next_low.x <= next_high.x and next_low.y <= next_high.y:
			low = next_low
			high = next_high
	var correction := Vector2.ZERO.clamp(low, high)
	target += right * correction.x + up * correction.y
	_last_frame = {"target": target, "distance": distance}
	return _last_frame


func update_peek(point: Vector2, event_states: Dictionary, context := Context.SOFT) -> Dictionary:
	var result := {}
	if context == Context.FOCUS:
		return result
	for gate in portals:
		if not gate["branches"].has(active_room):
			continue
		var door: Dictionary = event_states.get(gate["door_event"], {})
		if door.get("page_index") != null and not door.get("through", false) \
				and (not str(door.get("character_name", "")).is_empty() or int(door.get("tile_id", 0)) >= XP.TILESET_START):
			continue
		var distance := INF
		for cell: Vector2i in gate["cells"]:
			var origin := Vector2(cell)
			distance = minf(distance, point.distance_to(point.clamp(origin, origin + Vector2.ONE)))
		var weight := 0.70 * (1.0 - smoothstep(0.15, 1.3, distance))
		if gate.get("context", false):
			weight = lerpf(0.46, 0.94, 1.0 - smoothstep(0.2, 3.8, distance))
		if weight <= 0.0:
			continue
		for id in gate["peek"]:
			if id != active_room:
				for cell: Vector2i in gate["peek"][id]:
					result[cell] = maxf(result.get(cell, 0.0), weight * gate["peek"][id][cell])
	return result


func visibility(cell: Vector2i, masked: bool, peek: Dictionary = {}) -> float:
	if not masked or owners.get(cell, []).any(room_visible):
		return 1.0
	return float(peek.get(cell, 0.0))


func geometry_cell(center: Vector3) -> Vector2i:
	var point := Vector2(center.x, center.z)
	var cell := Vector2i(point.floor())
	if owners.has(cell):
		return cell
	# Plinth and wall faces can sit exactly on the edge of their owning tile.
	for offset: Vector2 in [Vector2.LEFT, Vector2.UP, Vector2(-1, -1), Vector2.RIGHT, Vector2.DOWN]:
		var neighbor := Vector2i((point + offset * 0.035).floor())
		if owners.has(neighbor):
			return neighbor
	return cell


func geometry_region(cell: Vector2i) -> Variant:
	var claims: Array = owners.get(cell, [])
	if _peek_cells.has(cell) or claims.size() > 1:
		return cell
	return int(claims[0]) if claims.size() == 1 else 0


func face_region(center: Vector3, a: Vector3, b: Vector3, c: Vector3) -> Variant:
	var cell := geometry_cell(center)
	if owners.get(cell, []).size() > 1:
		# A vertical face on the edge of a shared wall belongs to its own side.
		var side := cell
		if is_equal_approx(center.x, float(cell.x)) and is_equal_approx(a.x, b.x) and is_equal_approx(a.x, c.x):
			side += Vector2i.LEFT
		elif is_equal_approx(center.z, float(cell.y)) and is_equal_approx(a.z, b.z) and is_equal_approx(a.z, c.z):
			side += Vector2i.UP
		if owners.get(side, []).size() == 1:
			cell = side
	return geometry_region(cell)


func bind_geometry(stage: World, emitters: Array[Dictionary]) -> void:
	if _bound_geometry:
		return
	_bound_geometry = true
	# Keep the original cave mesh when every camera region shares one
	# visible area. Sloping wall and rim faces can straddle the grid edge.
	if stage.is_cave_style() and not has_context \
			and (rooms.size() == 1 or _visible_rooms.get(1, {}).size() == rooms.size()):
		return
	var excluded := {}
	for item in emitters:
		excluded[item["emitter"]] = true
	var container := Node3D.new()
	container.name = "RoomGeometry"
	stage.add_child(container)
	for child in stage.get_children():
		var source := child as MeshInstance3D
		if source == null or excluded.has(source) or not source.mesh is ArrayMesh:
			continue
		var entry := {"source": source, "visible": source.visible, "transparency": source.transparency, "parts": {}}
		if not source.transform.is_equal_approx(Transform3D.IDENTITY):
			entry["region"] = geometry_region(geometry_cell(source.position))
			_meshes.append(entry)
			continue
		var regions := {}
		for surface in source.mesh.get_surface_count():
			split_surface(source, surface, regions)
		if regions.size() <= 1:
			if not regions.is_empty():
				entry["region"] = regions.keys()[0]
				_meshes.append(entry)
			continue
		for key in regions:
			var part := MeshInstance3D.new()
			part.mesh = regions[key]
			part.material_override = source.material_override
			part.material_overlay = source.material_overlay
			part.sorting_offset = source.sorting_offset
			part.cast_shadow = source.cast_shadow
			part.layers = source.layers
			part.hide()
			container.add_child(part)
			entry["parts"][key] = part
		_meshes.append(entry)


func split_surface(source: MeshInstance3D, surface: int, regions: Dictionary) -> void:
	if source.mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
		return
	var arrays := source.mesh.surface_get_arrays(surface)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices := PackedInt32Array(range(vertices.size())) if arrays[Mesh.ARRAY_INDEX] == null else arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
	var buckets := {}
	var index := 0
	while index < indices.size():
		var a := vertices[indices[index]]
		var b := vertices[indices[index + 1]]
		var c := vertices[indices[index + 2]]
		var length := 3
		var center := (a + b + c) / 3.0
		# Keep both triangles of each batched tile face in the same room.
		if index + 5 < indices.size() and indices[index + 3] == indices[index + 2] and indices[index + 4] == indices[index + 1]:
			length = 6
			center = (a + b + c + vertices[indices[index + 5]]) * 0.25
		var key: Variant = face_region(center, a, b, c)
		if not buckets.has(key):
			buckets[key] = []
		var bucket: Array = buckets[key]
		for offset in length:
			bucket.append(indices[index + offset])
		index += length
	for key in buckets:
		if not regions.has(key):
			regions[key] = ArrayMesh.new()
		var mesh: ArrayMesh = regions[key]
		var material := source.get_active_material(surface)
		var subset := subset_surface(arrays, PackedInt32Array(buckets[key]), vertices.size())
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, subset)
		mesh.surface_set_material(mesh.get_surface_count() - 1, material)


static func subset_surface(source: Array, indices: PackedInt32Array, vertex_count: int) -> Array:
	var slots := {}
	var unique := PackedInt32Array()
	var mapped := PackedInt32Array()
	mapped.resize(indices.size())
	for index in indices.size():
		var id := indices[index]
		if not slots.has(id):
			slots[id] = unique.size()
			unique.append(id)
		mapped[index] = slots[id]
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_INDEX] = mapped
	for attribute in Mesh.ARRAY_INDEX:
		var data: Variant = source[attribute]
		if data == null or data.is_empty():
			continue
		@warning_ignore("integer_division")
		var stride: int = data.size() / vertex_count
		var compact: Variant = data.slice(0, 0)
		compact.resize(unique.size() * stride)
		for index in unique.size():
			for component in stride:
				compact[index * stride + component] = data[unique[index] * stride + component]
		arrays[attribute] = compact
	return arrays


func region_weight(region: Variant, masked: bool, peek: Dictionary) -> float:
	if region is Vector2i:
		return visibility(region, masked, peek)
	return 1.0 if not masked or room_visible(region) else 0.0


func apply_geometry_mask(masked: bool, peek: Dictionary, soft := false) -> void:
	var selected := active_room if masked else 0
	if selected == _mask_room and peek == _mask_peek and soft == _mask_soft:
		return
	_mask_room = selected
	_mask_peek = peek
	_mask_soft = soft
	for entry in _meshes:
		var source: MeshInstance3D = entry["source"]
		var parts: Dictionary = entry["parts"]
		if parts.is_empty():
			var weight := region_weight(entry["region"], masked, peek)
			source.visible = bool(entry["visible"]) and weight > 0.001
			source.transparency = maxf(float(entry["transparency"]), 1.0 - weight)
			source.set_instance_shader_parameter("neighbor_softness", 1.0 if soft and weight < 0.999 else 0.0)
		else:
			source.visible = bool(entry["visible"]) and not masked
			for key in parts:
				var part: MeshInstance3D = parts[key]
				var weight := region_weight(key, true, peek) if masked else 0.0
				part.visible = bool(entry["visible"]) and weight > 0.001
				if part.visible:
					part.transparency = maxf(float(entry["transparency"]), 1.0 - weight)
					part.set_instance_shader_parameter("neighbor_softness", 1.0 if soft and weight < 0.999 else 0.0)
