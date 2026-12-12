extends CanvasLayer

const XP = preload("res://xp_assets.gd")
const CLASSIC = preload("res://rgss_classic.gdshader")
const PICTURE = preload("res://rgss_picture.gdshader")
const SCREEN = preload("res://rgss_screen_tone.gdshader")
const MENU_BACKDROP = preload("res://rgss_menu_backdrop.gdshader")
const INK := Color("#eef2ed")
const ACCENT := Color("#ecd39d")
const BUBBLE := Color("#122024f5")
const BORDER := Color("#6f8683")
const Menu = preload("res://hd2d_menu_ui.gd")
const NATIVE := Vector2(640, 480)

class Weather extends Node2D:
	var area := Vector2.ZERO
	var kind := 0
	var amount := 0
	var elapsed := 0.0

	func _draw() -> void:
		for index in range(amount):
			var start := Vector2(fposmod(index * 243.563, 1.0), fposmod(index * 617.753, 1.0)) * area
			if kind == 3:
				var position_2d := Vector2(fposmod(start.x + sin(elapsed + index) * 17.0, area.x),
					fposmod(start.y + elapsed * (28.0 + index % 15), area.y))
				draw_circle(position_2d, 1.0 + index % 3 * 0.5, Color(0.9, 0.96, 1.0, 0.55))
			else:
				var speed := 540.0 if kind == 2 else 320.0
				var position_2d := Vector2(fposmod(start.x - elapsed * speed * 0.25, area.x),
					fposmod(start.y + elapsed * speed, area.y))
				draw_line(position_2d, position_2d + Vector2(-4, 17), Color(0.77, 0.88, 1.0, 0.38), 1.2, true)

var root := Control.new()
var hd := Control.new()
var classic := Control.new()
var classic_black := ColorRect.new()
var menu_glass := ColorRect.new()
var classic_frame := TextureRect.new()
var classic_material := ShaderMaterial.new()
var classic_texture: ImageTexture
var active_transition := false
var transition_start := 0
var transition_fps := 40.0
var transition_frames := 1.0
var waiting := Label.new()
var window_layer := Control.new()
var window_frame: ImageTexture
var window_rects: Array = []
var toast_layer := Control.new()
var toast_assets: XP
var toast_icons := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var toast_queue: Array[Dictionary] = []
var toast_cards: Array[Dictionary] = []
var last_toast := 0
var menu_visible := false
var menu_ui := Menu.new()
var native_background := ColorRect.new()
var speed_badge := PanelContainer.new()
var speed_text := Label.new()
var speed_timeout := 0.0
var time_badge := PanelContainer.new()
var time_text := Label.new()
var time_timeout := 0.0
var camera_badge := PanelContainer.new()
var camera_text := Label.new()
var camera_timeout := 0.0
var badges_bottom := 24.0
var black_curtain := ColorRect.new()
var curtain_remaining := 0.0
var curtain_just_closed := false
const CURTAIN_FADE := 0.18
const TIME_BADGES := ["白昼", "黄昏", "夜晚"]

var screen_tone := ColorRect.new()
var tone_material := ShaderMaterial.new()
var flash := ColorRect.new()
var brightness := ColorRect.new()
var weather := Weather.new()
var picture_layer := Node2D.new()
var picture_sprites: Dictionary = {}
var picture_textures := XP.TextureCache.new(XP.ART_TEXTURE_LIMIT)
var picture_shaders: Array[Shader] = [PICTURE]

var message_layer := Control.new()
var tail_border := Polygon2D.new()
var tail := Polygon2D.new()
var panel := PanelContainer.new()
var rows := VBoxContainer.new()
var portrait_frame := PanelContainer.new()
var portrait_art := TextureRect.new()
var portrait_textures := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var portrait_key: Array = []
var message_gold := Label.new()
var speaker := Label.new()
var body := Label.new()
var choices := VBoxContainer.new()
var font: Font
var displayed_message := -1
var anchor_on_screen := Vector2.INF


