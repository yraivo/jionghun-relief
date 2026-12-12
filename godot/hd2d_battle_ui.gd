extends CanvasLayer

const XP = preload("res://xp_assets.gd")
const BACKDROP = preload("res://hd2d_battle_backdrop.gdshader")
const SPRITE = preload("res://hd2d_battle_sprite.gdshader")
const PICTURE = preload("res://rgss_picture.gdshader")
const SIZE := Vector2(1280, 720)
const INK := Color("#f8efd9")
const GOLD := Color("#edc879")
const MUTED := Color("#c0b59e")
const HP := Color("#92cd9c")
const SP := Color("#7ac7df")
const PANEL := Color(0.037, 0.050, 0.060, 0.94)

var canvas := Node2D.new()
var base := Node2D.new()
var backdrop := Sprite2D.new()
var field := Node2D.new()
var effects := Node2D.new()
var hud := Node2D.new()
var picture_layer := Node2D.new()
var story := Node2D.new()
var assets: XP
var font: Font
var animations: Dictionary
var battle_textures := XP.TextureCache.new(XP.ART_TEXTURE_LIMIT)
var icons := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var pictures: Dictionary = {}
var figures: Dictionary = {}
var plays: Array[Dictionary] = []
var numbers: Array[Dictionary] = []
var panel_styles: Dictionary = {}
var blend_shaders: Array[Shader] = [SPRITE]
var picture_shaders: Array[Shader] = [PICTURE]
var shadow_texture: GradientTexture2D
var state: Dictionary = {}
var battle_id := -1
var last_event_id := 0
var receipt_tick := 0
var tick_rate := 70.0
var time_since_tick := 0.0
var seconds := 0.0
var command_key := ""
var command_open := 0.0
var result_open := 0.0
var field_shake := 0.0


func setup(game: String, exports: String, typeface: Font) -> void:
	layer = 9
	hide()
	font = typeface
	assets = XP.new(game, {"used_tiles": []}, false)
	animations = XP.read_json(exports.path_join("animations.json"), true)
	add_child(canvas)
	canvas.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	base.draw.connect(draw_base)
	for node in [base, backdrop, field, effects, hud, picture_layer, story]:
		canvas.add_child(node)
	base.z_index = -8
	backdrop.z_index = -6
	effects.z_index = 60
	hud.z_index = 80
	picture_layer.z_index = 100
	story.z_index = 220
	backdrop.centered = false
	backdrop.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	backdrop.material = shader_material(BACKDROP)
	hud.draw.connect(draw_hud)
	story.draw.connect(draw_story)
	for operation in ["blend_add", "blend_sub"]:
		var effect_shader := Shader.new()
		effect_shader.code = SPRITE.code.replace("blend_mix", operation)
		blend_shaders.append(effect_shader)
		var picture_shader := Shader.new()
		picture_shader.code = PICTURE.code.replace("blend_mix", operation)
		picture_shaders.append(picture_shader)
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.26, 0.71, 1.0])
	gradient.colors = PackedColorArray([Color(0.01, 0.02, 0.03, 0.65),
		Color(0.01, 0.02, 0.03, 0.55), Color(0.01, 0.02, 0.03, 0.12), Color.TRANSPARENT])
	shadow_texture = GradientTexture2D.new()
	shadow_texture.gradient = gradient
	shadow_texture.fill = GradientTexture2D.FILL_RADIAL
	shadow_texture.fill_from = Vector2(0.5, 0.5)
	shadow_texture.fill_to = Vector2(1.0, 0.5)
	shadow_texture.width = 128
	shadow_texture.height = 128


static func shader_material(shader: Shader) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = shader
	return material


func texture(folder: String, name: String) -> Texture2D:
	if name.is_empty():
		return null
	var cache := icons if folder == "Icons" else battle_textures
	return cache.fetch(folder + "/" + name, assets.named_image.bind(folder, name))


func observe(metadata: Dictionary) -> int:
	var next: Variant = metadata.get("battle")
	if next is Dictionary:
		if battle_id != int(next.get("id", 0)) or state.has("gameover") != next.has("gameover"):
			reset_field()
			battle_id = int(next.get("id", 0))
		state = next
		receipt_tick = int(metadata["seq"])
		tick_rate = maxf(1.0, float(metadata["fps"]))
		time_since_tick = 0.0
	elif not state.is_empty():
		reset_field()
		state = {}
	var ack := 0
	for event in metadata.get("battle_events", []):
		var id := int(event["id"])
		ack = maxi(ack, id)
		if id <= last_event_id:
			continue
		last_event_id = id
		if next is Dictionary and int(event["battle"]) == battle_id and not state.has("gameover"):
			receive_event(event)
	return ack


func reset_field() -> void:
	backdrop.texture = null
	battle_textures.clear()
	for parent in [field, effects, picture_layer]:
		for child in parent.get_children():
			parent.remove_child(child)
			child.queue_free()
	figures.clear()
	pictures.clear()
	plays.clear()
	numbers.clear()
	command_key = ""
	command_open = 0.0
	result_open = 0.0
	field_shake = 0.0


