extends Control

const XP = preload("res://xp_assets.gd")
const PAPER := Color("#fbedd4")
const MUTED := Color("#bdb29f")
const GOLD := Color("#ebbe79")
const LINE := Color("#80684b")
const GLASS := Color("#201b17dc")
const ROW := Color("#322821cc")
const SELECTED := Color("#65492b")
const UP := Color("#a4dab0")
const DOWN := Color("#f3a18e")
const DESIGN := Vector2(1280, 720)
const TITLES := {
	"main": "队伍菜单", "items": "物品", "skills": "特技", "equip": "装备",
	"status": "角色状态", "tasks": "任务日志", "save": "保存进度", "load": "载入进度", "shop": "商店", "exit": "结束游戏"
}
const STATS := {"atk": "攻击", "pdef": "物防", "mdef": "魔防", "str": "力量",
	"dex": "灵巧", "agi": "速度", "int": "魔力"}
const HP := [Color("#9a493e"), Color("#efa589")]
const SP := [Color("#477784"), Color("#95d2cc")]
const EXP := [Color("#8e6739"), Color("#e6be79")]

var font: Font
var assets: XP
var data: Dictionary = {}
var speed := 1.0
var art_textures := XP.TextureCache.new(XP.ART_TEXTURE_LIMIT)
var icons := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var styles: Dictionary = {}
var ramps: Dictionary = {}
var backdrop := false


func setup(menu_font: Font, game_assets: XP) -> void:
	font = menu_font
	assets = game_assets
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(queue_redraw)
	hide()


func update_view(next: Dictionary, rate: float, world: bool) -> void:
	visible = not next.is_empty()
	if next != data or rate != speed or backdrop != world:
		data = next
		speed = rate
		backdrop = world
		queue_redraw()


func surface(rect: Rect2, fill: Color = GLASS, stroke: Color = LINE, radius: int = 12) -> void:
	var key := [fill, stroke, radius]
	if not styles.has(key):
		var style := StyleBoxFlat.new()
		style.bg_color = fill
		style.border_color = stroke
		style.set_border_width_all(1)
		style.set_corner_radius_all(radius)
		style.anti_aliasing = true
		styles[key] = style
	draw_style_box(styles[key], rect)