func setup(game_dir: String) -> void:
	layer = 20
	toast_assets = XP.new(game_dir, {"used_tiles": []}, false)
	font = interface_font(game_dir)
	add_child(root)
	fill_parent(root)
	build_layers()


static func interface_font(game_dir: String) -> Font:
	var external := FontFile.new()
	if FileAccess.file_exists(game_dir.path_join("Fonts/NotoSansSC-VF.ttf")) and external.load_dynamic_font(game_dir.path_join("Fonts/NotoSansSC-VF.ttf")) == OK:
		var variation := FontVariation.new()
		variation.base_font = external
		variation.variation_opentype = {"wght": 475}
		variation.variation_embolden = 0.45
		return variation
	var system := SystemFont.new()
	system.font_names = PackedStringArray(["Microsoft YaHei UI", "Noto Sans CJK SC"])
	return system


func build_layers() -> void:
	root.add_child(hd)
	fill_parent(hd)
	root.add_child(classic)
	fill_parent(classic)
	classic_black.color = Color.BLACK
	classic.add_child(classic_black)
	fill_parent(classic_black)
	var glass := ShaderMaterial.new()
	glass.shader = MENU_BACKDROP
	menu_glass.material = glass
	classic.add_child(menu_glass)
	fill_parent(menu_glass)
	classic.add_child(classic_frame)
	classic_frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	classic_frame.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	classic_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	classic_material.shader = CLASSIC
	classic_frame.material = classic_material
	waiting.text = "载入中…"
	waiting.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	waiting.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	waiting.add_theme_font_override("font", font)
	waiting.add_theme_font_size_override("font_size", 21)
	classic.add_child(waiting)
	fill_parent(waiting)
	hd.add_child(screen_tone)
	fill_parent(screen_tone)
	tone_material.shader = SCREEN
	screen_tone.material = tone_material
	hd.add_child(weather)
	hd.add_child(picture_layer)
	flash.z_index = 51
	hd.add_child(flash)
	fill_parent(flash)
	message_layer.z_index = 52
	hd.add_child(message_layer)
	fill_parent(message_layer)
	window_layer.z_index = 53
	hd.add_child(window_layer)
	fill_parent(window_layer)
	toast_layer.z_index = 54
	hd.add_child(toast_layer)
	fill_parent(toast_layer)
	brightness.z_index = 55
	hd.add_child(brightness)
	fill_parent(brightness)
	for mode in ["blend_add", "blend_sub"]:
		var shader := Shader.new()
		shader.code = PICTURE.code.replace("blend_mix", mode)
		picture_shaders.append(shader)
	native_background.color = Color("#1b1612")
	root.add_child(native_background)
	fill_parent(native_background)
	root.add_child(menu_ui)
	fill_parent(menu_ui)
	menu_ui.setup(font, toast_assets)
	var badge_style := StyleBoxFlat.new()
	badge_style.bg_color = Color("#2d241cf0")
	badge_style.border_color = ACCENT
	badge_style.set_border_width_all(1)
	badge_style.set_corner_radius_all(10)
	badge_style.content_margin_left = 18.0
	badge_style.content_margin_right = 18.0
	badge_style.content_margin_top = 9.0
	badge_style.content_margin_bottom = 9.0
	setup_badge(speed_badge, speed_text, badge_style)
	setup_badge(time_badge, time_text, badge_style)
	setup_badge(camera_badge, camera_text, badge_style)
	root.add_child(black_curtain)
	fill_parent(black_curtain)
	black_curtain.color = Color.BLACK
	black_curtain.z_index = 100
	black_curtain.hide()
	build_message()
	show_classic(true)


func fill_parent(control: Control) -> void:
	control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	control.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func label_style(label: Label, size: int, color: Color) -> void:
	label.add_theme_font_override("font", font)
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE


func build_message() -> void:
	message_layer.visible = false
	tail_border.color = BORDER
	tail.color = BUBBLE
	message_layer.add_child(tail_border)
	message_layer.add_child(tail)
	message_layer.add_child(panel)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = BUBBLE
	style.border_color = BORDER
	style.set_border_width_all(1)
	style.set_corner_radius_all(12)
	style.content_margin_left = 21.0
	style.content_margin_right = 21.0
	style.content_margin_top = 13.0
	style.content_margin_bottom = 15.0
	style.shadow_color = Color(0.0, 0.0, 0.0, 0.25)
	style.shadow_size = 5
	style.shadow_offset = Vector2(0, 2)
	panel.add_theme_stylebox_override("panel", style)
	var layout := HBoxContainer.new()
	layout.add_theme_constant_override("separation", 16)
	panel.add_child(layout)
	layout.add_child(portrait_frame)
	portrait_frame.hide()
	portrait_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var matte := StyleBoxFlat.new()
	matte.bg_color = Color("#0d181a")
	matte.border_color = BORDER
	matte.set_border_width_all(1)
	matte.set_corner_radius_all(6)
	matte.set_content_margin_all(4.0)
	portrait_frame.add_theme_stylebox_override("panel", matte)
	portrait_frame.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	portrait_frame.add_child(portrait_art)
	portrait_art.custom_minimum_size = Vector2(120, 120)
	portrait_art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait_art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	portrait_art.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	portrait_art.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layout.add_child(rows)
	rows.add_theme_constant_override("separation", 5)
	rows.add_child(speaker)
	label_style(speaker, 17, ACCENT)
	rows.add_child(body)
	label_style(body, 23, INK)
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(choices)
	choices.add_theme_constant_override("separation", 3)
	rows.add_child(message_gold)
	label_style(message_gold, 17, ACCENT)
	message_gold.hide()


func show_classic(show: bool, menu: bool = false, world: bool = false, map_hud: bool = true) -> void:
	classic.visible = show or (menu and world)
	hd.visible = not show and not menu and map_hud
	classic_black.visible = show
	menu_glass.visible = menu and world
	classic_frame.visible = show
	waiting.visible = show and classic_texture == null
	native_background.visible = menu and not world
	menu_visible = menu


func setup_badge(panel: PanelContainer, label: Label, style: StyleBoxFlat) -> void:
	root.add_child(panel)
	panel.hide()
	panel.z_index = 60
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", style)
	panel.add_child(label)
	label_style(label, 20, ACCENT)


func show_time(state: int) -> void:
	time_text.text = TIME_BADGES[state]
	time_timeout = 2.2  # Stay visible through the 1.65 s daylight transition.


func show_camera(mode: String) -> void:
	camera_text.text = mode
	camera_timeout = 1.15


func update_badges(rate: float, delta: float, changed: bool) -> void:
	if changed:
		var formatted := String.num(rate, 2)
		if not formatted.contains("."):
			formatted += ".0"
		speed_text.text = "%s×" % formatted
		speed_timeout = 1.15
	speed_timeout = maxf(0.0, speed_timeout - delta)
	time_timeout = maxf(0.0, time_timeout - delta)
	camera_timeout = maxf(0.0, camera_timeout - delta)
	var y := place_badge(speed_badge, speed_timeout, 24.0)
	y = place_badge(time_badge, time_timeout, y)
	badges_bottom = place_badge(camera_badge, camera_timeout, y)


func place_badge(panel: PanelContainer, timeout: float, y: float) -> float:
	panel.visible = timeout > 0.0
	if not panel.visible:
		return y
	panel.size = panel.get_combined_minimum_size()
	panel.position = Vector2(get_viewport().get_visible_rect().size.x - panel.size.x - 35, y)
	panel.modulate.a = clampf(timeout * 3.0, 0.0, 1.0)
	return y + panel.size.y + 8.0