func show_native(wanted: bool) -> bool:
	visible = wanted and not state.is_empty()
	return visible


func _process(delta: float) -> void:
	if state.is_empty():
		return
	time_since_tick += delta * tick_rate
	seconds += delta
	if not visible:
		return
	var view := get_viewport().get_visible_rect().size
	var factor := minf(view.x / SIZE.x, view.y / SIZE.y)
	canvas.scale = Vector2.ONE * factor
	canvas.position = (view - SIZE * factor) * 0.5
	if state.has("gameover"):
		set_backdrop(texture("Gameovers", state["gameover"]), Vector4.ZERO)
	else:
		var screen: Dictionary = state["screen"]
		field_shake = lerpf(field_shake, -float(screen["shake"]) * 1.75, 1.0 - exp(-delta * 36.0))
		set_backdrop(texture("Battlebacks", state["battleback_name"]), rgba_vector(screen["tone"]))
		backdrop.position.x += field_shake
		update_figures("enemy", state["enemies"], delta)
		update_figures("actor", state["actors"], delta)
		update_plays(delta)
		update_pictures()
	var key := current_window()
	if command_key != key:
		command_key = key
		command_open = 0.0
	command_open = move_toward(command_open, 1.0, delta * 7.0)
	result_open = move_toward(result_open, 1.0 if state.get("result") != null else 0.0, delta * 5.0)
	hud.queue_redraw()
	story.queue_redraw()


func set_backdrop(image: Texture2D, tone: Vector4) -> void:
	backdrop.texture = image
	backdrop.position = Vector2.ZERO
	if image == null:
		return
	if state.has("gameover"):
		backdrop.scale = Vector2.ONE * (SIZE.y / image.get_height())
		backdrop.position.x = (SIZE.x - image.get_width() * backdrop.scale.x) * 0.5
	else:
		backdrop.scale = SIZE / image.get_size()
	backdrop.material.set_shader_parameter("tone", tone)


static func key_for(side: String, index: int) -> String:
	return "%s/%d" % [side, index]


func figure_for(key: String) -> Dictionary:
	if not figures.has(key):
		var sprite := Sprite2D.new()
		var shadow := Sprite2D.new()
		sprite.centered = false
		sprite.material = shader_material(SPRITE)
		shadow.texture = shadow_texture
		shadow.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		shadow.z_index = -1
		field.add_child(shadow)
		field.add_child(sprite)
		figures[key] = {"sprite": sprite, "shadow": shadow, "hp": -1.0, "sp": -1.0, "atb": -1.0,
			"flash_at": -1000, "fall_at": -1000, "impact_at": -1000, "hit_flash": Vector4.ZERO,
			"foot": Vector2.ZERO, "bounds": Rect2(), "data": {}, "loop": 0}
	return figures[key]


