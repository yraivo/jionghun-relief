extends RefCounted
## Shared drawing primitives. Coordinates and text baselines use the 1280×720 canvas.

const INK := Color("#f2f2ee")
const MUTED := Color("#a9a9a4")
const DISABLED := Color(INK, 0.38)
const LINE := Color("#8e8e88")
const DARK := Color("#05060a")
const BLUE := Color("#4a52a8")
const HP := Color("#6fa06a")
const SP := Color("#5b86a6")
const UP := Color("#35c4cf")
const DANGER := Color("#e05a4a")
const KEY := Color("#cdbfa0")
const DESIGN := Vector2(1280, 720)
const RIGHT := HORIZONTAL_ALIGNMENT_RIGHT
const CENTER := HORIZONTAL_ALIGNMENT_CENTER
const SERIFS := ["Noto Serif SC", "Source Han Serif SC"]

# Also usable as a Label's normal style, e.g. the bridge connection notice.
class NoticeStyle extends StyleBox:
	var pixel := 1.0

	func _init() -> void:
		content_margin_left = 40
		content_margin_right = 40
		content_margin_top = 8
		content_margin_bottom = 8

	func _draw(canvas: RID, rect: Rect2) -> void:
		var w := minf(48, rect.size.x * 0.25)
		var ink := Color(0, 0, 0, 0.70)
		var line := Color("#8e8e88")
		for strip in [rect, Rect2(rect.position.x, rect.end.y - pixel, rect.size.x, pixel)]:
			var color := ink if strip == rect else line
			var clear := Color(color, 0)
			var middle: Rect2 = strip.grow_individual(-w, 0, -w, 0)
			RenderingServer.canvas_item_add_rect(canvas, middle, color)
			for side in [-1, 1]:
				var a := Vector2(middle.position.x if side < 0 else middle.end.x, strip.position.y)
				var b := a + Vector2(side * w, 0)
				var down := Vector2(0, strip.size.y)
				RenderingServer.canvas_item_add_polygon(canvas, PackedVector2Array([a, b, b + down, a + down]),
					PackedColorArray([color, clear, clear, color]))


var notice_style := NoticeStyle.new()
var node: CanvasItem
var title: Font
var body: Font
var pad := false
var cursors := {}
var pixel := 1.0
var sampling := 1.0


func _init(canvas: CanvasItem, heading: Font) -> void:
	node = canvas
	title = heading
	body = body_font(heading)


static func body_font(heading: Font) -> Font:
	var spaced := FontVariation.new()
	spaced.spacing_glyph = 1
	var installed := OS.get_system_fonts()
	var names: Array = SERIFS.filter(func(family: String) -> bool: return installed.has(family))
	if names.is_empty():
		# Windows without a Noto serif only has SimSun, which is too thin over a
		# 3D scene. Use the bundled sans at reading weight instead.
		if not heading is FontVariation:
			return heading
		spaced.base_font = heading.base_font
		spaced.variation_opentype = {0x77676874: 450} # OpenType wght
		return spaced
	var serif := SystemFont.new()
	serif.font_names = PackedStringArray(names)
	serif.font_weight = 500
	serif.fallbacks = [heading]
	spaced.base_font = serif
	return spaced


func observe(event: InputEvent) -> void:
	if event is InputEventJoypadButton or (event is InputEventJoypadMotion and absf(event.axis_value) > 0.45):
		pad = true
	elif event is InputEventKey or event is InputEventMouseButton:
		pad = false


func begin(area: Vector2) -> void:
	var fit := minf(area.x / DESIGN.x, area.y / DESIGN.y)
	node.draw_set_transform((area - DESIGN * fit) * 0.5, 0, Vector2.ONE * fit)
	set_resolution(fit)


func set_resolution(draw_scale := 1.0) -> void:
	var factor := maxf(0.01, draw_scale * node.get_screen_transform().get_scale().x)
	pixel = maxf(1.0, 1.0 / factor)
	# Rasterize glyphs at the displayed size without filtering pixel sprites.
	# Quantize during window dragging to avoid a new font atlas for every pixel.
	sampling = clampf(snappedf(factor, 0.125), 0.5, 4.0)


func width(value: String, px: int, bold := false) -> float:
	return (title if bold else body).get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x