var fade_duration := CURTAIN_FADE


func close_curtain(quick := false) -> void:
	fade_duration = 0.06 if quick else CURTAIN_FADE
	curtain_remaining = fade_duration
	curtain_just_closed = true
	black_curtain.color.a = 1.0
	black_curtain.show()
	classic_frame.hide()


func update_curtain(hold: bool, reveal: bool, delta: float) -> void:
	if hold:
		close_curtain()
	elif not reveal:
		curtain_remaining = 0.0
		curtain_just_closed = false
		black_curtain.hide()
	elif curtain_just_closed:
		# Submit one opaque frame even when a load and its acknowledgement arrive together.
		curtain_just_closed = false
	elif curtain_remaining > 0.0:
		curtain_remaining = maxf(0.0, curtain_remaining - delta)
		black_curtain.color.a = smoothstep(0.0, fade_duration, curtain_remaining)
		black_curtain.visible = curtain_remaining > 0.0


func set_classic_frame(image: Image) -> void:
	if classic_texture == null or classic_texture.get_size() != Vector2(image.get_size()):
		classic_texture = ImageTexture.create_from_image(image)
		classic_frame.texture = classic_texture
	else:
		classic_texture.update(image)
	waiting.hide()
	active_transition = false
	classic_material.set_shader_parameter("transition_running", false)


func start_transition(images: Array[Image], metadata: Dictionary) -> void:
	if images.size() < 2:
		return
	set_classic_frame(images[0])
	classic_material.set_shader_parameter("incoming", ImageTexture.create_from_image(images[1]))
	classic_material.set_shader_parameter("masked", images.size() == 3)
	if images.size() == 3:
		classic_material.set_shader_parameter("mask", ImageTexture.create_from_image(images[2]))
	classic_material.set_shader_parameter("vague", float(metadata["vague"]) / 256.0)
	classic_material.set_shader_parameter("transition_running", true)
	transition_start = Time.get_ticks_usec()
	transition_fps = float(metadata["fps"])
	transition_frames = float(metadata["duration"])
	active_transition = true


func advance_classic() -> void:
	if classic_texture == null:
		return
	var view := get_viewport().get_visible_rect().size
	var base := classic_texture.get_size()
	var factor := minf(view.x / base.x, view.y / base.y)
	classic_frame.size = base * factor
	classic_frame.position = (view - classic_frame.size) * 0.5
	classic_material.set_shader_parameter("display_scale", factor)
	if active_transition:
		var frames := floorf((Time.get_ticks_usec() - transition_start) * 0.000001 * transition_fps)
		classic_material.set_shader_parameter("progress", minf(1.0, frames / transition_frames))


func finish_transition() -> void:
	active_transition = false
	classic_material.set_shader_parameter("transition_running", false)


func set_windows(data: Array, image: Image = null) -> void:
	window_rects = data
	window_layer.visible = not data.is_empty()
	if image != null:
		if window_frame == null or window_frame.get_size() != Vector2(image.get_size()):
			window_frame = ImageTexture.create_from_image(image)
		else:
			window_frame.update(image)


func update_windows() -> void:
	if window_rects.is_empty() or window_frame == null:
		return
	var source := window_frame.get_size()
	var view := get_viewport().get_visible_rect().size
	var factor := minf(view.x / source.x, view.y / source.y)
	var origin := (view - source * factor) * 0.5
	while window_layer.get_child_count() < window_rects.size():
		var crop := TextureRect.new()
		crop.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		crop.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
		crop.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var material := ShaderMaterial.new()
		material.shader = CLASSIC
		crop.material = material
		window_layer.add_child(crop)
	for index in range(window_layer.get_child_count()):
		var crop: TextureRect = window_layer.get_child(index)
		crop.visible = index < window_rects.size()
		if not crop.visible:
			continue
		var rect: Array = window_rects[index]["rect"]
		var top_left := Vector2(rect[0], rect[1])
		var extent := Vector2(rect[2], rect[3])
		crop.texture = window_frame
		crop.position = origin + top_left * factor
		crop.size = extent * factor
		crop.material.set_shader_parameter("source_rect", Vector4(top_left.x / source.x,
			top_left.y / source.y, extent.x / source.x, extent.y / source.y))
		crop.material.set_shader_parameter("display_scale", factor)


