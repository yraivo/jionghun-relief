extends RefCounted
## Display-only. The pack indexes literal transfers by XP event and page.
## Never infer an exit from a graphic, a prefetch hint or a landing point.

const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const Rooms = preload("res://xp_room_partition.gd")
const SPILL = preload("res://portal_light.gdshader")
const DIRECTIONS := {"north": Vector2.UP, "south": Vector2.DOWN, "east": Vector2.RIGHT, "west": Vector2.LEFT}
const HOURS := ["day", "dusk", "night"]

var tilesets := {}
var profiles := {}
var palettes := {}
var gates: Array[Dictionary] = []
var watched := {}
var free_roam := false


func index_maps(entries: Array) -> void:
	for entry: Dictionary in entries:
		if not entry.get("classic_only", false):
			tilesets[int(entry["map_id"])] = int(entry["tileset_id"])


func setup(world: World, lights: Node3D, pack: Dictionary, rules: String, exports: String, preview: bool) -> void:
	gates.clear()
	watched.clear()
	var config: Dictionary = pack.get("portal_light", {})
	if not config.get("enabled", false):
		return
	var sources: Array = config["sources"].get(str(int(world.map["map_id"])), [])
	if sources.is_empty():
		return
	# The standalone capture runner does not load the warp menu.
	if tilesets.is_empty():
		index_maps(XP.read_json(exports.path_join("maps_index.json"), true).get("maps", []))
	var events := {}
	for event: Dictionary in world.map["events"]:
		events[int(event["id"])] = event
	var local: String = world.layout.get("atmosphere", world.rules.get("atmosphere", ""))
	for source: Dictionary in sources:
		var target := int(source["to"])
		if not tilesets.has(target):
			continue
		if not palettes.has(target):
			palettes[target] = destination(target, rules, pack, config)
		var palette: Dictionary = palettes[target]
		if palette.is_empty() or palette["profile"] == local:
			continue
		add_gate(world, lights, source, events, palette["colors"])
	if preview:
		var defaults := {}
		for id in watched:
			defaults[id] = XP.default_page(events[id])
		sync(defaults, {}, true)


func destination(id: int, rules: String, pack: Dictionary, config: Dictionary) -> Dictionary:
	var sheet: int = tilesets[id]
	var warm: bool = config["hearth_tilesets"].any(func(value: Variant) -> bool: return int(value) == sheet)
	if not profiles.has(sheet):
		var path := rules.path_join("tilesets/tileset_%03d.json" % sheet)
		profiles[sheet] = XP.read_json(path, true).get("atmosphere", "")
	var layout := XP.read_json(rules.path_join("maps/map_%03d.json" % id), true)
	var profile: String = layout.get("atmosphere", profiles[sheet])
	var sky: Dictionary = pack.get("atmospheres", {}).get(profile, {})
	var colors: Array[Color] = []
	for i in HOURS.size():
		var hour: String = HOURS[i]
		var sun: String = layout.get("environment", {}).get(hour, {}).get("sun", sky.get(hour, {}).get("sun", ""))
		if not warm and sun.is_empty():
			return {}
		var color := Color(config["hearth"] if warm else sun).srgb_to_linear()
		if not warm and i == 2:
			color = color.lerp(Color(config["moon"]).srgb_to_linear(), 0.55)
		colors.append(color * float(config["energy"][i]))
	return {"profile": profile, "colors": colors}


