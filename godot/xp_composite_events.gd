extends RefCounted

const XP = preload("res://xp_assets.gd")


static func validate_declarations(declarations: Variant) -> String:
	if not declarations is Array:
		return "composite_events must be an array"
	var owners := {}
	for group in declarations:
		if not group is Dictionary or not positive_integer(group.get("map_id")) \
				or not positive_integer(group.get("root_event")) or not valid_pose(group) \
				or not integer(group.get("x")) or not integer(group.get("y")) \
				or group["x"] < 0 or group["y"] < 0 \
				or not group.get("members") is Array or group["members"].is_empty():
			return "Invalid composite root declaration"
		var map_id := int(group["map_id"])
		var root := Vector2i(map_id, int(group["root_event"]))
		if owners.has(root):
			return "Map %03d event %d is declared in more than one composite position" % [root.x, root.y]
		owners[root] = true
		for member in group["members"]:
			if not member is Dictionary or not positive_integer(member.get("event_id")) \
					or not valid_pose(member) or not integer(member.get("dx")) or not integer(member.get("dy")):
				return "Invalid composite member for map %03d event %d" % [root.x, root.y]
			var offset: Variant = member.get("pixel_offset")
			if not offset is Array or offset.size() != 2 or not integer(offset[0]) or not integer(offset[1]):
				return "Invalid composite pixel_offset for map %03d event %d" % [root.x, root.y]
			var key := Vector2i(map_id, int(member["event_id"]))
			# Every member is relative to one root, so a root may never also be a member.
			if owners.has(key):
				return "Map %03d event %d is declared in more than one composite position" % [key.x, key.y]
			owners[key] = true
	return ""


static func integer(value: Variant) -> bool:
	return value is int or (value is float and is_finite(value) and value == floorf(value))


static func positive_integer(value: Variant) -> bool:
	return integer(value) and value > 0


static func valid_pose(part: Dictionary) -> bool:
	return part.get("character_name") is String and not part["character_name"].is_empty() \
		and positive_integer(part.get("page_index")) and integer(part.get("direction")) \
		and int(part["direction"]) in [2, 4, 6, 8] and integer(part.get("pattern")) \
		and part["pattern"] >= 0 and part["pattern"] < 4


static func matches(state: Dictionary, part: Dictionary, cell: Vector2i) -> bool:
	return state.get("page_index") == part["page_index"] \
		and state.get("character_name") == part["character_name"] \
		and state.get("direction") == part["direction"] and state.get("pattern") == part["pattern"] \
		and int(state.get("tile_id", 0)) == 0 and float(state.get("opacity", 0.0)) > 0.0 \
		and not state.get("transparent", false) and not state.get("erased", false) \
		and state.get("x", cell.x) == cell.x and state.get("y", cell.y) == cell.y \
		and is_equal_approx(float(state.get("grid_x", INF)), float(cell.x)) \
		and is_equal_approx(float(state.get("grid_y", INF)), float(cell.y))


# Results are keyed by root event ID. Each result is the approved declaration.
static func resolve_live_events(map_id: int, declarations: Variant, event_states: Dictionary) -> Dictionary:
	if not validate_declarations(declarations).is_empty():
		return {}
	var resolved := {}
	for group: Dictionary in declarations:
		if int(group["map_id"]) != map_id:
			continue
		var root := int(group["root_event"])
		var cell := Vector2i(group["x"], group["y"])
		if not matches(event_states.get(root, {}), group, cell):
			continue
		var complete := true
		for member: Dictionary in group["members"]:
			var member_cell := cell + Vector2i(member["dx"], member["dy"])
			if not matches(event_states.get(int(member["event_id"]), {}), member, member_cell):
				complete = false
				break
		if complete:
			resolved[root] = group
	return resolved


static func default_event_states(events: Array) -> Dictionary:
	var states := {}
	for event: Dictionary in events:
		var page := XP.default_page(event)
		if page.is_empty():
			continue
		var id := int(event["id"])
		var state := page.duplicate()
		state.merge({"id": id, "grid_x": event["x"], "grid_y": event["y"], "x": event["x"], "y": event["y"]})
		states[id] = state
	return states


static func resolve_static_events(map_id: int, declarations: Variant, events: Array) -> Dictionary:
	return resolve_live_events(map_id, declarations, default_event_states(events))


static func set_bounds(figures: Array[Sprite3D]) -> AABB:
	var bounds := AABB()
	for figure in figures:
		if figure.texture == null:
			continue
		var half := figure.get_item_rect().size * (0.5 * figure.pixel_size)
		var radius := half.x + absf(figure.offset.x * figure.pixel_size)
		var extents := Vector3(radius, half.y, radius)
		var sprite_bounds := AABB(figure.position - extents, extents * 2.0)
		bounds = bounds.merge(sprite_bounds) if bounds.has_volume() else sprite_bounds
	for figure in figures:
		figure.custom_aabb = AABB(bounds.position - figure.position, bounds.size)
	return bounds