func enqueue_toasts(data: Array) -> int:
	var received := 0
	for item in data:
		var id := int(item["id"])
		received = maxi(received, id)
		if id > last_toast:
			last_toast = id
			toast_queue.append(item)
	return received


func update_toasts(delta: float) -> void:
	for index in range(toast_cards.size() - 1, -1, -1):
		var card := toast_cards[index]
		card["age"] += delta
		if float(card["age"]) >= 2.8:
			card["panel"].queue_free()
			toast_cards.remove_at(index)
	while not toast_queue.is_empty() and toast_cards.size() < 3:
		var data: Dictionary = toast_queue.pop_front()
		toast_cards.append({"panel": make_toast(data), "age": 0.0, "id": data["id"]})
	var x := get_viewport().get_visible_rect().size.x - 24.0
	var y := badges_bottom
	for card in toast_cards:
		var panel_node: PanelContainer = card["panel"]
		var age: float = card["age"]
		var entrance := smoothstep(0.0, 0.24, age)
		var opacity := entrance * (1.0 - smoothstep(2.34, 2.8, age))
		panel_node.modulate.a = opacity
		panel_node.position.x = x - panel_node.size.x + (1.0 - entrance) * 50.0
		panel_node.position.y = y if age <= delta else lerpf(panel_node.position.y, y, 1.0 - exp(-delta * 17.0))
		y += panel_node.size.y + 8.0


