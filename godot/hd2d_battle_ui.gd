extends CanvasLayer

const XP = preload("res://xp_assets.gd")
const BACKDROP = preload("res://hd2d_battle_backdrop.gdshader")
const SPRITE = preload("res://hd2d_battle_sprite.gdshader")
const PICTURE = preload("res://rgss_picture.gdshader")
const SIZE := Vector2(1280, 720)
const UI = preload("res://hd2d_ui.gd")
const INK := UI.INK
const MUTED := UI.MUTED
const HP := UI.HP
const COMMAND_HELP := {
	"攻击": "对敌方单体进行普通攻击。", "防御": "采取防御姿态。", "物品": "选择要使用的物品。",
	"技能": "选择要使用的技能。", "特技": "选择要使用的特技。", "逃跑": "尝试脱离战斗。", "战斗": "选择角色的行动。"
}

var ui: UI
var dialogue := preload("res://hd2d_dialogue.gd").new()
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
	ui = UI.new(hud, font)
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
	story.add_child(dialogue)
	dialogue.size = SIZE
	dialogue.setup(font, assets)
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
	dialogue.present(state.message if state.get("message") is Dictionary else {})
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
	backdrop.material.set_shader_parameter("targeting", not target_key().is_empty())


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
		var target := target_key()
		var light := 1.0 if target.is_empty() else (1.22 if key == target else 0.52)
		sprite.modulate = Color(light, light, light)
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


func target_key() -> String:
	for side in ["actor", "enemy"]:
		var selected: Variant = state.get("arrow_" + side)
		if selected is Dictionary:
			return key_for(side, int(selected.index))
	return ""


func meter(rect: Rect2, fraction: float, color: Color) -> void:
	hud.draw_rect(rect, Color(0, 0, 0, 0.65))
	rect.size.x *= clampf(fraction, 0, 1)
	hud.draw_rect(rect, color)


func draw_hud() -> void:
	if state.is_empty():
		return
	if state.has("gameover"):
		draw_gameover()
		return
	ui.set_resolution()
	for enemy in state.enemies:
		draw_enemy(enemy)
	draw_party()
	draw_battle_header()
	var target := target_key()
	if not target.is_empty() and figures.has(target):
		var figure: Dictionary = figures[target]
		var bounds: Rect2 = figure.bounds
		ui.hand(Vector2(bounds.position.x + 2 + sin(seconds * 4) * 3, bounds.get_center().y))
		var picked: Dictionary = figure.data
		draw_banner("%s    HP %d%%" % [picked.name, int(picked.hp_percent)], state_names(picked.states))
	elif command_key in ["actor_command", "party_command"] and state.get(command_key) is Dictionary:
		draw_commands(state[command_key])
	elif command_key in ["skill_window", "item_window"] and state.get(command_key) is Dictionary:
		draw_drawer(state[command_key], command_key == "skill_window")
	elif not str(state.help_text).is_empty():
		draw_banner(state.help_text, "")
	for event in numbers:
		draw_damage(event)
	if state.result != null:
		draw_result(state.result)
	elif state.learned != null:
		draw_learned(state.learned)


func draw_battle_header() -> void:
	var phase := int(state.get("phase", 0))
	var turn := int(state.turn) + int(phase < 4)
	var caption := "回合 %02d　 %s×" % [turn, String.num(tick_rate / 40.0, 2)]
	if state.get("timer") != null:
		var remaining := int(float(state.timer) / tick_rate)
		caption += "　%02d:%02d" % [floori(remaining / 60.0), remaining % 60]
	if phase == 4:
		caption += "　行动中"
	ui.text(29, 37, caption, 17)