func text(x: float, y: float, value: Variant, px := 20, color := INK, span := -1.0,
		align := HORIZONTAL_ALIGNMENT_LEFT, bold := false, shadow := true) -> void:
	var face := title if bold else body
	var label := str(value)
	if label.is_empty():
		return
	if span > 0 and width(label, px, bold) > span:
		px = mini(px, maxi(14, floori(float(px) * span / width(label, px, bold))))
		if width(label, px, bold) > span:
			var length := mini(label.length(), ceili(span / px * 2.5))
			while length > 0 and width(label.left(length) + "…", px, bold) > span:
				length -= 1
			label = label.left(length) + "…"
	var at := Vector2(x, y).round()
	if shadow:
		node.draw_string(face, at + Vector2.DOWN / sampling, label, align, span, px, Color(0, 0, 0, color.a * 0.5),
			TextServer.JUSTIFICATION_NONE, TextServer.DIRECTION_AUTO, TextServer.ORIENTATION_HORIZONTAL, sampling)
	node.draw_string(face, at, label, align, span, px, color,
		TextServer.JUSTIFICATION_NONE, TextServer.DIRECTION_AUTO, TextServer.ORIENTATION_HORIZONTAL, sampling)


func paragraph_line(layout: TextParagraph, at: Vector2, index: int, color: Color, shadow := true) -> void:
	if shadow:
		layout.draw_line(node.get_canvas_item(), at + Vector2.DOWN / sampling, index, Color(0, 0, 0, color.a * 0.5), sampling)
	layout.draw_line(node.get_canvas_item(), at, index, color, sampling)


func gradient(r: Rect2, left: Color, right: Color) -> void:
	node.draw_polygon(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end,
		Vector2(r.position.x, r.end.y)]), PackedColorArray([left, right, right, left]))


func fade(r: Rect2, color: Color) -> void:
	gradient(r, color, Color(color, 0))


func rule(x: float, y: float, length: float, color := LINE) -> void:
	fade(Rect2(x, y, length, pixel), color)


func divider(x: float, top := 51.0, bottom := 668.0) -> void:
	node.draw_rect(Rect2(x, top, pixel, bottom - top), Color(LINE, 0.63))


func header(label: String) -> void:
	fade(Rect2(0, 0, 720, 51), Color.BLACK)
	text(30, 36, label, 24, INK, 570, HORIZONTAL_ALIGNMENT_LEFT, true)
	rule(0, 51, 600)


func footer(help: String, hints: Array = []) -> Array[Rect2]:
	var hit_areas: Array[Rect2] = []
	node.draw_rect(Rect2(0, 668, 1280, 52), Color(0, 0, 0, 0.82))
	node.draw_rect(Rect2(0, 668, 1280, pixel), LINE)
	if hints.is_empty():
		hints = [["A" if pad else "Enter", "确认"], ["B" if pad else "Esc", "返回"]]
	var x := 1252.0
	for i in range(hints.size() - 1, -1, -1):
		var right := x
		var pair: Array = hints[i]
		x -= width(pair[1], 18)
		text(x, 701, pair[1], 18)
		var w := maxf(23, width(pair[0], 14, true) + 8)
		x -= w + 8
		node.draw_rect(Rect2(x, 683, w, 23), KEY)
		text(x, 700, pair[0], 14, DARK, w, CENTER, true, false)
		hit_areas.push_front(Rect2(x - 10, 670, right - x + 20, 50))
		x -= 24
	text(28, 702, help.replace("\n", " "), 20, INK, x - 32)
	return hit_areas


func heading(x: float, y: float, w: float, label: String, end := "") -> void:
	node.draw_rect(Rect2(x, y, w, 20), Color(0, 0, 0, 0.45))
	text(x + 13, y + 16, label, 15, MUTED, w - 110)
	text(x, y + 16, end, 15, MUTED, w - 45, RIGHT)
	rule(x, y + 20, w)


func hand(tip: Vector2) -> void:
	var pts := PackedVector2Array([Vector2(-21, -2), Vector2(-17, -2), Vector2(-12, -9),
		Vector2(-10, -9), Vector2(-10, -7), Vector2(-12, -3), Vector2(-1, -3),
		Vector2(1, -1), Vector2(0, 1), Vector2(-7, 1), Vector2(-9, 7), Vector2(-16, 7),
		Vector2(-18, 5), Vector2(-21, 5)])
	for i in pts.size():
		pts[i] += tip.round()
	node.draw_colored_polygon(pts, Color.WHITE)
	pts.append(pts[0])
	node.draw_polyline(pts, Color(0, 0, 0, 0.6), pixel, true)