func make_toast(data: Dictionary) -> PanelContainer:
	var item := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#171e21eb")
	style.border_color = Color("#c7ad737f")
	style.set_border_width_all(1)
	style.border_width_left = 3
	style.set_corner_radius_all(9)
	style.shadow_size = 6
	style.shadow_color = Color(0, 0, 0, 0.31)
	style.content_margin_left = 12.0
	style.content_margin_right = 14.0
	style.content_margin_top = 8.0
	style.content_margin_bottom = 8.0
	item.add_theme_stylebox_override("panel", style)
	item.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 11)
	item.add_child(line)
	var icon_name: String = data["icon_name"]
	var image: Texture2D
	if not icon_name.is_empty():
		image = toast_icons.fetch(icon_name, toast_assets.named_image.bind("Icons", icon_name))
	if image != null:
		var icon := TextureRect.new()
		icon.texture = image
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		icon.custom_minimum_size = Vector2(40, 40)
		line.add_child(icon)
	else:
		var emblem := Label.new()
		emblem.text = "↑" if data["kind"] == "level" else ("◉" if data["kind"] == "gold" else "◆")
		emblem.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label_style(emblem, 22, ACCENT)
		emblem.custom_minimum_size.x = 34
		line.add_child(emblem)
	var labels := VBoxContainer.new()
	labels.add_theme_constant_override("separation", 0)
	line.add_child(labels)
	var title := Label.new()
	title.text = data["title"]
	label_style(title, 13, ACCENT)
	labels.add_child(title)
	var name_label := Label.new()
	name_label.text = data["item_name"]
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.custom_minimum_size.x = clampf(font.get_string_size(name_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x, 126.0, 288.0)
	label_style(name_label, 20, INK)
	labels.add_child(name_label)
	var amount := Label.new()
	var count := int(data["amount"])
	amount.text = "%+d" % count
	label_style(amount, 22, Color("#f2ae9a") if count < 0 else Color("#f7dc9e"))
	line.add_child(amount)
	toast_layer.add_child(item)
	item.size = item.get_combined_minimum_size()
	return item


static func tone(values: Array) -> Vector4:
	return Vector4(values[0], values[1], values[2], values[3]) / 255.0


func update_screen(screen: Dictionary, delta: float) -> void:
	var color_tone := tone(screen["tone"])
	screen_tone.visible = color_tone != Vector4.ZERO
	if screen_tone.visible:
		tone_material.set_shader_parameter("tone", color_tone)
	var tint := tone(screen["flash"])
	flash.color = Color(tint.x, tint.y, tint.z, tint.w)
	flash.visible = tint.w > 0.0
	brightness.color = Color(0, 0, 0, 1.0 - float(screen["brightness"]) / 255.0)
	brightness.visible = brightness.color.a > 0.0
	weather.kind = int(screen["weather_type"])
	weather.visible = weather.kind != 0 and int(screen["weather_max"]) > 0
	if weather.visible:
		weather.area = get_viewport().get_visible_rect().size
		weather.amount = int(screen["weather_max"])
		weather.elapsed += delta
		weather.queue_redraw()


func update_pictures(data: Array) -> void:
	var view := get_viewport().get_visible_rect().size
	var scale_factor := minf(view.x / NATIVE.x, view.y / NATIVE.y)
	picture_layer.position = (view - NATIVE * scale_factor) * 0.5
	picture_layer.scale = Vector2.ONE * scale_factor
	var showing := {}
	for picture in data:
		var number := int(picture["number"])
		var image_name: String = picture["name"]
		showing[number] = true
		if not picture_sprites.has(number):
			var new_sprite := Sprite2D.new()
			new_sprite.z_index = number
			new_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			new_sprite.material = ShaderMaterial.new()
			picture_layer.add_child(new_sprite)
			picture_sprites[number] = new_sprite
		var sprite: Sprite2D = picture_sprites[number]
		if sprite.get_meta(&"picture_name", "") != image_name:
			sprite.texture = picture_textures.fetch(image_name, toast_assets.named_image.bind("Pictures", image_name))
			sprite.set_meta(&"picture_name", image_name)
		sprite.centered = int(picture["origin"]) != 0
		sprite.position = Vector2(picture["x"], picture["y"])
		sprite.scale = Vector2(picture["zoom_x"], picture["zoom_y"]) / 100.0
		sprite.rotation = -deg_to_rad(float(picture["angle"]))
		sprite.modulate.a = float(picture["opacity"]) / 255.0
		sprite.material.shader = picture_shaders[clampi(int(picture["blend_type"]), 0, 2)]
		sprite.material.set_shader_parameter("tone", tone(picture["tone"]))
	for number in picture_sprites.keys():
		if not showing.has(number):
			var sprite: Sprite2D = picture_sprites[number]
			picture_layer.remove_child(sprite)
			sprite.queue_free()
			picture_sprites.erase(number)


func clear_map_pictures() -> void:
	picture_textures.clear()
	for sprite: Sprite2D in picture_sprites.values():
		picture_layer.remove_child(sprite)
		sprite.queue_free()
	picture_sprites.clear()


func update_portrait(ref: Dictionary) -> void:
	var path := str(ref.get("path", ""))
	var region: Array = ref.get("region", [])
	var crop := Rect2i()
	if region.size() == 4:
		crop = Rect2i(int(region[0]), int(region[1]), int(region[2]), int(region[3]))
	var key := [path, crop]
	if key == portrait_key:
		return
	portrait_key = key
	portrait_art.texture = null if path.is_empty() else portrait_textures.fetch(key, portrait_image.bind(path, crop))
	portrait_frame.visible = portrait_art.texture != null
	if portrait_frame.visible:
		var extent := portrait_art.texture.get_size()
		var fit := minf(120.0 / extent.x, 140.0 / extent.y)
		portrait_art.custom_minimum_size = extent * fit


func portrait_image(path: String, crop: Rect2i) -> Image:
	var image: Image
	if FileAccess.file_exists(toast_assets.game_dir.path_join(path)):
		image = toast_assets.load_image(path)
	elif path.begins_with("Graphics/"):
		image = toast_assets.named_image(path.get_base_dir().trim_prefix("Graphics/"), path.get_file())
	if image != null and crop.has_area() and Rect2i(Vector2i.ZERO, image.get_size()).encloses(crop):
		return image.get_region(crop)
	return image


func update_message(data: Dictionary, anchor: Vector2) -> void:
	anchor_on_screen = Vector2.INF
	if data.is_empty() or float(data["opacity"]) <= 0.0:
		message_layer.hide()
		update_portrait({})
		displayed_message = -1
		return
	message_layer.show()
	message_layer.modulate.a = float(data["opacity"]) / 255.0
	var view := get_viewport().get_visible_rect().size
	var id := int(data["id"])
	if displayed_message != id or choices.get_child_count() != data["choices"].size() + (1 if data["number"] != null else 0):
		displayed_message = id
		update_portrait(data.get("portrait", {}))
		speaker.text = str(data.get("speaker", ""))
		speaker.visible = not speaker.text.is_empty()
		body.text = data["text"]
		body.visible = not body.text.is_empty()
		for label in choices.get_children():
			choices.remove_child(label)
			label.queue_free()
		for option in data["choices"]:
			var label := Label.new()
			label_style(label, 21, INK)
			label.text = str(option)
			choices.add_child(label)
		if data["number"] != null:
			var digits := Label.new()
			label_style(digits, 23, ACCENT)
			choices.add_child(digits)
	message_gold.visible = data.get("gold") != null
	if message_gold.visible:
		message_gold.text = "金钱  %d" % int(data["gold"])
	var width := 180.0
	for line in body.text.split("\n"):
		width = maxf(width, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, 23).x + 5.0)
	body.custom_minimum_size.x = minf(width, minf(560.0, view.x - (236.0 if portrait_frame.visible else 84.0)))
	var selected := int(data["choice_index"])
	for index in range(data["choices"].size()):
		var label: Label = choices.get_child(index)
		label.text = ("▸  " if selected == index else "    ") + str(data["choices"][index])
		label.add_theme_color_override("font_color", ACCENT if selected == index else INK)
	if data["number"] != null and choices.get_child_count() > data["choices"].size():
		var digits: Label = choices.get_child(choices.get_child_count() - 1)
		digits.text = str(int(data["number"])).pad_zeros(int(data["number_digits"]))
	panel.size = panel.get_combined_minimum_size()
	var available := Rect2(Vector2(20, 20), view - Vector2(40, 40))
	var anchored: bool = anchor.is_finite() and available.has_point(anchor) and data["choices"].is_empty()
	tail.visible = anchored
	tail_border.visible = anchored
	if not anchored:
		panel.position = Vector2((view.x - panel.size.x) * 0.5, view.y * 0.73 - panel.size.y * 0.5)
		return
	anchor_on_screen = anchor
	var below := anchor.y - panel.size.y - 20.0 < available.position.y
	var point := Vector2(anchor.x - panel.size.x * 0.5, anchor.y + 17.0 if below else anchor.y - panel.size.y - 17.0)
	panel.position = point.clamp(available.position, available.end - panel.size)
	var join_y := panel.position.y + (0.0 if below else panel.size.y)
	var join_x := clampf(anchor.x, panel.position.x + 17.0, panel.position.x + panel.size.x - 17.0)
	tail_border.polygon = PackedVector2Array([Vector2(join_x - 10, join_y), anchor, Vector2(join_x + 10, join_y)])
	var inset := 1.0 if below else -1.0
	tail.polygon = PackedVector2Array([Vector2(join_x - 8, join_y + inset),
		anchor + Vector2(0, inset * 2.0), Vector2(join_x + 8, join_y + inset)])