func text(at: Vector2, content: Variant, px: int = 20, color: Color = PAPER, width: float = -1.0,
		align: HorizontalAlignment = HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(font, at, str(content), align, width, px, color, TextServer.JUSTIFICATION_NONE,
		TextServer.DIRECTION_AUTO, TextServer.ORIENTATION_HORIZONTAL)


func paragraph(rect: Rect2, content: Variant, px: int, color: Color = PAPER, offset: float = 0.0) -> void:
	var wrapped := TextParagraph.new()
	wrapped.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
	wrapped.width = rect.size.x
	wrapped.add_string(str(content), font, px)
	var y := -offset
	for line in range(wrapped.get_line_count()):
		var height := wrapped.get_line_size(line).y + 7.0
		if y >= -8.0 and y + height <= rect.size.y:
			wrapped.draw_line(get_canvas_item(), rect.position + Vector2(0, y), line, color)
		y += height
		if y >= rect.size.y:
			break


func inset(rect: Rect2, amount: float) -> Rect2:
	return rect.grow(-amount)


func badge(rect: Rect2, label: Variant, color: Color = GOLD, selected: bool = false) -> void:
	surface(rect, SELECTED if selected else ROW, GOLD if selected else LINE, 8)
	text(rect.position + Vector2(7, rect.size.y * 0.5 + 6), label, 17, color, rect.size.x - 14,
		HORIZONTAL_ALIGNMENT_CENTER)


func asset(ref: Dictionary) -> Texture2D:
	var path := str(ref.get("path", ""))
	if path.is_empty():
		return null
	return art_textures.fetch(path, artwork_image.bind(path))


func artwork_image(path: String) -> Image:
	if FileAccess.file_exists(assets.game_dir.path_join(path)):
		return assets.load_image(path)
	return assets.named_image(path.get_base_dir().get_file(), path.get_file())


func named(folder: String, name: String) -> Texture2D:
	if name.is_empty():
		return null
	var cache := icons if folder == "Icons" else art_textures
	return cache.fetch(folder + "/" + name, assets.named_image.bind(folder, name))


func artwork(texture: Texture2D, rect: Rect2, region: Rect2 = Rect2(), integer_upscale: bool = false,
		opacity: float = 1.0) -> void:
	if texture == null or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var source := Rect2(Vector2.ZERO, texture.get_size())
	if region.has_area():
		source = region.intersection(source)
	if not source.has_area():
		return
	var ratio := rect.size / source.size
	var factor := minf(ratio.x, ratio.y)
	if integer_upscale and factor >= 1.0:
		factor = floorf(factor)
	var fitted := source.size * factor
	var destination := Rect2((rect.get_center() - fitted * 0.5).round(), fitted)
	draw_texture_rect_region(texture, destination, source, Color(1, 1, 1, opacity))


func art_ref(ref: Dictionary, rect: Rect2) -> void:
	var crop: Array = ref.get("region", [])
	var region := Rect2()
	if crop.size() == 4:
		region = Rect2(float(crop[0]), float(crop[1]), float(crop[2]), float(crop[3]))
	artwork(asset(ref), rect, region, false, float(ref.get("opacity", 255)) / 255.0)


func walking(actor: Dictionary, rect: Rect2) -> void:
	var name := str(actor.get("character", ""))
	if name.is_empty():
		return
	var sheet := assets.character(name, int(actor.get("hue", 0)))
	if sheet != null:
		var frame := sheet.get_size() / 4.0
		artwork(sheet, rect, Rect2(Vector2.ZERO, frame), true)


func meter(rect: Rect2, ratio: float, colors: Array) -> void:
	surface(rect, Color("#120f0de6"), Color("#514434"), 4)
	var fill := inset(rect, 1)
	fill.size.x *= clampf(ratio, 0.0, 1.0)
	if fill.size.x <= 0.0:
		return
	if not ramps.has(colors):
		var gradient := Gradient.new()
		gradient.colors = PackedColorArray(colors)
		var ramp := GradientTexture2D.new()
		ramp.gradient = gradient
		ramp.width = 128
		ramp.height = 1
		ramps[colors] = ramp
	draw_texture_rect(ramps[colors], fill, false)


func gauge(rect: Rect2, label: String, amount: Variant, maximum: Variant, colors: Array) -> void:
	var count := int(amount) if amount != null else 0
	var total := int(maximum) if maximum != null else 0
	var caption := "%d / %d" % [count, total] if total > 0 else "—"
	text(rect.position, label, 14, colors[1])
	text(rect.position, caption, 15, PAPER, rect.size.x, HORIZONTAL_ALIGNMENT_RIGHT)
	meter(Rect2(rect.position + Vector2(0, 8), Vector2(rect.size.x, 8)),
		float(count) / float(total) if total > 0 else 0.0, colors)


func clock_label(seconds: int) -> String:
	return "%02d:%02d:%02d" % [floori(seconds / 3600.0), floori(seconds / 60.0) % 60, seconds % 60]


func _draw() -> void:
	if data.is_empty() or font == null:
		return
	var fit := minf(size.x / DESIGN.x, size.y / DESIGN.y)
	draw_set_transform((size - DESIGN * fit) * 0.5, 0.0, Vector2.ONE * fit)
	var kind := str(data["kind"])
	var viewer: Variant = data.get("viewer")
	if viewer is Dictionary:
		draw_viewer(viewer)
		return
	draw_line(Vector2(62, 125), Vector2(1218, 125), LINE, 1.0, true)
	text(Vector2(64, 103), TITLES.get(kind, ""), 42)
	if kind == "main":
		text(Vector2(520, 102), data.get("map", ""), 20, GOLD, 696, HORIZONTAL_ALIGNMENT_RIGHT)
	match kind:
		"main": draw_main()
		"items", "skills": draw_inventory(kind == "skills")
		"equip": draw_equip()
		"status": draw_status()
		"tasks": draw_tasks()
		"save", "load": draw_saves()
		"shop": draw_shop()
		"exit": draw_exit()
	draw_set_transform(Vector2.ZERO)


func draw_main() -> void:
	var commands: Dictionary = data["commands"]
	var party: Array = data["party"]
	surface(Rect2(64, 144, 274, 505))
	for i in range(commands["rows"].size()):
		var rect := Rect2(80, 160 + i * 46, 242, 40)
		var selected: bool = i == int(commands["index"])
		var disabled: bool = (i < 4 and party.is_empty()) or (i == 5 and data["save_disabled"])
		surface(rect, SELECTED if selected else ROW, GOLD if selected and commands["active"] else LINE, 7)
		text(rect.position + Vector2(15, 27), commands["rows"][i], 22, MUTED if disabled else PAPER, 190)
		if selected:
			text(rect.position + Vector2(213, 26), "›", 24, GOLD)
	draw_line(Vector2(86, 493), Vector2(316, 493), LINE, 1, true)
	var stats := [["金钱", str(int(data["gold"]))], ["步数", str(int(data["steps"]))],
		["游戏时间", clock_label(int(data["seconds"]))], ["游戏速度", "%s×" % speed]]
	for i in range(stats.size()):
		var y := 519 + 32 * i
		text(Vector2(96, y), stats[i][0], 15, MUTED)
		text(Vector2(96, y), stats[i][1], 18, GOLD, 210, HORIZONTAL_ALIGNMENT_RIGHT)
	var selected: Variant = data["actor_index"]
	for i in range(mini(party.size(), 4)):
		draw_party_card(party[i], Rect2(361, 144 + i * 129, 855, 118), selected != null and int(selected) == i)


func draw_party_card(actor: Dictionary, rect: Rect2, selected: bool) -> void:
	surface(rect, Color("#28201be9") if selected else GLASS, GOLD if selected else LINE)
	var base := rect.position
	surface(Rect2(base + Vector2(17, 15), Vector2(104, 87)), ROW, LINE, 8)
	walking(actor, Rect2(base + Vector2(20, 13), Vector2(98, 92)))
	text(base + Vector2(143, 41), actor["name"], 27, PAPER, 548)
	badge(Rect2(base + Vector2(rect.size.x - 108, 16), Vector2(88, 30)), "Lv. %d" % int(actor["level"]))
	var states := "  /  ".join(actor["states"])
	text(base + Vector2(143, 67), states if not states.is_empty() else "状态正常", 15, MUTED, 625)
	var width := (rect.size.x - 185.0) / 3.0
	gauge(Rect2(base + Vector2(143, 91), Vector2(width, 16)), "HP", actor["hp"], actor["maxhp"], HP)
	gauge(Rect2(base + Vector2(156 + width, 91), Vector2(width, 16)), "SP", actor["sp"], actor["maxsp"], SP)
	gauge(Rect2(base + Vector2(169 + width * 2, 91), Vector2(width, 16)), "EXP", actor["exp"], actor["next_exp"], EXP)


func draw_list(list: Dictionary, rect: Rect2, columns: int, kind: String) -> void:
	var rows: Array = list.get("rows", [])
	if rows.is_empty():
		text(rect.position + Vector2(0, 43), "暂无条目", 20, MUTED, rect.size.x, HORIZONTAL_ALIGNMENT_CENTER)
		return
	var width := (rect.size.x - 12.0 * (columns - 1)) / columns
	for i in range(rows.size()):
		var row: Dictionary = rows[i]
		var active: bool = list.get("active", false)
		var selected := int(list.get("index", -1)) == i + int(list.get("offset", 0))
		var slot := Rect2(rect.position + Vector2((i % columns) * (width + 12), floori(float(i) / columns) * 48),
			Vector2(width, 42))
		var color := PAPER if row.get("enabled", true) or kind == "equip" else MUTED
		surface(slot, SELECTED if selected and active else ROW, GOLD if selected and active else LINE, 6)
		var icon := named("Icons", str(row.get("icon", "")))
		artwork(icon, Rect2(slot.position + Vector2(8, 5), Vector2(34, 32)), Rect2(), true)
		var label := str(row["name"])
		if kind == "equip" and row.get("empty", false):
			label = "卸下装备"
		text(slot.position + Vector2(49, 28), label, 19, color, width - 145)
		var detail := ""
		if kind == "skills" and row.get("sp") != null:
			detail = "%d SP" % int(row["sp"])
		elif kind == "shop" and row.get("price") != null:
			detail = "%d G" % int(row["price"])
		elif row.get("count") != null:
			detail = "×%d" % int(row["count"])
		if not detail.is_empty():
			badge(Rect2(slot.end.x - 88, slot.position.y + 6, 79, 30), detail, GOLD if row.get("enabled", true) else MUTED)
	if int(list.get("total", 0)) > rows.size():
		text(Vector2(rect.end.x - 120, rect.end.y - 3), "%d / %d" % [int(list["index"]) + 1, int(list["total"])],
			15, MUTED, 120, HORIZONTAL_ALIGNMENT_RIGHT)


func draw_help() -> void:
	surface(Rect2(64, 575, 1152, 74))
	text(Vector2(84, 607), "说明", 17, GOLD)
	paragraph(Rect2(148, 585, 1048, 62), data.get("help", ""), 19)


func draw_tabs(commands: Dictionary, y: float = 145.0) -> void:
	var labels: Array = commands.get("rows", [])
	if labels.is_empty():
		return
	var width := minf(160.0, (1152.0 - (labels.size() - 1) * 9.0) / labels.size())
	for i in range(labels.size()):
		badge(Rect2(64 + i * (width + 9), y, width, 38), labels[i], PAPER, i == int(commands.get("index", -1)))


func draw_inventory(skills: bool) -> void:
	if skills:
		var actor: Dictionary = data["actor"]
		surface(Rect2(64, 144, 1152, 52))
		walking(actor, Rect2(78, 147, 45, 46))
		text(Vector2(137, 177), "%s    Lv. %d" % [actor["name"], int(actor["level"])], 22)
		text(Vector2(860, 177), "SP  %d / %d" % [int(actor["sp"]), int(actor["maxsp"])], 20, SP[1], 331, HORIZONTAL_ALIGNMENT_RIGHT)
	else:
		draw_tabs(data["tabs"])
	surface(Rect2(64, 206, 1152, 352))
	draw_list(data["list"], Rect2(82, 218, 1116, 337), 2, str(data["kind"]))
	draw_help()
	if data.get("lesson") != null:
		text(Vector2(965, 101), "教训   %d" % int(data["lesson"]), 18, GOLD, 250, HORIZONTAL_ALIGNMENT_RIGHT)
	if data.get("target") is Dictionary:
		draw_target(data["target"])


func draw_target(target: Dictionary) -> void:
	draw_rect(Rect2(Vector2.ZERO, DESIGN), Color("#100d0a65"))
	surface(Rect2(687, 178, 529, 459), Color("#211b16fa"))
	text(Vector2(714, 220), "使用目标", 27, GOLD)
	for i in range(target["party"].size()):
		var actor: Dictionary = target["party"][i]
		var y := 241 + i * 91
		var index := int(target["index"])
		var selected := index == -1 or index == i or index == i - 10
		surface(Rect2(711, y, 482, 80), SELECTED if selected else ROW, GOLD if selected else LINE)
		walking(actor, Rect2(723, y + 5, 65, 70))
		text(Vector2(800, y + 30), actor["name"], 19, PAPER, 370)
		gauge(Rect2(800, y + 55, 167, 16), "HP", actor["hp"], actor["maxhp"], HP)
		gauge(Rect2(990, y + 55, 173, 16), "SP", actor["sp"], actor["maxsp"], SP)


func diff(amount: int) -> String:
	return "▲ +%d" % amount if amount > 0 else ("▼ %d" % amount if amount < 0 else "—")


func diff_color(amount: int) -> Color:
	return UP if amount > 0 else (DOWN if amount < 0 else MUTED)


func draw_equip() -> void:
	var actor: Dictionary = data["actor"]
	var stats: Dictionary = actor["stats"]
	var preview: Dictionary = data["preview"]
	surface(Rect2(64, 144, 342, 414))
	walking(actor, Rect2(81, 153, 57, 61))
	text(Vector2(149, 182), actor["name"], 24, PAPER, 240)
	text(Vector2(149, 205), "Lv. %d" % int(actor["level"]), 15, GOLD)
	var index := 0
	for stat in STATS:
		var y := 225 + index * 43
		surface(Rect2(82, y, 306, 36), ROW, LINE, 6)
		text(Vector2(95, y + 25), STATS[stat], 18, MUTED)
		text(Vector2(174, y + 25), int(stats[stat]), 19, PAPER, 45, HORIZONTAL_ALIGNMENT_RIGHT)
		if preview.get(stat) != null:
			var delta := int(preview[stat]) - int(stats[stat])
			text(Vector2(233, y + 25), "→ %d" % int(preview[stat]), 17, PAPER, 60)
			text(Vector2(302, y + 25), diff(delta), 17, diff_color(delta), 75, HORIZONTAL_ALIGNMENT_RIGHT)
		index += 1
	surface(Rect2(426, 144, 343, 414))
	text(Vector2(447, 187), "当前装备", 25, GOLD)
	for i in range(actor["equipment"].size()):
		var row: Dictionary = actor["equipment"][i]
		var y := 207 + i * 65
		var selected := int(data["slot"]) == i
		surface(Rect2(444, y, 306, 57), SELECTED if selected else ROW, GOLD if selected else LINE, 7)
		artwork(named("Icons", str(row.get("icon", ""))), Rect2(455, y + 15, 28, 27), Rect2(), true)
		text(Vector2(494, y + 21), actor["slots"][i], 14, GOLD, 237)
		text(Vector2(494, y + 45), row["name"], 18, PAPER, 237)
	surface(Rect2(789, 144, 427, 414))
	text(Vector2(810, 187), "候选装备", 25, GOLD)
	draw_list(data["list"], Rect2(808, 202, 388, 352), 1, "equip")
	draw_help()


func draw_status() -> void:
	var actor: Dictionary = data["actor"]
	text(Vector2(850, 100), "‹    %d / %d    ›" % [int(data["actor_index"]) + 1, int(data["party_size"])],
		20, GOLD, 366, HORIZONTAL_ALIGNMENT_RIGHT)
	surface(Rect2(64, 144, 331, 505))
	var portrait: Variant = data.get("portrait")
	if portrait is Dictionary and asset(portrait) != null:
		art_ref(portrait, Rect2(86, 165, 287, 365))
	elif named("Battlers", str(actor["battler"])) != null:
		artwork(named("Battlers", str(actor["battler"])), Rect2(86, 165, 287, 365))
	else:
		walking(actor, Rect2(86, 165, 287, 365))
	text(Vector2(87, 563), actor["name"], 27, PAPER, 285)
	paragraph(Rect2(88, 577, 286, 67), "%s    Lv. %d" % [actor["job"], int(actor["level"])], 19, GOLD)
	var states := "  /  ".join(actor["states"])
	if not states.is_empty():
		text(Vector2(88, 630), states, 17, MUTED, 285)
	surface(Rect2(413, 144, 803, 104))
	gauge(Rect2(436, 200, 232, 20), "HP", actor["hp"], actor["maxhp"], HP)
	gauge(Rect2(697, 200, 232, 20), "SP", actor["sp"], actor["maxsp"], SP)
	gauge(Rect2(958, 200, 232, 20), "EXP", actor["exp"], actor["next_exp"], EXP)
	surface(Rect2(413, 265, 373, 384))
	text(Vector2(437, 306), "能力", 25, GOLD)
	var maximum := 1
	for stat in STATS:
		maximum = maxi(maximum, int(actor["stats"][stat]))
	var i := 0
	for stat in STATS:
		var y := 340 + i * 42
		var amount := int(actor["stats"][stat])
		text(Vector2(437, y + 8), STATS[stat], 18, MUTED)
		meter(Rect2(502, y - 2, 174, 10), float(amount) / maximum, EXP)
		text(Vector2(697, y + 8), amount, 18, PAPER, 63, HORIZONTAL_ALIGNMENT_RIGHT)
		i += 1
	surface(Rect2(803, 265, 413, 384))
	text(Vector2(827, 306), "装备", 25, GOLD)
	for slot in range(actor["equipment"].size()):
		var y := 328 + slot * 60
		var item: Dictionary = actor["equipment"][slot]
		surface(Rect2(826, y, 367, 51), ROW, LINE, 7)
		artwork(named("Icons", str(item.get("icon", ""))), Rect2(836, y + 10, 32, 32), Rect2(), true)
		text(Vector2(878, y + 19), actor["slots"][slot], 14, GOLD, 305)
		text(Vector2(878, y + 40), item["name"], 18, PAPER, 305)


func draw_tasks() -> void:
	var entries: Array = data["list"]
	var selected := int(data["index"])
	surface(Rect2(64, 144, 365, 505))
	surface(Rect2(450, 144, 766, 505))
	text(Vector2(86, 186), "当前任务", 24, GOLD)
	if entries.is_empty():
		text(Vector2(90, 236), "暂无任务", 20, MUTED)
		return
	var first := maxi(0, selected - 6)
	for i in range(first, mini(first + 7, entries.size())):
		var entry: Dictionary = entries[i]
		var y := 207 + (i - first) * 60
		surface(Rect2(82, y, 329, 54), SELECTED if i == selected else ROW, GOLD if i == selected else LINE, 7)
		text(Vector2(94, y + 34), entry["name"], 18, PAPER, 221)
		badge(Rect2(315, y + 13, 84, 28), entry.get("type", entry["status"]), GOLD)
	if selected < 0 or selected >= entries.size():
		return
	text(Vector2(479, 191), entries[selected]["name"], 29, PAPER, 699)
	text(Vector2(480, 222), "%s · %s" % [entries[selected]["type"], entries[selected]["status"]], 16, GOLD)
	draw_line(Vector2(480, 239), Vector2(1186, 239), LINE, 1, true)
	draw_task_detail(Rect2(480, 259, 704, 367), str(data["detail"]), float(data["scroll"]))


func draw_task_detail(rect: Rect2, detail: String, scroll: float) -> void:
	var lines: Array[Dictionary] = []
	var total := 0.0
	for source in detail.split("\n"):
		var line := source.strip_edges()
		if line.is_empty():
			total += 15.0
			continue
		var heading := line.ends_with("：") or (line.begins_with("【") and line.ends_with("】"))
		var layout := TextParagraph.new()
		layout.width = rect.size.x
		layout.break_flags = TextServer.BREAK_MANDATORY | TextServer.BREAK_WORD_BOUND | TextServer.BREAK_ADAPTIVE
		layout.add_string(line, font, 19 if heading else 21)
		for i in range(layout.get_line_count()):
			var height := layout.get_line_size(i).y + 6.0
			lines.append({"layout": layout, "index": i, "top": total, "height": height, "heading": heading})
			total += height
	var offset := minf(scroll * 0.8, maxf(total - rect.size.y, 0.0))
	for line in lines:
		var y := float(line["top"]) - offset
		if y >= 0.0 and y + float(line["height"]) <= rect.size.y:
			line["layout"].draw_line(get_canvas_item(), rect.position + Vector2(0, y), line["index"], GOLD if line["heading"] else PAPER)


func draw_saves() -> void:
	var index := int(data["index"])
	var pages := ceili(int(data["slots"]) / 4.0)
	text(Vector2(485, 103), "‹    %d / %d    ›" % [floori(index / 4.0) + 1, pages], 20, GOLD, 309, HORIZONTAL_ALIGNMENT_CENTER)
	for i in range(data["files"].size()):
		var file: Dictionary = data["files"][i]
		var y := 145 + i * 127
		var selected := int(file["index"]) == index
		surface(Rect2(64, y, 1152, 112), SELECTED if selected else GLASS, GOLD if selected else LINE)
		text(Vector2(92, y + 48), "存档 %02d" % (int(file["index"]) + 1), 26, PAPER)
		if not file["exists"]:
			text(Vector2(92, y + 80), "空存档", 18, MUTED)
			continue
		text(Vector2(92, y + 80), file["map"], 19, GOLD, 425)
		for actor in range(file["party"].size()):
			var member: Dictionary = file["party"][actor]
			var x := 518 + actor * 94
			walking(member, Rect2(x, y + 9, 76, 69))
			if member.get("level") != null:
				text(Vector2(x, y + 96), "Lv. %d" % int(member["level"]), 15, MUTED, 76, HORIZONTAL_ALIGNMENT_CENTER)
		text(Vector2(991, y + 49), clock_label(int(file["seconds"])), 24, PAPER, 193, HORIZONTAL_ALIGNMENT_RIGHT)
		text(Vector2(991, y + 80), file["date"], 16, MUTED, 193, HORIZONTAL_ALIGNMENT_RIGHT)


func draw_exit() -> void:
	var commands: Dictionary = data["commands"]
	surface(Rect2(387, 190, 506, 290))
	for i in range(commands["rows"].size()):
		var selected := i == int(commands["index"])
		var enabled := i != 0 or bool(data["can_load"])
		badge(Rect2(417, 225 + i * 73, 446, 56), str(commands["rows"][i]).strip_edges(),
			PAPER if enabled else MUTED, selected)


func draw_shop() -> void:
	draw_tabs(data["commands"])
	badge(Rect2(1009, 145, 206, 38), "持有金钱   %d" % int(data["gold"]))
	surface(Rect2(64, 200, 670, 359))
	surface(Rect2(756, 200, 460, 359))
	if data.get("list") is Dictionary:
		draw_list(data["list"], Rect2(82, 212, 634, 345), 1, "shop")
	var item: Variant = data.get("item")
	if item is Dictionary:
		artwork(named("Icons", str(item["icon"])), Rect2(775, 214, 48, 48), Rect2(), true)
		text(Vector2(838, 247), item["name"], 24, PAPER, 347)
		text(Vector2(783, 280), "持有   ×%d" % int(item["count"]), 18, GOLD)
		for i in range(data["comparison"].size()):
			var change: Dictionary = data["comparison"][i]
			var y := 296 + i * 60
			surface(Rect2(777, y, 418, 53), ROW, LINE, 7)
			text(Vector2(790, y + 22), change["actor"], 19, PAPER, 244)
			text(Vector2(790, y + 45), change["equipped"]["name"], 16, MUTED, 242)
			var delta: Variant = change["delta"]
			text(Vector2(1045, y + 31), diff(int(delta)) if delta != null else "不可装备",
				17, diff_color(int(delta)) if delta != null else MUTED, 134, HORIZONTAL_ALIGNMENT_RIGHT)
	draw_help()
	var quantity: Variant = data.get("number")
	if quantity is Dictionary:
		surface(Rect2(85, 236, 625, 193), Color("#231c16fa"), GOLD)
		text(Vector2(107, 276), "交易数量", 24, GOLD)
		text(Vector2(108, 324), "‹    %d / %d    ›" % [int(quantity["number"]), int(quantity["max"])], 30, PAPER)
		meter(Rect2(109, 349, 565, 12), float(quantity["number"]) / maxf(1.0, float(quantity["max"])), EXP)
		text(Vector2(107, 397), "合计   %d" % (int(quantity["number"]) * int(quantity["price"])), 21, PAPER,
			560, HORIZONTAL_ALIGNMENT_RIGHT)


func draw_viewer(viewer: Dictionary) -> void:
	var layout := str(viewer.get("layout", ""))
	var images: Array = viewer.get("images", [])
	if layout == "Window_Cg" or layout == "<null>" or layout.is_empty():
		draw_rect(Rect2(Vector2.ZERO, DESIGN), Color("#120f0d"))
		for ref in images:
			art_ref(ref, Rect2(60, 15, 1160, 652))
		return
	text(Vector2(64, 103), "CG 图鉴" if layout == "Window_Cgbook" else "卡片图鉴", 42)
	text(Vector2(1010, 103), "第 %d 页" % int(viewer["page"]), 20, GOLD, 206, HORIZONTAL_ALIGNMENT_RIGHT)
	var thumbs: Array = viewer["thumbnails"]
	if not thumbs.is_empty():
		var cards := layout != "Window_Cgbook"
		var columns := 4 if cards else 3
		var width := (1152.0 - 17.0 * (columns - 1)) / columns
		for i in range(thumbs.size()):
			var rect := Rect2(64 + (i % columns) * (width + 17), 131 + floori(float(i) / columns) * 174, width, 158)
			var selected := viewer.get("index") != null and i == int(viewer["index"])
			surface(rect, SELECTED if selected else GLASS, GOLD if selected else LINE)
			art_ref(thumbs[i], inset(rect, 6))
			if cards:
				var count: Variant = thumbs[i].get("count")
				badge(Rect2(rect.end.x - 69, rect.end.y - 38, 61, 30), "×%d" % int(count) if count != null else "—")
	if layout == "Window_Card":
		draw_rect(Rect2(Vector2.ZERO, DESIGN), Color("#100d0ab0"))
		surface(Rect2(399, 129, 482, 523), Color("#211b16fa"), GOLD)
		for ref in images:
			art_ref(ref, Rect2(420, 148, 440, 484))
