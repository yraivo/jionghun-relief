extends Control
## RGSS owns page changes, selection, number input and fade timing.
const XP = preload("res://xp_assets.gd")
const UI = preload("res://hd2d_ui.gd")
const PAPER := Color("#c8bcad", 0.88)
const EDGE := Color("#f4eee1", 0.74)
const LETTER := Color("#3b3429")
const NAME := Color("#443925")
const POINT := 23.0
const STEP := 29.0

class NameTag:
	var text := ""
	var width := 0.0


var speaker := NameTag.new()
var assets: XP
var ui: UI
var portraits := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var portrait_frame := Polygon2D.new()
var tail_border := Polygon2D.new()
var tail := Polygon2D.new()
var anchor_on_screen := Vector2.INF
var message := {}
var page_key := []
var layout := TextParagraph.new()
var box := Rect2()
var spoken := false
var inset := 0.0
var option_width := 0.0
var pitch := STEP


func setup(font: Font, source: XP) -> void:
	assets = source
	ui = UI.new(self, font)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(tail_border)
	add_child(tail)
	add_child(portrait_frame)
	portrait_frame.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	tail_border.color = EDGE
	tail.color = PAPER
	hide()


func portrait_image(path: String, crop: Rect2i) -> Image:
	var image: Image
	if FileAccess.file_exists(assets.game_dir.path_join(path)):
		image = assets.load_image(path)
	elif path.begins_with("Graphics/"):
		image = assets.named_image(path.get_base_dir().trim_prefix("Graphics/"), path.get_file())
	if image != null and crop.has_area() and Rect2i(Vector2i.ZERO, image.get_size()).encloses(crop):
		return image.get_region(crop)
	return image


func read_face(ref: Variant) -> Texture2D:
	var path := ""
	var crop := Rect2i()
	if ref is Dictionary:
		path = str(ref.get("path", ""))
		var r: Array = ref.get("region", [])
		if r.size() == 4:
			crop = Rect2i(int(r[0]), int(r[1]), int(r[2]), int(r[3]))
	elif ref is String and not ref.is_empty():
		path = "Graphics/Pictures/" + ref
	if path.is_empty():
		return null
	return portraits.fetch([path, crop], portrait_image.bind(path, crop))


func measure() -> void:
	var face := read_face(message.get("portrait"))
	portrait_frame.texture = face
	portrait_frame.visible = face != null
	speaker.text = str(message.get("speaker", ""))
	speaker.width = ui.width(speaker.text, 17, true)
	spoken = not speaker.text.is_empty() or face != null
	var content := str(message.text)
	var options: Array = message.choices
	var w := maxf(258, speaker.width)
	for line in content.split("\n"):
		w = maxf(w, ui.width(line, 20) + 4)
	w = minf(w, 656)
	inset = 136 if face else 36
	option_width = 310
	for option in options:
		option_width = clampf(maxf(option_width, ui.width(option, 20) + 64), 310, 1110)
	layout = TextParagraph.new()
	layout.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
	layout.width = w
	layout.add_string(content, ui.body, 20)
	var n := maxi(1, layout.get_line_count())
	pitch = STEP
	var height := maxf(n * pitch + (37 if spoken else 28), 112 if face else 73)
	if height + extra_height() > 640:
		layout.width = 1020
		w = 1020
		n = maxi(1, layout.get_line_count())
		pitch = clampf((599 - extra_height()) / n, 22, STEP)
		height = n * pitch + 37
	box.size = Vector2(w + inset + 48 if spoken else 1160, height)


func extra_height() -> float:
	var lines: int = message.choices.size() + int(message.get("number") != null)
	return lines * 28 + (24 if lines > 0 else 0)


func present(data: Dictionary, anchor := Vector2.INF) -> void:
	anchor_on_screen = Vector2.INF
	visible = not data.is_empty() and float(data.get("opacity", 255)) > 0
	if not visible:
		message = {}
		speaker.text = ""
		page_key.clear()
		tail.hide()
		tail_border.hide()
		portrait_frame.hide()
		portrait_frame.texture = null
		return
	var key := [data.id, data.text, data.get("portrait"), data.choices,
		data.get("speaker"), data.get("number_digits")]
	message = data
	if key != page_key:
		page_key = key.duplicate(true)
		measure()
	modulate.a = float(data.get("opacity", 255)) / 255.0
	var fit := minf(size.x / UI.DESIGN.x, size.y / UI.DESIGN.y)
	if fit <= 0:
		return
	var origin := (size - UI.DESIGN * fit) * 0.5
	var at := (anchor - origin) / fit
	var safe := Rect2(18, 23, 1244, 673)
	var span := box.size + Vector2(0, extra_height())
	var anchored: bool = spoken and at.is_finite() and safe.has_point(at) and message.choices.is_empty()
	tail.visible = anchored
	tail_border.visible = anchored
	box.position = Vector2((1280 - span.x) * 0.5, 647 - span.y)
	if anchored:
		anchor_on_screen = anchor
		# Shorten the tail near the top before moving the balloon below the speaker.
		var below := at.y - span.y - 24 < safe.position.y
		box.position = Vector2(at.x - span.x * 0.5, at.y + 78 if below else at.y - span.y - 64)
		box.position = box.position.clamp(safe.position, safe.end - span).round()
		# Below the head, approach from the side so the tail misses the face.
		var join_x := at.x
		if below:
			join_x += 68 if at.x + 68 <= box.end.x - 34 else -68
		var join := Vector2(clampf(join_x, box.position.x + 34, box.end.x - 34), box.position.y if below else box.end.y)
		var half_width := clampf(join.distance_to(at) * 0.095, 2.5, 6.0)
		join = origin + join * fit
		var d := Vector2(half_width * fit, 0)
		tail_border.polygon = PackedVector2Array([join - d, anchor, join + d])
		tail.polygon = PackedVector2Array([join - d * 0.83, anchor + Vector2(0, 3 if below else -3), join + d * 0.83])
		tail_border.color = Color(EDGE, 0.24)
	if portrait_frame.visible:
		place_face(origin, fit)
	queue_redraw()