func update_figures(side: String, battlers: Array, delta: float) -> void:
	var actor := side == "actor"
	var present := {}
	var alpha := 1.0 - exp(-delta * 15.0)
	for entry in battlers:
		var key := key_for(side, int(entry["index"]))
		present[key] = true
		var figure := figure_for(key)
		var sprite: Sprite2D = figure["sprite"]
		var shadow: Sprite2D = figure["shadow"]
		var prior: Dictionary = figure["data"]
		var changed := int(prior.get("id", 0)) != int(entry["id"])
		figure["data"] = entry
		var ratios := {"hp": float(entry["hp"]) / maxf(1.0, float(entry["maxhp"])),
			"sp": float(entry["sp"]) / maxf(1.0, float(entry["maxsp"])),
			"atb": float(entry["atb_ratio"]) if entry["atb_ratio"] != null else 0.0}
		for stat in ratios:
			var ratio: float = ratios[stat]
			var current := float(figure[stat])
			figure[stat] = ratio if changed or current < 0.0 else lerpf(current, ratio, alpha)
		var focus_x := 168.0 + float(entry["screen_x"]) * 1.62 if actor else 75.0 + float(entry["screen_x"]) * 1.77
		if not actor and battlers.size() == 1:
			focus_x += 178.0
		var focus_y := 530.0 + (float(entry["screen_y"]) - 464.0) if actor else 124.0 + float(entry["screen_y"]) * 1.12
		var desired := Vector2(focus_x, focus_y)
		var previous: Vector2 = figure["foot"]
		var foot := desired if changed or previous == Vector2.ZERO else previous.lerp(desired, alpha)
		figure["foot"] = foot
		figure["hit_flash"] = Vector4.ZERO
		var image_size := Vector2(float(entry["width"]), float(entry["height"]))
		var depth := 1.85 if actor else clampf(1.44 + (focus_y - 310.0) / 260.0, 1.15, 1.95)
		var ratio_limit := 254.0 / maxf(1.0, image_size.y) if actor else 345.0 / maxf(1.0, image_size.y)
		depth = minf(depth, ratio_limit)
		var extent := image_size * depth
		var fall := clampf(event_age(figure["fall_at"]) / 0.59, 0.0, 1.0)
		var flash := maxf(0.0, 1.0 - event_age(figure["flash_at"]) / 0.26)
		var impact := event_age(figure["impact_at"])
		var recoil := sin(impact * 55.0) * maxf(0.0, 1.0 - impact / 0.24) * 8.0
		var origin := foot - Vector2(extent.x * 0.5, extent.y)
		origin.x += recoil + (0.0 if actor else field_shake)
		figure["bounds"] = Rect2(origin, extent)
		sprite.position = origin
		sprite.z_index = 32 + int(entry["screen_z"]) if actor else clampi(floori(float(entry["screen_y"]) / 16.0), 0, 29)
		sprite.scale = Vector2.ONE * depth
		sprite.visible = bool(entry["visible"]) and not bool(entry["hidden"]) and (entry["exist"] or fall < 1.0)
		if not sprite.visible:
			sprite.texture = null
		elif sprite.texture == null or prior.get("battler_name") != entry["battler_name"]:
			sprite.texture = texture("Battlers", entry["battler_name"])
		var opacity := float(entry["opacity"]) / 255.0
		sprite.modulate.a = minf(opacity, 1.0 - fall * 0.68) if fall < 1.0 else opacity
		if entry["blink"]:
			flash = maxf(flash, (0.5 + 0.5 * sin(seconds * 10.0)) * 0.22)
		sprite.material.set_shader_parameter("hue_shift", float(entry["battler_hue"]) / 360.0)
		sprite.material.set_shader_parameter("dissolve", fall * 0.94 if not entry["exist"] and fall < 1.0 else 0.0)
		sprite.material.set_shader_parameter("tone", Vector4.ZERO if actor else rgba_vector(state["screen"]["tone"]))
		sprite.material.set_shader_parameter("flash", Vector4(1.0, 1.0, 1.0, flash * 0.8))
		shadow.visible = sprite.visible
		shadow.position = foot + Vector2(0.0 if actor else field_shake, -3)
		shadow.scale = Vector2(clampf(extent.x * 0.85, 42.0, 250.0), clampf(extent.y * 0.15, 16.0, 45.0)) / 128.0
		shadow.modulate.a = sprite.modulate.a
		var loop_id := int(entry["loop_animation_id"])
		if loop_id != int(figure["loop"]):
			figure["loop"] = loop_id
			if loop_id > 0:
				start_animation({"animation_id": loop_id, "hit": true, "tick": receipt_tick}, key, true)
	for key in figures:
		if key.begins_with(side + "/") and not present.has(key):
			figures[key]["sprite"].hide()
			figures[key]["sprite"].texture = null
			figures[key]["shadow"].hide()


func event_age(tick: Variant) -> float:
	return maxf(0.0, (float(receipt_tick) + minf(time_since_tick, 2.0) - float(tick)) / tick_rate)


func receive_event(event: Dictionary) -> void:
	var key := key_for(event["side"], int(event["index"]))
	var figure := figure_for(key)
	match event["kind"]:
		"animation":
			start_animation(event, key, false)
		"damage":
			if event["value"] is float and float(event["value"]) > 0.0:
				figure["impact_at"] = event["tick"]
			event["figure"] = key
			event["received"] = seconds
			numbers.append(event)
		"whiten":
			figure["flash_at"] = event["tick"]
		"collapse":
			figure["fall_at"] = event["tick"]


func start_animation(event: Dictionary, target: String, loop: bool) -> void:
	var id := int(event["animation_id"])
	var animation: Dictionary = animations.get(str(id), {})
	if animation.is_empty() or animation["frames"].is_empty():
		return
	var sheet := texture("Animations", animation["sheet"])
	if sheet == null and not str(animation["sheet"]).is_empty():
		return
	if not loop:
		for play in plays:
			if not bool(play["loop"]) and play["target"] == target:
				play["finished"] = true
	var last_visible: Array = []
	if not loop:
		var frames: Array = animation["frames"]
		for i in range(frames.size() - 1, -1, -1):
			if frames[i].any(func(cell: Array) -> bool: return int(cell[7]) >= 150):
				last_visible = frames[i]
				break
	plays.append({"id": id, "data": animation, "target": target, "sheet": sheet, "loop": loop,
		"hit": event["hit"], "tick": event["tick"], "cells": [], "finished": false, "played": 0.0})
	plays.back()["last_visible"] = last_visible