func cursor(rect: Rect2, key: String = "", pointer := true) -> Rect2:
	var now := Time.get_ticks_msec()
	if not key.is_empty():
		var motion: Dictionary = cursors.get(key, {})
		if motion.is_empty() or motion.to != rect:
			var last: Rect2 = motion.get("current", rect)
			if absf(last.position.y - rect.position.y) > 140 or now - int(motion.get("last", 0)) > 200:
				last = rect
			motion = {"from": last, "to": rect, "start": now}
			cursors[key] = motion
		var t := clampf((now - int(motion.start)) / 80.0, 0, 1)
		rect.position = motion.from.position.lerp(rect.position, 1.0 - (1.0 - t) * (1.0 - t))
		motion.current = rect
		motion.last = now
	var a := 0.75 + sin(now * TAU / 1600.0) * 0.055
	fade(Rect2(rect.position, Vector2(rect.size.x * 0.88, rect.size.y)), Color(BLUE, a))
	rule(rect.position.x, rect.position.y, rect.size.x, Color("#aab4ff"))
	rule(rect.position.x, rect.end.y - pixel, rect.size.x, Color("#222856"))
	if pointer:
		hand(Vector2(rect.position.x + 12, rect.get_center().y))
	return rect


func scroll(r: Rect2, first: int, shown: int, total: int) -> void:
	if total <= shown or total <= 0:
		return
	var h := maxf(12, r.size.y * shown / total)
	var y := r.position.y + (r.size.y - h) * first / (total - shown)
	node.draw_rect(r, Color(0, 0, 0, 0.4))
	node.draw_rect(Rect2(r.position.x, y, 2, h), MUTED)


func tooltip(at: Vector2, value: String, limit: float) -> void:
	if value.is_empty():
		return
	var layout := TextParagraph.new()
	layout.width = limit - 48
	layout.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
	layout.add_string(value, body, 17)
	var count := mini(2, layout.get_line_count())
	var w := minf(limit, width(value, 17) + 56)
	var h := 10 + count * 23
	var dark := Color(0, 0, 0, 0.82)
	node.draw_colored_polygon(PackedVector2Array([at + Vector2(8, 0), at + Vector2(14, -6), at + Vector2(20, 0)]), dark)
	node.draw_rect(Rect2(at, Vector2(w - 44, h)), dark)
	fade(Rect2(at + Vector2(w - 44, 0), Vector2(44, h)), dark)
	for i in count:
		paragraph_line(layout, at + Vector2(10, 5 + i * 23), i, INK)


func gauge(x: float, y: float, end: float, label: String, amount: int, maximum: int, color: Color) -> void:
	var suffix := "/%d" % maximum
	var n := str(amount)
	var small := width(suffix, 16)
	var room := end - x - 18
	var big := minf(width(n, 20), room - small)
	text(x, y, label, 12, MUTED)
	text(end - small - big, y, n, 20, DANGER if amount == 0 and label == "HP" else INK, big, RIGHT)
	text(end - small, y, suffix, 16, MUTED)
	node.draw_rect(Rect2(x, y + 3, end - x, 3), Color(0, 0, 0, 0.7))
	var fill := clampf(float(amount) / maxi(1, maximum), 0, 1)
	node.draw_rect(Rect2(x, y + 3, (end - x) * fill, 3), color)
	for edge in [x, end]:
		node.draw_rect(Rect2(edge, y + 2, pixel, 5), LINE)


func vitals(actor: Dictionary, end: float, y: float, active := false) -> void:
	text(end - 152, y, actor.name, 17, Color("#c2f4fa") if active else INK, minf(208, 1418 - end), HORIZONTAL_ALIGNMENT_LEFT, true)
	gauge(end - 144, y + 24, end, "HP", int(actor.hp), int(actor.maxhp), HP)
	gauge(end - 110, y + 50, end, "SP", int(actor.sp), int(actor.maxsp), SP)


func notice(rect: Rect2) -> void:
	notice_style.pixel = pixel
	node.draw_style_box(notice_style, rect)


func window(rect: Rect2) -> void:
	node.draw_rect(rect, Color(0, 0, 0, 0.8))
	for y in [rect.position.y, rect.position.y + 4, rect.end.y - 4, rect.end.y]:
		node.draw_rect(Rect2(rect.position.x, y, rect.size.x, pixel), LINE)
	var p := rect.position + Vector2(5, 4)
	node.draw_rect(Rect2(p, Vector2(6, 6)), LINE, false, pixel)
	node.draw_line(p + Vector2(0, 6), p + Vector2(0, 16), LINE, pixel)
	node.draw_line(p + Vector2(6, 0), p + Vector2(16, 0), LINE, pixel)