func place_face(origin: Vector2, fit: float) -> void:
	var image := portrait_frame.texture.get_size()
	var extent := image * minf(111 / image.x, (box.size.y - 6) / image.y)
	portrait_frame.position = origin + (box.position + Vector2(4, (box.size.y - extent.y) * 0.5)) * fit
	portrait_frame.scale = Vector2.ONE * fit
	var cut := minf(POINT, extent.x * 0.26)
	var pts := PackedVector2Array([Vector2(0, extent.y * 0.5), Vector2(cut, 0), Vector2(extent.x - 10, 0),
		Vector2(extent.x, 0), extent, Vector2(extent.x - 10, extent.y), Vector2(cut, extent.y)])
	portrait_frame.polygon = pts
	for i in pts.size():
		pts[i] = pts[i] / extent * image
	portrait_frame.uv = pts
	portrait_frame.vertex_colors = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE,
		Color(1, 1, 1, 0), Color(1, 1, 1, 0), Color.WHITE, Color.WHITE])


func hexagon(r: Rect2, cut: float) -> PackedVector2Array:
	return PackedVector2Array([Vector2(r.position.x, r.get_center().y), r.position + Vector2(cut, 0),
		Vector2(r.end.x - cut, r.position.y), Vector2(r.end.x, r.get_center().y), r.end - Vector2(cut, 0),
		Vector2(r.position.x + cut, r.end.y)])


func _draw() -> void:
	if message.is_empty():
		return
	ui.begin(size)
	var ink := LETTER if spoken else UI.INK
	var x := box.position.x + inset
	if spoken:
		draw_colored_polygon(hexagon(box, POINT), PAPER)
		var edge := hexagon(box.grow(-2), POINT - 1)
		edge.append(edge[0])
		draw_polyline(edge, EDGE, ui.pixel, true)
		if not speaker.text.is_empty():
			var w := minf(box.end.x - x - 34, maxf(85, speaker.width + 34))
			draw_colored_polygon(hexagon(Rect2(x - 14, box.position.y - 10, w, 28), 7), Color("#c8bcad", 0.98))
			ui.text(x, box.position.y + 9, speaker.text, 17, NAME, w - 25, HORIZONTAL_ALIGNMENT_LEFT, true, false)
	else:
		draw_rect(box, Color(0, 0, 0, 0.70))
		ui.rule(box.position.x, box.position.y, box.size.x)
		ui.rule(box.position.x, box.end.y, box.size.x)
	var text_top := box.get_center().y - layout.get_line_count() * pitch * 0.5 + (8 if spoken else 0)
	for i in layout.get_line_count():
		var line := Vector2(x, text_top + pitch * i).round()
		ui.paragraph_line(layout, line, i, ink, not spoken)
	if message.get("gold") != null:
		ui.notice(Rect2(938, 22, 314, 44))
		ui.text(960, 51, "金钱    %d" % int(message.gold), 19, UI.INK, 258, UI.RIGHT)
	if extra_height() > 0:
		draw_choices()
	elif message.get("ready", false):
		var mark := box.end - Vector2(41, 23 + 2 * sin(Time.get_ticks_msec() * TAU / 1250.0))
		ui.text(mark.x - 5, mark.y + 4, "◆", 14, ink, 22, UI.CENTER, false, not spoken)


func draw_choices() -> void:
	var x := (1280 - option_width) * 0.5
	var y := box.end.y + 15
	draw_rect(Rect2(x, y - 5, option_width, extra_height() - 14), Color(0, 0, 0, 0.82))
	ui.rule(x, y - 5, option_width)
	for i in range(message.choices.size()):
		if i == int(message.choice_index):
			ui.cursor(Rect2(x, y, option_width, 28), "choices")
		ui.text(x + 24, y + 21, message.choices[i], 20, UI.INK, option_width - 42)
		y += 28
	if message.get("number") != null:
		var digits := str(int(message.number)).pad_zeros(int(message.number_digits))
		var start := 640 - digits.length() * 11
		for i in digits.length():
			if i == message.get("number_index"):
				ui.cursor(Rect2(start + 22 * i, y, 22, 28), "digits", false)
			ui.text(start + i * 22, y + 21, digits[i], 20, UI.INK, 22, UI.CENTER)