func update_plays(delta: float) -> void:
	var rendered_screen := {}
	for play in plays:
		var figure: Dictionary = figures[play["target"]]
		var data: Dictionary = play["data"]
		var frames: Array = data["frames"]
		var loop := bool(play["loop"])
		play["played"] = float(play["played"]) + delta * tick_rate
		# RPG::Sprite advances an XP animation cell every two Graphics ticks.
		var age := maxf(0.0, float(receipt_tick) + minf(time_since_tick, 2.0) - float(play["tick"]))
		var elapsed := fposmod(age, frames.size() * 2.0) if loop else minf(age, float(play["played"]) + 1.0)
		var past_end := elapsed - frames.size() * 2.0
		# XP waits eight more ticks before popping damage. Let the final
		# visible cell leave a short afterimage across that gap.
		var tail := 1.0 if past_end <= 0.0 else 0.88 * (1.0 - clampf(past_end / 26.0, 0.0, 1.0))
		if play["finished"] or (loop and (int(figure["loop"]) != int(play["id"]) or figure["data"].is_empty())) or (not loop and tail <= 0.0):
			for cell in play["cells"]:
				cell.queue_free()
			play["finished"] = true
			continue
		var bounds: Rect2 = figure["bounds"]
		var anchor := bounds.get_center()
		match int(data["position"]):
			0: anchor.y -= bounds.size.y * 0.25
			2: anchor.y += bounds.size.y * 0.25
			3: anchor = Vector2(640, 303 if str(play["target"]).begins_with("enemy/") else 386)
		var frame: Array = frames[mini(int(elapsed / 2.0), frames.size() - 1)]
		if past_end > 0.0 and not loop:
			frame = play["last_visible"]
		if int(data["position"]) == 3 and not loop:
			var screen_key := Vector2i(int(play["id"]), int(play["tick"]))
			if rendered_screen.has(screen_key):
				frame = []
			rendered_screen[screen_key] = true
		draw_cells(play, frame, anchor, tail * float(figure["sprite"].modulate.a))
		for timing in data["timings"]:
			if loop or int(timing[1]) == 0 or (int(timing[1]) == 1) == bool(play["hit"]):
				var duration := float(timing[3]) * 2.0
				var flash_age := elapsed - float(timing[0]) * 2.0
				if flash_age >= 0.0 and flash_age < duration:
					var flash := rgba_vector(timing[4])
					flash.w *= 1.0 - flash_age / duration
					match int(timing[2]):
						1: figure["hit_flash"] = flash
						2: play["screen_flash"] = flash
						3: figure["sprite"].hide()
		if figure["hit_flash"] != Vector4.ZERO:
			figure["sprite"].material.set_shader_parameter("flash", figure["hit_flash"])
	plays = plays.filter(func(play: Dictionary) -> bool: return not play["finished"])
	numbers = numbers.filter(func(event: Dictionary) -> bool: return seconds - float(event["received"]) < 0.94)


func draw_cells(play: Dictionary, frame: Array, anchor: Vector2, tail: float) -> void:
	play.erase("screen_flash")
	var nodes: Array = play["cells"]
	for node in nodes:
		node.hide()
	if play["sheet"] == null:
		return
	for cell in frame:
		var slot := int(cell[0])
		while nodes.size() <= slot:
			var sprite := Sprite2D.new()
			sprite.region_enabled = true
			sprite.region_filter_clip_enabled = true
			sprite.texture = play["sheet"]
			sprite.material = shader_material(SPRITE)
			sprite.material.set_shader_parameter("hue_shift", float(play["data"]["hue"]) / 360.0)
			effects.add_child(sprite)
			nodes.append(sprite)
		var node: Sprite2D = nodes[slot]
		var pattern := int(cell[1])
		@warning_ignore("integer_division")
		node.region_rect = Rect2((pattern % 5) * 192, (pattern / 5) * 192, 192, 192)
		node.position = anchor + Vector2(cell[2], cell[3]) * 1.65
		node.scale = Vector2.ONE * float(cell[4]) * 0.0165
		node.rotation_degrees = -float(cell[5])
		node.flip_h = int(cell[6]) != 0
		node.modulate.a = float(cell[7]) / 255.0 * tail
		node.material.shader = blend_shaders[clampi(int(cell[8]), 0, 2)]
		node.show()


func update_pictures() -> void:
	var present := {}
	for data in state["pictures"]:
		var number := int(data["number"])
		present[number] = true
		if not pictures.has(number):
			var sprite := Sprite2D.new()
			sprite.material = shader_material(PICTURE)
			sprite.z_index = number
			picture_layer.add_child(sprite)
			pictures[number] = sprite
		var picture: Sprite2D = pictures[number]
		if picture.get_meta(&"picture_name", "") != data["name"]:
			picture.texture = texture("Pictures", data["name"])
			picture.set_meta(&"picture_name", data["name"])
		picture.centered = int(data["origin"]) != 0
		picture.position = Vector2(160, 0) + Vector2(data["x"], data["y"]) * 1.5
		picture.scale = Vector2(data["zoom_x"], data["zoom_y"]) * 0.015
		picture.rotation_degrees = -float(data["angle"])
		picture.modulate.a = float(data["opacity"]) / 255.0
		picture.material.shader = picture_shaders[clampi(int(data["blend_type"]), 0, 2)]
		picture.material.set_shader_parameter("tone", rgba_vector(data["tone"]))
	for number in pictures.keys():
		if not present.has(number):
			pictures[number].queue_free()
			pictures.erase(number)


