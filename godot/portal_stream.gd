extends SubViewport

# At most one private destination. A hint can be wrong: it never selects a
# destination, advances an interpreter, or substitutes speculative event pages.
const XP = preload("res://xp_assets.gd")
const World = preload("res://world_builder.gd")
const Daylight = preload("res://daylight.gd")
const Actors = preload("res://rgss_actors.gd")

enum Phase { IDLE, GEOMETRY, LIGHTS, ACTORS, READY }
const MAX_TILES := 16384

var export_dir: String
var game_dir: String
var pack_dir: String
var pack: Dictionary
var worker := Thread.new()
var target := 0
var phase := Phase.IDLE
var stage: World
var lamps: Daylight
var actors: Actors
var failed := 0
var retry_at := 0


func setup(folder: String, exports: String, rules: String, settings: Dictionary) -> void:
	game_dir = folder
	export_dir = exports
	pack_dir = rules
	pack = settings
	size = Vector2i(64, 36)
	own_world_3d = true
	render_target_update_mode = SubViewport.UPDATE_DISABLED
	process_mode = Node.PROCESS_MODE_DISABLED


static func read_plan(id: int, exports: String, rules: String, settings: Dictionary, optional: bool) -> Dictionary:
	var data := XP.read_json(exports.path_join("map_%03d/map.json" % id), optional)
	if data.is_empty() or int(data.get("map_id", 0)) != id:
		return {}
	var tileset_id := int(data["tileset"]["id"])
	var config := XP.read_json(rules.path_join("maps/map_%03d.json" % id), true)
	var tileset := XP.read_json(rules.path_join("tilesets/tileset_%03d.json" % tileset_id), true)
	if not config.is_empty() and (int(config.get("schema_version", 1)) != 1 or int(config.get("map_id", 0)) != id or int(config.get("tileset_id", tileset_id)) != tileset_id):
		push_warning("Ignoring incompatible map rules for %03d" % id)
		config = {}
	if not tileset.is_empty() and (int(tileset.get("schema_version", 0)) != 1 or int(tileset.get("tileset_id", 0)) != tileset_id):
		push_warning("Ignoring incompatible tileset rules for %03d" % tileset_id)
		tileset = {}
	config.merge(settings.get("map_defaults", {}))
	config["composite_events"] = settings.get("composite_events", [])
	if config.has("sky_void"):
		tileset["sky_void"] = config["sky_void"]
	return {"data": data, "tileset": tileset, "config": config}


# This method runs on a worker. No scene-tree access or GPU resource creation.
static func bake(destination: World, id: int, folder: String, exports: String, rules: String,
		settings: Dictionary, hero_name: String, need_canopy: bool) -> bool:
	var plan := read_plan(id, exports, rules, settings, true)
	if plan.is_empty():
		return false
	var data: Dictionary = plan["data"]
	if int(data["width"]) * int(data["height"]) > MAX_TILES:
		return false
	destination.prepare_geometry(folder, data, plan["tileset"], plan["config"], true)
	if need_canopy and World.Spatial.has_word(str(data["tileset"]["name"]).to_lower(), ["森林", "树林", "forest", "woods"]):
		destination.set_meta("canopy_pixels", Daylight.canopy_image())
	if not hero_name.is_empty():
		destination.assets.named_image("Characters", hero_name)
	for event: Dictionary in data["events"]:
		var graphic := str(XP.default_page(event).get("character_name", ""))
		if not graphic.is_empty():
			destination.assets.named_image("Characters", graphic)
	return true


func poll(id: int, time_state: int, hero: Dictionary) -> void:
	# Suppress repeated attempts at the same door only while its hint is active.
	# Leaving the door or landing on the map allows the next visit to prefetch.
	if failed != id:
		failed = 0
	if worker.is_started():
		if worker.is_alive():
			return
		if worker.wait_to_finish() != true:
			failed = target if target == id else 0
			discard()
			return
		phase = Phase.GEOMETRY
	if target != 0 and id != 0 and target != id:
		discard()
	if target == 0:
		if id <= 0 or id == failed or Time.get_ticks_msec() < retry_at:
			return
		if not FileAccess.file_exists(export_dir.path_join("map_%03d/map.json" % id)):
			retry_at = Time.get_ticks_msec() + 80
			return
		stage = World.new()
		stage.name = "Map%03d" % id
		target = id
		var settings := {"map_defaults": pack.get("map_defaults", {}), "composite_events": pack.get("composite_events", [])}
		var job := bake.bind(stage, id, game_dir, export_dir, pack_dir, settings.duplicate(true),
			str(hero.get("character_name", "")), Daylight.canopy_cookie == null)
		if worker.start(job, Thread.PRIORITY_LOW) != OK:
			failed = id
			discard()
		return
	match phase:
		Phase.GEOMETRY:
			stage.realize(true)
			add_child(stage)
			phase = Phase.LIGHTS
		Phase.LIGHTS:
			if stage.has_meta("canopy_pixels"):
				if Daylight.canopy_cookie == null:
					Daylight.canopy_cookie = ImageTexture.create_from_image(stage.get_meta("canopy_pixels"))
				stage.remove_meta("canopy_pixels")
			lamps = Daylight.new()
			lamps.name = "Daylight"
			add_child(lamps)
			lamps.setup(stage, pack, stage.layout)
			lamps.set_state(time_state, true)
			phase = Phase.ACTORS
		Phase.ACTORS:
			actors = Actors.new()
			actors.name = "RGSSActors"
			stage.add_child(actors)
			actors.setup(stage, pack.get("composite_events", []))
			actors.prepare_events(hero)
			phase = Phase.READY


func ready_for(id: int) -> bool:
	return id == target and phase == Phase.READY


func release() -> void:
	remove_child(lamps)
	remove_child(stage)
	stage = null
	lamps = null
	actors = null
	target = 0
	phase = Phase.IDLE


func discard() -> void:
	if lamps != null:
		lamps.free()
	if stage != null:
		stage.free()
	stage = null
	lamps = null
	actors = null
	target = 0
	phase = Phase.IDLE


func _exit_tree() -> void:
	if worker.is_started():
		worker.wait_to_finish()
	if stage != null and not stage.is_inside_tree() and stage.get_parent() == null:
		stage.free()