func draw_enemy(data: Dictionary) -> void:
	if not data.exist or data.hidden:
		return
	var figure: Dictionary = figures.get(key_for("enemy", int(data.index)), {})
	if figure.is_empty():
		return
	var bounds: Rect2 = figure.bounds
	var w := clampf(ui.width(data.name, 15, true) + 60, 116, 240)
	var x := clampf(bounds.get_center().x - w * 0.5, 8.0, SIZE.x - w - 8.0)
	var y := clampf(bounds.end.y + 20, 90, 697)
	# A strip that fades at both ends keeps the label readable on bright grass.
	var middle := x + w * 0.5
	ui.gradient(Rect2(x - 26, y - 17, w * 0.5 + 26, 28), Color(0, 0, 0, 0), Color(0, 0, 0, 0.62))
	ui.gradient(Rect2(middle, y - 17, w * 0.5 + 26, 28), Color(0, 0, 0, 0.62), Color(0, 0, 0, 0))
	ui.text(x, y, data.name, 15, INK, w - 46, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.text(x, y, "%d%%" % int(data.hp_percent), 14, INK, w, UI.RIGHT, true)
	hud.draw_rect(Rect2(x, y + 4, w, 5), Color(0, 0, 0, 0.65))
	meter(Rect2(x, y + 5, w, 3), figure.hp, HP)


func draw_party() -> void:
	var actors: Array = state.actors
	if actors.is_empty():
		return
	# One soft falloff behind the whole column, with no seams between actors.
	var center := actors.size() * 44.0
	var radius := center + 126.0
	hud.draw_texture_rect(shadow_texture, Rect2(800, center - radius, 835, radius * 2), false)
	for i in actors.size():
		var a: Dictionary = actors[i]
		var end := 1212 if a.active else 1248
		var y := 32 + i * 88
		ui.vitals(a, end, y, a.active)
		ui.text(end - 162, y + 51, "LV", 12, MUTED)
		ui.text(end - 144, y + 51, int(a.level), 18, INK, 33)
		var status := "升级" if a.level_up else state_names(a.states)
		ui.text(end - 308, y + 50, status, 14, INK, 137, UI.RIGHT)
		if a.atb_ratio != null:
			meter(Rect2(end - 145, y + 61, 145, 2), float(a.atb_ratio), INK)


func command_bounds(height: float) -> Rect2:
	var actor := Rect2(260, 300, 84, 235)
	for a in state.actors:
		if a.active:
			# A resize can redraw between a roster change and update_figures().
			var key := key_for("actor", int(a.index))
			if not figures.has(key):
				return Rect2()
			actor = figures[key].bounds
			break
	var y := clampf(actor.end.y - 98, 128, 633 - height)
	# Prefer the actor's right side. A dense formation may leave room only below.
	var options := [Vector2(actor.end.x + 22, y), Vector2(actor.position.x - 236, y),
		Vector2(actor.get_center().x - 106, actor.end.y + 12)]
	var best := Rect2()
	var cost := INF
	for point in options:
		var r := Rect2(point.clamp(Vector2(28, 90), Vector2(1040, 642 - height)), Vector2(214, height))
		var overlap := 0.0
		for f in figures.values():
			if f.sprite.visible:
				overlap += r.grow(8).intersection(f.bounds).get_area()
		if overlap < cost:
			best = r
			cost = overlap
	return best


func draw_commands(data: Dictionary) -> void:
	var names: Array = data.commands
	var r := command_bounds(names.size() * 25)
	if not r.has_area():
		return
	hud.draw_rect(r, Color(0, 0, 0, 0.58))
	for gap in [0, 4]:
		var border := r.grow(gap)
		var tint := Color(UI.LINE, 0.92 if gap == 0 else 0.67)
		for x in [border.position.x, border.end.x]:
			hud.draw_line(Vector2(x, border.position.y - 6), Vector2(x, border.end.y + 6), tint, ui.pixel)
		for y in [border.position.y, border.end.y]:
			hud.draw_line(Vector2(border.position.x - 6, y), Vector2(border.end.x + 6, y), tint, ui.pixel)
	var tip := Vector2.ZERO
	var help := str(state.help_text)
	for i in names.size():
		var row := Rect2(r.position + Vector2(0, i * 25), Vector2(214, 25))
		var label := str(names[i]).strip_edges()
		if i != 0:
			ui.rule(row.position.x, row.position.y, 214, Color(UI.LINE, 0.78))
		if i == int(data.index):
			var band := ui.cursor(row, command_key)
			tip = Vector2(minf(row.position.x + 66, 975), band.end.y + 7)
			if help.is_empty():
				help = COMMAND_HELP.get(label, "")
		var disabled: bool = data.enabled != null and not data.enabled[i]
		ui.text(row.position.x + 15, row.position.y + 19, label, 19, UI.DISABLED if disabled else INK, 188)
	if tip != Vector2.ZERO:
		ui.tooltip(tip, help, 295)


func draw_drawer(data: Dictionary, skill: bool) -> void:
	var entries: Array = data.entries
	var first := int(data.top_row) * 2
	var shown := mini(entries.size() - first, 14)
	var h := maxi(1, shown) * 28
	var x := 54.0
	ui.fade(Rect2(0, 68, 642, h + 90), Color(0, 0, 0, 0.94))
	hud.draw_rect(Rect2(x, 98, 473, h + 33), Color(0, 0, 0, 0.42))
	ui.text(x + 13, 93, "技能" if skill else "物品", 19, INK, 350, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.heading(x, 99, 473, "名称", "消耗 SP" if skill else "持有数")
	if entries.is_empty():
		ui.text(x + 40, 145, "无可选条目", 18, MUTED)
		return
	var tip := Vector2.ZERO
	for i in range(first, first + shown):
		var entry: Dictionary = entries[i]
		var y := 122 + (i - first) * 28
		if i == int(data.index):
			var band := ui.cursor(Rect2(x, y, 473, 28), command_key)
			tip = Vector2(x + 66, band.end.y + 7)
		var color := INK if entry.enabled else UI.DISABLED
		draw_icon(hud, entry.icon_name, Vector2(x + 15, y + 4), color.a)
		ui.text(x + 41, y + 21, entry.name, 20, color, 301)
		ui.text(x + 344, y + 21, int(entry.cost_or_count), 20, color, 84, UI.RIGHT)
	ui.scroll(Rect2(x + 468, 123, 2, h), first, shown, entries.size())
	if entries.size() > 14:
		ui.text(x + 307, 93, "%d / %d" % [int(data.index) + 1, entries.size()], 15, MUTED, 149, UI.RIGHT)
	if tip != Vector2.ZERO:
		ui.tooltip(tip, data.help_text, 440)


func draw_icon(node: Node2D, name: String, at: Vector2, opacity: float = 1.0) -> void:
	var img := texture("Icons", name)
	if img != null:
		node.draw_texture_rect_region(img, Rect2(at, Vector2(20, 20)), Rect2(Vector2.ZERO, img.get_size()),
			Color(1, 1, 1, opacity))


func draw_banner(title: String, detail: String) -> void:
	var caption := title + ("　" + detail if detail else "")
	var w := clampf(ui.width(caption, 19) + 100, 310, 680)
	var x := (SIZE.x - w) * 0.5
	ui.notice(Rect2(x, 52, w, 47))
	ui.text(x + 23, 82, caption, 19, INK, w - 46, UI.CENTER)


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
	var color := HP if heal else (MUTED if miss else INK)
	color.a = 1.0 - smoothstep(0.53, 0.94, age)
	var size := roundi((62.0 if critical else 47.0) * (1.0 + 0.5 * cos(age * 26) * exp(-age * 11)))
	var anchor := bounds.get_center() + Vector2((age * 59.0 if miss else 0.0),
		-37.0 - 70.0 * age - absf(sin(age * 14.0)) * 16.0 * exp(-age * 3.0))
	hud.draw_string_outline(ui.body, anchor - Vector2(144, 0), name, UI.CENTER,
		288, size, 3, Color(0, 0, 0, 0.65 * color.a), TextServer.JUSTIFICATION_NONE,
		TextServer.DIRECTION_AUTO, TextServer.ORIENTATION_HORIZONTAL, ui.sampling)
	ui.text(anchor.x - 144, anchor.y, name, size, color, 288, UI.CENTER)
	if critical:
		ui.text(anchor.x - 144, anchor.y - size - 1, "CRITICAL", 15, color, 288, UI.CENTER)


func draw_result(result: Dictionary) -> void:
	var drops: Array = result.treasures
	var height := 150.0 + drops.size() * 28.0
	var top := (SIZE.y - height) * 0.5 + 26 * pow(1 - result_open, 3)
	var opacity := float(result.opacity) / 255.0
	hud.draw_rect(Rect2(Vector2.ZERO, SIZE), Color(0, 0, 0, 0.35 * result_open * opacity))
	ui.window(Rect2(386, top, 508, height))
	var ink := Color(INK, opacity)
	ui.text(411, top + 46, "战斗胜利", 24, ink, 420, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.rule(400, top + 61, 473)
	ui.text(412, top + 95, "EXP    %d" % int(result.exp), 20, ink)
	ui.text(646, top + 95, "%s    %d" % [result.gold_label, int(result.gold)], 20, ink)
	if not drops.is_empty():
		ui.heading(386, top + 108, 508, "战利品")
	for i in drops.size():
		draw_icon(hud, drops[i].icon_name, Vector2(412, top + 134 + i * 28), opacity)
		ui.text(444, top + 151 + i * 28, drops[i].name, 19, ink, 420)


func draw_learned(lines: Array) -> void:
	var h := 84 + 28 * lines.size()
	var y := (720 - h) * 0.5
	ui.window(Rect2(365, y, 550, h))
	ui.text(392, y + 44, "习得技能", 22, INK, 490, HORIZONTAL_ALIGNMENT_LEFT, true)
	for i in lines.size():
		ui.text(392, y + 78 + i * 28, lines[i], 20, INK, 490)


func draw_gameover() -> void:
	hud.draw_rect(Rect2(Vector2.ZERO, SIZE), Color(0, 0, 0, 0.45))
	var choices: Variant = state.get("party_command")
	ui.window(Rect2(436, 414, 408, 77 if choices == null else 96 + choices.commands.size() * 28))
	ui.text(458, 460, "战斗失败", 24, INK, 360, HORIZONTAL_ALIGNMENT_LEFT, true)
	if choices == null:
		return
	for i in range(choices.commands.size()):
		if int(choices.index) == i:
			ui.cursor(Rect2(436, 480 + i * 28, 408, 28), "gameover")
		ui.text(459, 501 + i * 28, str(choices.commands[i]).strip_edges(), 20, INK, 360)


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