func add_gate(world: World, lights: Node3D, source: Dictionary, events: Dictionary, colors: Array[Color]) -> void:
	var required := {}
	var cells := {}
	var center := Vector2.ZERO
	var shape: String = source["shape"]
	var page := int(source["page"])
	for value in source["events"]:
		var id := int(value)
		var event: Dictionary = events.get(id, {})
		if event.is_empty() or page < 1 or page > event["pages"].size():
			return
		var definition: Dictionary = event["pages"][page - 1]
		if int(definition["trigger"]) not in [0, 1, 2] or int(definition["move_type"]) != 0:
			return
		required[id] = page
		cells[id] = Vector2(event["x"], event["y"])
		center += cells[id]
		if shape == "door" and not definition["character_name"].is_empty():
			var mount := world.fixture_placement(Vector2i(cells[id]), definition["character_name"])
			if mount.has("position"):
				center.y += float(mount.position[2]) - cells[id].y - 0.5
	for key in source.get("requires", {}):
		if not events.has(int(key)):
			return
		required[int(key)] = int(source["requires"][key])
	watched.merge(required)
	center = center / cells.size() + Vector2(0.5, 0.5)
	var inward: Vector2 = DIRECTIONS[source["inward"]]
	var half_width := 0.42 * float(source.get("width", cells.size()))
	var road := shape == "road"
	var steps := shape == "steps"
	var cave := shape == "cave"
	if shape == "opening":
		# RM often puts the trigger on the cut edge of the foreground wall.
		center += inward * 0.56
	elif cave:
		# The painted mouth spans the rock face behind the walkable apron.
		center += inward * 0.28
		half_width *= 1.30
	var reach := 2.65 if road else (1.55 if steps else 2.25)
	var height := world.ground_height(center + inward * 0.60)
	var material := ShaderMaterial.new()
	material.shader = SPILL
	material.set_shader_parameter("half_width", half_width)
	material.set_shader_parameter("reach", reach)
	material.set_shader_parameter("softness", 0.75 if road else (0.43 if cave else 0.16))
	material.set_shader_parameter("steps", steps)
	material.set_shader_parameter("door", shape == "door")
	material.set_shader_parameter("cave", cave)
	# Bound the depth lookup to the receiving surfaces. Most thresholds only
	# have a low floor pool, even at close indoor camera distances.
	var extent := 0.96 if steps else (0.55 if cave else 0.4)
	var top := 1.48 if shape == "door" else extent
	var lift := (top - extent) * 0.5
	material.set_shader_parameter("lift", lift)
	var volume := BoxMesh.new()
	volume.size = Vector3(half_width * 2.0 + 2.6, top + extent, reach + 1.0)
	var node := MeshInstance3D.new()
	node.name = "Threshold%dPage%d" % [int(source["events"][0]), page]
	node.mesh = volume
	node.material_override = material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.rotation.y = atan2(inward.x, inward.y)
	node.position = Vector3(center.x, height + lift, center.y) + node.basis.z * (reach * 0.5)
	node.hide()
	lights.add_child(node)
	gates.append({"node": node, "required": required, "cells": cells, "active": false,
		"route": source.get("move_route", false),
		"room": Vector2i((center + inward * 0.9).floor()), "colors": colors,
		"start": Color.BLACK, "color": Color.BLACK})


func sync(states: Dictionary, dirty: Dictionary, full: bool, roam: bool = false) -> void:
	if free_roam != roam:
		free_roam = roam
		full = true
	if not full:
		for id in dirty:
			if watched.has(id):
				full = true
				break
		if not full:
			return
	for gate in gates:
		# The debug roam interpreter blocks direct set-move-route commands.
		var active: bool = not (free_roam and gate.route)
		for id in gate.required:
			var state: Dictionary = states.get(id, {})
			if state.get("page_index") != gate.required[id]:
				active = false
				break
			# A forced route may move an event away from the authored sill.
			if gate.cells.has(id) and state.has("grid_x") and Vector2(state.grid_x, state.grid_y) != gate.cells[id]:
				active = false
				break
		gate.active = active
		gate.node.visible = active


func mask_rooms(rooms: Rooms, masked: bool, peek: Dictionary) -> void:
	for gate in gates:
		gate.node.visible = gate.active and rooms.visibility(gate.room, masked, peek) > 0.5


func begin_transition() -> void:
	for gate in gates:
		gate.start = gate.color


func set_hour(index: int, weight: float) -> void:
	for gate in gates:
		gate.color = gate.start.lerp(gate.colors[index], weight)
		gate.node.material_override.set_shader_parameter("radiance", Vector3(gate.color.r, gate.color.g, gate.color.b))