static func rgba_vector(data: Array) -> Vector4:
	return Vector4(data[0], data[1], data[2], data[3]) / 255.0


func draw_base() -> void:
	base.draw_rect(Rect2(-SIZE, SIZE * 3.0), Color("#0b151b"))


func current_window() -> String:
	for name in ["skill_window", "item_window", "actor_command", "party_command"]:
		if state.get(name) != null:
			return name
	return ""


func panel(node: Node2D, rect: Rect2, focused: bool = false, opacity: float = 1.0) -> void:
	var key := Vector2i(int(focused), roundi(opacity * 20.0))
	if not panel_styles.has(key):
		var style := StyleBoxFlat.new()
		style.bg_color = PANEL
		style.bg_color.a *= key.y / 20.0
		style.border_color = GOLD if focused else Color(0.59, 0.49, 0.31, 0.78)
		style.set_border_width_all(1)
		style.border_width_left = 2 if focused else 1
		style.set_corner_radius_all(8)
		style.shadow_color = Color(0.0, 0.0, 0.0, 0.36)
		style.shadow_size = 8
		style.shadow_offset = Vector2(1, 3)
		panel_styles[key] = style
	node.draw_style_box(panel_styles[key], rect)


func write(node: Node2D, at: Vector2, value: String, size: int, color: Color = INK,
		width: float = -1.0, alignment: HorizontalAlignment = HORIZONTAL_ALIGNMENT_LEFT) -> void:
	if not value.is_empty():
		node.draw_string(font, at, value, alignment, width, size, color)


func meter(node: Node2D, rect: Rect2, fraction: float, color: Color) -> void:
	node.draw_rect(rect, Color(0.65, 0.7, 0.70, 0.16))
	var fill := Rect2(rect.position, Vector2(rect.size.x * clampf(fraction, 0, 1), rect.size.y))
	if fill.has_area():
		node.draw_rect(fill, color.darkened(0.28))
		node.draw_rect(Rect2(fill.position, Vector2(fill.size.x, fill.size.y / 2.0)), color)


func draw_hud() -> void:
	if state.is_empty():
		return
	if state.has("gameover"):
		draw_gameover()
		return
	var enemies: Array = state["enemies"]
	for enemy in enemies:
		draw_enemy(enemy)
	for event in numbers:
		draw_damage(event)
	draw_party()
	draw_battle_header()
	match command_key:
		"actor_command", "party_command":
			draw_commands(state[command_key])
		"skill_window", "item_window":
			draw_drawer(state[command_key], command_key == "skill_window")
	var help: String = state["help_text"]
	var target: Variant = state["arrow_enemy"] if state["arrow_enemy"] != null else state["arrow_actor"]
	if target != null:
		var label := "%s     HP %d%%" % [target["name"], target["hp_percent"]]
		var tags := state_names(target["states"])
		draw_banner(label, tags)
	elif not help.is_empty() and command_key not in ["skill_window", "item_window"]:
		draw_banner(help, "")
	if state["result"] != null:
		draw_result(state["result"])
	elif state["learned"] != null:
		draw_learned(state["learned"])


func draw_battle_header() -> void:
	var phase := int(state.get("phase", 0))
	var turn := int(state["turn"]) + int(phase < 4)
	var title := "回合 %02d" % turn
	hud.draw_line(Vector2(38, 38), Vector2(38, 72), GOLD, 2.0, true)
	write(hud, Vector2(51, 63), title, 23)
	var timer: Variant = state.get("timer")
	if timer != null:
		var remaining := int(float(timer) / tick_rate)
		write(hud, Vector2(171, 63), "%02d:%02d" % [floori(remaining / 60.0), remaining % 60], 21, GOLD)
	if phase == 4:
		write(hud, Vector2(38, 97), "行动中", 16, GOLD)
	write(hud, Vector2(990, 60), "%s×" % String.num(tick_rate / 40.0, 2),
		15, INK, 250, HORIZONTAL_ALIGNMENT_RIGHT)


