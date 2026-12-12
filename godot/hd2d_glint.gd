extends Node3D

const XP = preload("res://xp_assets.gd")
const STAR = preload("res://hd2d_glint.gdshader")
const HIDDEN_HEIGHT := 1.10
const KINDS := {"loot": 0.0, "mechanism": 1.0, "recovery": 2.0}

var hints: Dictionary = {}
var follows_live: bool
var material := ShaderMaterial.new()
var player: Node3D
var last_player_xz := Vector2.INF


func page_kind(page: Dictionary) -> String:
	if page.has("interact_hint"):
		return page["interact_hint"] if page["interact_hint"] is String else ""
	return "loot" if page.get("loot_hint", false) else ""


func setup(stage: Node3D, live: bool) -> void:
	follows_live = live
	var quad := QuadMesh.new()
	quad.size = Vector2(1.02, 1.12)
	material.shader = STAR
	for event: Dictionary in stage.map["events"]:
		var pages: Dictionary = {}
		for page: Dictionary in event["pages"]:
			var kind := page_kind(page)
			if KINDS.has(kind):
				pages[int(page["page_index"])] = {
					"kind": KINDS[kind],
					"above_sprite": not str(page.get("character_name", "")).is_empty(),
				}
		if pages.is_empty():
			continue
		var id := int(event["id"])
		var cell := Vector2(event["x"] + 0.5, event["y"] + 0.64)
		var foot := Vector3(cell.x, stage.ground_height(cell), cell.y)
		var offset := HIDDEN_HEIGHT
		var sprite := stage.get_node_or_null("Event%d" % id) as Sprite3D
		if sprite != null and sprite.texture != null:
			foot = sprite.position
			offset = sprite.texture.get_height() / 8.0 * sprite.pixel_size + 0.13
		var star := MeshInstance3D.new()
		star.mesh = quad
		star.material_override = material
		star.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		star.extra_cull_margin = 0.35
		star.visible = false
		star.position = foot + Vector3.UP * offset
		star.set_instance_shader_parameter("phase", fposmod(id * 2.39996, TAU))
		add_child(star)
		hints[id] = {"star": star, "pages": pages, "preview": event.get("default_page_index"), "active": -1}
	update_hints(true)


func update_hints(enabled: bool, events: Dictionary = {}) -> void:
	if hints.is_empty():
		return
	if enabled and is_inside_tree():
		if not is_instance_valid(player):
			player = get_node_or_null("../RGSSActors/Player" if follows_live else "../../Player") as Node3D
		if player != null:
			var position_xz := Vector2(player.global_position.x, player.global_position.z)
			if last_player_xz != position_xz:
				material.set_shader_parameter("player_xz", position_xz)
				last_player_xz = position_xz
	for id: int in hints:
		var hint: Dictionary = hints[id]
		var actor: Node3D = events.get(id)
		var active: Variant = hint["preview"]
		if follows_live:
			active = actor.state.get("page_index") if actor != null else null
		var page := int(active) if active != null else -1
		var star: MeshInstance3D = hint["star"]
		star.visible = enabled and hint["pages"].has(page)
		if not star.visible:
			continue
		var info: Dictionary = hint["pages"][page]
		if hint["active"] != page:
			star.set_instance_shader_parameter("hint_kind", info["kind"])
			hint["active"] = page
		if follows_live:
			star.global_position = actor.head() + Vector3.UP * 0.13 if info["above_sprite"] \
				else actor.global_position + Vector3.UP * HIDDEN_HEIGHT