func draw_enemy(data: Dictionary) -> void:
	if not data["exist"] or data["hidden"]:
		return
	var figure: Dictionary = figures.get(key_for("enemy", int(data["index"])), {})
	if figure.is_empty():
		return
	var bounds: Rect2 = figure["bounds"]
	var picked := state["arrow_enemy"] != null and int(state["arrow_enemy"]["index"]) == int(data["index"])
	var name: String = data["name"]
	var width := clampf(font.get_string_size(name, HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x + 83, 151, 270)
	var x := clampf(bounds.get_center().x - width * 0.5, 20.0, SIZE.x - width - 20.0)
	var y := clampf(bounds.end.y + 12.0, 114.0, 521.0)
	panel(hud, Rect2(x, y, width, 53), picked)
	write(hud, Vector2(x + 12, y + 24), name, 18, INK, width - 62)
	write(hud, Vector2(x + width - 59, y + 24), "%d%%" % int(data["hp_percent"]), 16, GOLD, 47, HORIZONTAL_ALIGNMENT_RIGHT)
	meter(hud, Rect2(x + 12, y + 35, width - 24, 5), figure["hp"], HP)
	if picked:
		var top := Vector2(bounds.get_center().x, clampf(bounds.position.y - 18.0, 113.0, y - 27.0))
		draw_pointer(top)


func draw_pointer(at: Vector2) -> void:
	at.y += sin(seconds * 7.5) * 5.0
	hud.draw_colored_polygon(PackedVector2Array([at + Vector2(-12, -10), at + Vector2(12, -10),
		at + Vector2(0, 7)]), Color("#261913"))
	hud.draw_colored_polygon(PackedVector2Array([at + Vector2(-9, -9), at + Vector2(9, -9),
		at + Vector2(0, 4)]), GOLD)


func draw_party() -> void:
	var actors: Array = state["actors"]
	var shade := Color(0.023, 0.039, 0.051, 0.93)
	hud.draw_polygon(PackedVector2Array([Vector2(0, 519), Vector2(SIZE.x, 519), SIZE, Vector2(0, SIZE.y)]),
		PackedColorArray([Color(shade, 0.0), Color(shade, 0.0), shade, shade]))
	var width := minf(325, (SIZE.x - 76.0 - 14.0 * (actors.size() - 1)) / maxf(1, actors.size()))
	for i in range(actors.size()):
		var actor: Dictionary = actors[i]
		var figure: Dictionary = figures.get(key_for("actor", i), {})
		var picked := state["arrow_actor"] != null and int(state["arrow_actor"]["index"]) == i
		var x := 38.0 + i * (width + 14.0)
		var ready := bool(actor["active"]) or picked
		panel(hud, Rect2(x, 590, width, 112), ready)
		write(hud, Vector2(x + 13, 618), actor["name"], 19, INK, width - 77)
		write(hud, Vector2(x + width - 57, 617), "Lv.%d" % int(actor["level"]), 14, GOLD, 42, HORIZONTAL_ALIGNMENT_RIGHT)
		for j in range(2):
			var stat := "hp" if j == 0 else "sp"
			var color := HP if j == 0 else SP
			var y := 642.0 + j * 23.0
			write(hud, Vector2(x + 13, y), stat.to_upper(), 12, color)
			meter(hud, Rect2(x + 41, y - 9, width - 143, 7), figure.get(stat, 0.0), color)
			write(hud, Vector2(x + width - 96, y), "%d / %d" % [actor[stat], actor["max" + stat]], 13,
				MUTED, 81, HORIZONTAL_ALIGNMENT_RIGHT)
		var status := "升级" if actor["level_up"] else ("待下令" if ready else state_names(actor["states"]))
		if actor["atb_ratio"] != null:
			var gauge_color := GOLD if float(actor["atb_ratio"]) >= 1.0 else Color("#aa9668")
			meter(hud, Rect2(x + 13, 686, width - 26, 4), figure.get("atb", 0.0), gauge_color)
		elif not status.is_empty():
			var label_width := minf(width - 26, font.get_string_size(status, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x + 18.0)
			hud.draw_rect(Rect2(x + 13, 676, label_width, 18), Color(0.69, 0.57, 0.35, 0.19))
			write(hud, Vector2(x + 20, 689), status, 12, GOLD, label_width - 12)
		if picked and not figure.is_empty():
			var bounds: Rect2 = figure["bounds"]
			draw_pointer(Vector2(bounds.get_center().x, bounds.position.y - 18.0))


func draw_commands(data: Dictionary) -> void:
	var names: Array = data["commands"]
	var x := 38.0 - 42.0 * pow(1.0 - command_open, 3)
	var y := 167.0
	var title := "队伍指令"
	if command_key == "actor_command":
		title = "行动指令"
	var rect := Rect2(x, y, 224, 54 + names.size() * 48)
	panel(hud, rect)
	write(hud, Vector2(x + 17, y + 31), title, 17, GOLD)
	for i in range(names.size()):
		var row := Rect2(x + 9, y + 44 + i * 48, 205, 45)
		var selected := i == int(data["index"])
		draw_row(row, selected)
		var enabled: Variant = data["enabled"]
		var color := MUTED if enabled != null and not enabled[i] else (GOLD if selected else INK)
		write(hud, row.position + Vector2(27, 29), str(names[i]).strip_edges(), 23, color, 172)


func draw_row(rect: Rect2, selected: bool) -> void:
	if selected:
		hud.draw_rect(rect, Color(0.70, 0.52, 0.25, 0.19))
		var point := rect.position + Vector2(12, rect.size.y * 0.5)
		hud.draw_colored_polygon(PackedVector2Array([point + Vector2(-3, 0), point + Vector2(2, -4),
			point + Vector2(7, 0), point + Vector2(2, 4)]), GOLD)
	else:
		hud.draw_line(rect.position + Vector2(11, rect.size.y), rect.end - Vector2(9, 0), Color(0.58, 0.52, 0.4, 0.19), 1)


func draw_drawer(data: Dictionary, skill: bool) -> void:
	var entries: Array = data["entries"]
	var y := 145.0 + 26.0 * pow(1.0 - command_open, 3)
	var caption := "特技" if skill else "物品"
	var help := str(data["help_text"])
	if not help.is_empty():
		draw_banner(help, "")
	panel(hud, Rect2(38, y, 274 if entries.size() < 2 else 536, 63 + minf(7, ceilf(entries.size() / 2.0)) * 44))
	write(hud, Vector2(57, y + 32), caption, 20, GOLD)
	if entries.is_empty():
		write(hud, Vector2(124, y + 32), "无可选条目", 17, MUTED)
		return
	var first := int(data["top_row"]) * 2
	for i in range(first, mini(first + 14, entries.size())):
		var entry: Dictionary = entries[i]
		var row := Rect2(49 + (i % 2) * 257, y + 44 + floorf((i - first) / 2.0) * 44, 252, 42)
		var selected := i == int(data["index"])
		draw_row(row, selected)
		var color := (GOLD if selected else INK) if entry["enabled"] else MUTED.darkened(0.24)
		draw_icon(hud, entry["icon_name"], row.position + Vector2(26, 8), float(entry["enabled"]) * 0.58 + 0.42)
		write(hud, row.position + Vector2(57, 28), entry["name"], 17, color, 136)
		var amount := ("%d SP" if skill else "×%d") % int(entry["cost_or_count"])
		write(hud, row.position + Vector2(195, 28), amount, 13, color, 50, HORIZONTAL_ALIGNMENT_RIGHT)
	if entries.size() > 14:
		write(hud, Vector2(454, y + 31), "%d / %d" % [int(data["index"]) + 1, entries.size()], 14, MUTED, 92, HORIZONTAL_ALIGNMENT_RIGHT)


func draw_icon(node: Node2D, name: String, at: Vector2, opacity: float = 1.0) -> void:
	var img := texture("Icons", name)
	if img != null:
		node.draw_texture_rect_region(img, Rect2(at, Vector2(24, 24)), Rect2(0, 0, 24, 24),
			Color(1, 1, 1, opacity))


func draw_banner(title: String, detail: String) -> void:
	var width := clampf(font.get_string_size(title + "     " + detail, HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x + 64.0, 360, 858)
	var x := (SIZE.x - width) * 0.5
	panel(hud, Rect2(x, 78, width, 51))
	if detail.is_empty():
		write(hud, Vector2(x, 110), title, 21, GOLD, width, HORIZONTAL_ALIGNMENT_CENTER)
	else:
		var left := font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x + 23.0
		write(hud, Vector2(x + 20, 110), title, 20, GOLD)
		write(hud, Vector2(x + left + 15, 110), detail, 17, INK, width - left - 31)


static func state_names(entries: Array) -> String:
	var names := PackedStringArray()
	for entry in entries:
		if not str(entry["name"]).is_empty():
			names.append(entry["name"])
	return " · ".join(names)


func draw_damage(event: Dictionary) -> void:
	var figure: Dictionary = figures.get(event["figure"], {})
	if figure.is_empty():
		return
	var bounds: Rect2 = figure["bounds"]
	var age := maxf(0.0, seconds - float(event["received"]))
	var value: Variant = event["value"]
	var numeric := value is float or value is int
	var heal := numeric and float(value) < 0.0
	var critical := bool(event["critical"])
	var miss := str(value).to_lower() == "miss"
	var name := ("+%d" if heal else "%d") % absi(int(value)) if numeric else str(value)
	var color := HP if heal else (GOLD if critical else (Color("#cbd3dd") if miss else INK))
	color.a = 1.0 - smoothstep(0.53, 0.94, age)
	var size := roundi((51.0 if critical else 40.0) + 13.0 * exp(-age * 11.0))
	var anchor := bounds.get_center() + Vector2((age * 59.0 if miss else 0.0),
		-37.0 - 70.0 * age - absf(sin(age * 14.0)) * 16.0 * exp(-age * 3.0))
	hud.draw_string_outline(font, anchor - Vector2(115, 0), name, HORIZONTAL_ALIGNMENT_CENTER,
		230, size, 7, Color(0.06, 0.07, 0.08, color.a))
	write(hud, anchor - Vector2(115, 0), name, size, color, 230, HORIZONTAL_ALIGNMENT_CENTER)
	if critical:
		write(hud, anchor - Vector2(115, size + 1), "CRITICAL", 15, color, 230, HORIZONTAL_ALIGNMENT_CENTER)


func draw_result(result: Dictionary) -> void:
	var drops: Array = result["treasures"]
	var height := 195.0 + drops.size() * 34.0
	var top := (SIZE.y - height) * 0.46 + 26 * pow(1 - result_open, 3)
	var left := 386.0
	var fade := float(result["opacity"]) / 255.0
	hud.draw_rect(Rect2(0, 0, SIZE.x, SIZE.y), Color(0.015, 0.025, 0.032, 0.47 * result_open * fade))
	panel(hud, Rect2(left, top, 508, height), true, fade)
	var ink := Color(INK, fade)
	var gold := Color(GOLD, fade)
	write(hud, Vector2(left + 27, top + 57), "战斗胜利", 35, gold)
	hud.draw_line(Vector2(left + 28, top + 73), Vector2(left + 480, top + 73), Color("#7c6741"), 1)
	write(hud, Vector2(left + 29, top + 110), "EXP", 16, gold)
	write(hud, Vector2(left + 101, top + 111), "%d" % int(result["exp"]), 25, ink)
	write(hud, Vector2(left + 254, top + 110), result["gold_label"], 17, gold)
	write(hud, Vector2(left + 340, top + 111), "%d" % int(result["gold"]), 25, ink)
	if not drops.is_empty():
		write(hud, Vector2(left + 29, top + 149), "战利品", 15, gold)
	for i in range(drops.size()):
		var y := top + 166 + i * 34
		draw_icon(hud, drops[i]["icon_name"], Vector2(left + 31, y - 3), fade)
		write(hud, Vector2(left + 67, y + 16), drops[i]["name"], 19, ink, 382)


func draw_learned(lines: Array) -> void:
	panel(hud, Rect2(365, 196, 550, 104 + 38 * lines.size()), true)
	write(hud, Vector2(392, 244), "习得特技", 25, GOLD)
	for i in range(lines.size()):
		write(hud, Vector2(392, 282 + i * 38), lines[i], 22)


func draw_gameover() -> void:
	hud.draw_rect(Rect2(Vector2.ZERO, SIZE), Color(0.02, 0.03, 0.04, 0.45))
	var choices: Variant = state.get("party_command")
	panel(hud, Rect2(436, 414, 408, 99 if choices == null else 184), true)
	write(hud, Vector2(458, 460), "战斗失败", 29, GOLD)
	if choices == null:
		return
	for i in range(choices["commands"].size()):
		var row := Rect2(448, 480 + i * 47, 384, 44)
		draw_row(row, int(choices["index"]) == i)
		write(hud, row.position + Vector2(28, 29), str(choices["commands"][i]).strip_edges(), 23)


func draw_story() -> void:
	if state.is_empty() or not state.has("screen"):
		return
	var flash := rgba_vector(state["screen"]["flash"])
	for play in plays:
		var active_flash: Vector4 = play.get("screen_flash", Vector4.ZERO)
		if active_flash.w > flash.w:
			flash = active_flash
	if flash.w > 0.0:
		story.draw_rect(Rect2(Vector2.ZERO, SIZE), Color(flash.x, flash.y, flash.z, flash.w))
	var brightness := float(state["screen"]["brightness"]) / 255.0
	if brightness < 1.0:
		story.draw_rect(Rect2(Vector2.ZERO, SIZE), Color(0, 0, 0, 1.0 - brightness))
	var message: Variant = state.get("message")
	if message == null:
		return
	var body := TextParagraph.new()
	body.width = 1014.0
	body.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
	body.add_string(message["text"], font, 23)
	var rows: Array = message["choices"]
	var height := maxf(102, body.get_size().y + 60.0) + rows.size() * 29.0
	var box := Rect2(96, 703 - height, 1088, height)
	var portrait := texture("Pictures", str(message.get("portrait", "")))
	if portrait != null:
		var factor := minf(1.6, 365.0 / portrait.get_height())
		var extent := portrait.get_size() * factor
		story.draw_texture_rect(portrait, Rect2(Vector2(box.position.x, box.position.y - extent.y), extent), false)
	panel(story, box, true)
	write(story, box.position + Vector2(24, 31), str(message["speaker"]), 19, GOLD)
	body.draw(story.get_canvas_item(), box.position + Vector2(24, 40), INK)
	for i in range(rows.size()):
		var position := box.position + Vector2(28, body.get_size().y + 65.0 + i * 29.0)
		write(story, position, ("◆  " if i == int(message["choice_index"]) else "     ") + str(rows[i]),
			18, GOLD if i == int(message["choice_index"]) else INK)
	if message["number"] != null:
		write(story, box.end - Vector2(155, 21), str(message["number"]).pad_zeros(int(message["number_digits"])), 21, GOLD)
