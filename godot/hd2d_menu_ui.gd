extends Control

const UI = preload("res://hd2d_ui.gd")
const ICON_SHADER = preload("res://hd2d_ui_icon.gdshader")
const PAGES := ["items", "skills", "equip", "status", "tasks", "save", "exit"]
const PAGE_ART := ["物品-液-超神水", "Skill-状态攻击", "武器-剑-正义之剑", "防具-头-武士头盔",
	"物品-书-相册", "物品-纸-小偷的纸条", "物品-钥匙1"]
const CATEGORIES := ["物品-液-超神水", "物品-军粮丸", "武器-剑-正义之剑", "防具-手-木盾",
	"防具-头-武士头盔", "防具-体-铠甲", "防具-饰-四叶草项链", "物品-钥匙2"]
const XP = preload("res://xp_assets.gd")
const DESIGN := Vector2(1280, 720)
const TITLES := {
	"main": "队伍菜单", "items": "物品", "skills": "技能", "equip": "装备",
	"status": "角色状态", "tasks": "任务日志", "save": "保存进度", "load": "载入进度", "shop": "商店", "exit": "结束游戏"
}
const STATS := {"atk": "攻击", "pdef": "物防", "mdef": "魔防", "str": "力量",
	"dex": "灵巧", "agi": "速度", "int": "魔力"}
var ui: UI
var glass: ShaderMaterial
var monochrome := Node2D.new()
var symbols := []
var summary := {}
var members := []
var font: Font
var assets: XP
var data: Dictionary = {}
var speed := 1.0
var art_textures := XP.TextureCache.new(XP.ART_TEXTURE_LIMIT)
var icons := XP.TextureCache.new(XP.SMALL_TEXTURE_LIMIT)
var backdrop := false


func setup(menu_font: Font, game_assets: XP, material_bg: ShaderMaterial) -> void:
	ui = UI.new(self, menu_font)
	glass = material_bg
	var mono := ShaderMaterial.new()
	mono.shader = ICON_SHADER
	monochrome.material = mono
	add_child(monochrome)
	monochrome.draw.connect(draw_symbols)
	font = menu_font
	assets = game_assets
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	resized.connect(queue_redraw)
	hide()


func _input(event: InputEvent) -> void:
	ui.observe(event)


func _process(_delta: float) -> void:
	if visible:
		queue_redraw()


func draw_symbols() -> void:
	for entry in symbols:
		monochrome.draw_texture_rect(entry[0], entry[1], false, entry[2])


func symbol(icon: String, x: float, y: float, w: float, opacity := 1.0, tint := Color.WHITE) -> void:
	var image := named("Icons", icon)
	if image:
		symbols.append([image, Rect2(x, y, w, w), Color(tint, opacity)])


func update_view(next: Dictionary, rate: float, world: bool) -> void:
	visible = not next.is_empty()
	if next != data or rate != speed or backdrop != world:
		# Only the root menu carries the complete party. Refresh it with live target/actor data.
		if next.is_empty():
			summary = {}
			members = []
			ui.cursors.clear()
		elif next.get("kind") == "main":
			summary = next
			members = next.party.duplicate()
		elif next.get("target") is Dictionary:
			members = next.target.party.duplicate()
		elif next.get("actor") is Dictionary:
			if members.is_empty():
				members = [next.actor]
			for i in members.size():
				if members[i].id == next.actor.id:
					members[i] = next.actor
					break
		data = next
		speed = rate
		backdrop = world
		queue_redraw()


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


func clock_label(seconds: int) -> String:
	return "%02d:%02d:%02d" % [floori(seconds / 3600.0), floori(seconds / 60.0) % 60, seconds % 60]


func _draw() -> void:
	if data.is_empty() or font == null:
		return
	var fit := minf(size.x / DESIGN.x, size.y / DESIGN.y)
	ui.begin(size)
	monochrome.position = (size - DESIGN * fit) * 0.5
	monochrome.scale = Vector2.ONE * fit
	symbols.clear()
	monochrome.queue_redraw()
	var kind := str(data["kind"])
	glass.set_shader_parameter("panel_right", 720.0)
	glass.set_shader_parameter("party", true)
	if data.get("viewer") is Dictionary:
		draw_viewer(data.viewer)
		return
	match kind:
		"main": draw_main()
		"items", "skills": draw_inventory(kind == "skills")
		"equip": draw_equip()
		"status": draw_status()
		"shop": draw_shop()
		"tasks", "save", "load", "exit":
			glass.set_shader_parameter("panel_right", 0.0)
			glass.set_shader_parameter("party", false)
			ui.header(TITLES[kind])
			match kind:
				"tasks": draw_tasks()
				"save", "load": draw_saves()
				"exit": draw_exit()


func draw_main() -> void:
	var commands: Dictionary = data.commands
	var index := int(commands.index)
	var hints := ["查看或使用物品", "查看或使用技能", "更换角色装备", "查看角色状态", "查看任务日志", "保存当前进度", "载入进度或结束游戏"]
	glass.set_shader_parameter("panel_right", 264.0)
	ui.header(TITLES.main)
	ui.divider(264)
	for i in range(commands.rows.size()):
		var selected := i == index
		var disabled := (i < 4 and members.is_empty()) or (i == 5 and bool(data.save_disabled))
		var y := 92 + 48 * i
		var band := Rect2(0, y, 228, 40)
		if selected:
			band = ui.cursor(band, "main", false)
		tab(y, 230, selected, PAGE_ART[i] if i < PAGE_ART.size() else "", commands.rows[i], disabled)
		if selected and commands.active:
			ui.hand(Vector2(27, band.get_center().y))
	party_info()
	ui.text(986, 107, "步数  %d" % int(data.steps), 15, UI.MUTED, 136)
	ui.text(1122, 107, "速度  %s×" % speed, 15, UI.MUTED, 121, UI.RIGHT)
	party_rows(data.get("actor_index"), true)
	var hint: String = hints[index] if index >= 0 and index < hints.size() else ""
	if data.get("actor_index") != null:
		hint = "请选择角色"
	elif index == 5 and data.save_disabled:
		hint = "当前无法存档"
	elif index < 4 and members.is_empty():
		hint = "暂无队伍成员"
	ui.footer(str(data.get("map", "")) + "　　" + hint)


func tab(y: float, w: float, active: bool, icon: String, label := "", disabled := false) -> void:
	var vertices := PackedVector2Array([Vector2(0, y), Vector2(w - 20, y), Vector2(w, y + 20),
		Vector2(w - 20, y + 40), Vector2(0, y + 40)])
	draw_colored_polygon(vertices, Color(0, 0, 0, 0.12 if active and w > 100 else 0.42))
	var alpha := 1.0 if active else 0.35
	draw_polyline(vertices, Color(Color.WHITE, alpha), ui.pixel, true)
	symbol(icon, w - 45 if label.is_empty() else (14 if w < 140 else 30), y + 7, 26, 0.38 if disabled else alpha)
	ui.text(44 if w < 140 else 75, y + 27, label, 20, UI.DISABLED if disabled else UI.INK, w - (62 if w < 140 else 100))


func navigation(kind: String, edge: float, title: String) -> void:
	ui.header(TITLES[kind])
	ui.divider(136)
	ui.divider(180)
	ui.divider(edge)
	draw_rect(Rect2(136, 52, 44, 616), Color(0, 0, 0, 0.53))
	for i in PAGES.size():
		var selected: bool = kind == PAGES[i]
		tab(92 + i * 48, 95 if selected else 75, selected, PAGE_ART[i])
	if kind in PAGES:
		symbol(PAGE_ART[PAGES.find(kind)], edge - 86, 18, 72, 0.22)
	ui.text(193, 92, title, 19, UI.INK, edge - 300, HORIZONTAL_ALIGNMENT_LEFT, true)


func party_info() -> void:
	ui.divider(960)
	if summary.is_empty():
		return
	ui.text(998, 46, "时间", 14, UI.KEY)
	ui.text(1050, 46, clock_label(int(summary.seconds)), 18, UI.INK, 192, UI.RIGHT)
	symbol("物品-1日圆硬币", 1002, 61, 22, 1, UI.KEY)
	ui.text(1050, 79, int(summary.gold), 18, UI.INK, 192, UI.RIGHT)


func party_rows(target: Variant = null, details := false) -> void:
	for i in mini(members.size(), 4):
		var a: Dictionary = members[i]
		var y := 146 + i * 128
		var selected := target != null and int(target) in [-1, i, i - 10]
		if selected:
			ui.cursor(Rect2(960, y - 21, 320, 85), "" if int(target) == -1 else "party")
		walking(a, Rect2(982, y - 24, 76, 96))
		ui.vitals(a, 1212, y)
		ui.text(1049, y + 54, "LV", 12, UI.MUTED)
		ui.text(1067, y + 54, int(a.level), 19, UI.INK, 34)
		var states := " / ".join(a.get("states", []))
		if details:
			var exp_label := "EXP   —"
			if a.get("exp") != null and a.get("next_exp") != null:
				exp_label = "EXP  %d/%d" % [int(a.exp), int(a.next_exp)]
			ui.text(983, y + 82, states if states else "状态正常", 14, UI.MUTED, 135)
			ui.text(1122, y + 82, exp_label, 14, UI.MUTED, 133, UI.RIGHT)
		elif states:
			ui.text(1058, y + 81, states, 14, UI.MUTED, 201)


func actors_rail(actor: Dictionary) -> void:
	for i in mini(4, members.size()):
		var y := 110 + i * 46
		if members[i].id == actor.id:
			ui.cursor(Rect2(136, y, 44, 40), "members", false)
		walking(members[i], Rect2(140, y, 36, 40))


func rows(list: Dictionary, x: float, edge: float, kind: String, focus: bool) -> void:
	var entries: Array = list.get("rows", [])
	if entries.is_empty():
		ui.text(x + 41, 149, "暂无条目", 20, UI.MUTED)
		return
	var offset := int(list.get("offset", 0))
	var total := int(list.get("total", entries.size()))
	var index := int(list.get("index", -1)) - offset
	var w := edge - x
	var tip := Vector2.ZERO
	for i in entries.size():
		var row: Dictionary = entries[i]
		var y := 122 + i * 28
		if index == i:
			var band := ui.cursor(Rect2(x, y, w, 28), kind, focus)
			tip = Vector2(x + 64, band.end.y + 7)
		var color := UI.INK if row.get("enabled", true) else UI.DISABLED
		artwork(named("Icons", str(row.get("icon", ""))), Rect2(x + 15, y + 4, 20, 20), Rect2(), false, color.a)
		var name := "卸下装备" if row.get("empty", false) and kind == "equip" else str(row.name)
		var shop := kind == "shop"
		ui.text(x + 41, y + 21, name, 20, color, w - (280 if shop else 166))
		var amount: Variant = row.get("sp" if kind == "skills" else "count")
		if amount != null:
			ui.text(edge - (239 if shop else 117), y + 21, int(amount), 20, color, 72, UI.RIGHT)
		if shop and row.get("price") != null:
			ui.text(edge - 154, y + 21, "%d G" % int(row.price), 20, color, 131, UI.RIGHT)
	var h := 28 * entries.size()
	ui.rule(x, 123 + h, w, Color(UI.LINE, 0.6))
	ui.scroll(Rect2(edge - 6, 124, 2, 390 if kind in ["items", "skills"] else 194), offset, entries.size(), total)
	if total > entries.size():
		ui.text(edge - 175, 607, "%d / %d" % [int(list.index) + 1, total], 15, UI.MUTED, 130, UI.RIGHT)
	if focus and tip != Vector2.ZERO:
		ui.tooltip(tip, str(data.get("help", "")), w - 80)


func draw_inventory(skills: bool) -> void:
	var kind := str(data.kind)
	var tabs: Dictionary = data.get("tabs", {})
	var labels: Array = tabs.get("rows", [])
	var title := str(TITLES[kind])
	if skills:
		title = data.actor.name
	elif not labels.is_empty():
		title = labels[int(tabs.index)]
	navigation(kind, 720, title)
	if skills:
		actors_rail(data.actor)
	else:
		for i in labels.size():
			var y := 110 + i * 44
			var selected := int(tabs.index) == i
			if selected:
				ui.cursor(Rect2(136, y, 44, 40), "tabs", tabs.active)
			if i < CATEGORIES.size():
				symbol(CATEGORIES[i], 145, y + 7, 26, 1 if selected else 0.45)
			else:
				ui.text(140, y + 28, labels[i], 14, UI.INK, 36)
		if data.get("lesson") != null:
			ui.text(193, 643, "教训   %d" % int(data.lesson), 16, UI.MUTED)
	ui.heading(180, 99, 540, "名称", "消耗 SP" if skills else "持有数")
	var targeting := data.get("target") is Dictionary
	rows(data.list, 180, 720, kind, data.list.active and not targeting)
	party_info()
	party_rows(data.target.index if targeting else null)
	var hint := "请选择使用目标" if targeting else ("请选择技能" if skills else "请选择物品")
	if tabs.get("active", false):
		hint = str(data.get("help", "请选择分类"))
	ui.footer(hint)


func equipment(actor: Dictionary, x: float, y: float, width: float, selected: int, focus: bool) -> void:
	ui.heading(x, y, width, "部位")
	ui.text(x + 178, y + 16, "当前装备", 15, UI.MUTED)
	for i in range(actor.equipment.size()):
		var row: Dictionary = actor.equipment[i]
		var top := y + 23 + i * 28
		if i == selected:
			ui.cursor(Rect2(x, top, width, 28), "slots", focus)
		if i + 2 < CATEGORIES.size():
			symbol(CATEGORIES[i + 2], x + 15, top + 4, 20, 0.82)
		ui.text(x + 41, top + 21, actor.slots[i], 20, UI.INK, 102)
		artwork(named("Icons", str(row.get("icon", ""))), Rect2(x + 178, top + 4, 20, 20))
		ui.text(x + 204, top + 21, row.name, 20, UI.INK, width - 224)
	ui.rule(x, y + 25 + actor.equipment.size() * 28, width)


func parameters(actor: Dictionary, y: float, width: float, preview: Dictionary = {}) -> void:
	ui.heading(180, y, width, "能力值")
	var stats: Dictionary = actor.stats
	var keys := STATS.keys()
	for i in keys.size():
		var key: String = keys[i]
		var x := 195 + (i % 2) * width * 0.5
		var base := y + 45 + floori(i / 2.0) * 32
		var value := int(stats[key])
		ui.text(x, base, STATS[key], 19, UI.INK, 110)
		ui.text(x + 86, base, value, 20, UI.INK, 80, UI.RIGHT)
		if preview.get(key) != null and int(preview[key]) != value:
			var after := int(preview[key])
			var color := UI.UP if after > value else UI.MUTED
			ui.text(x + 173, base, "▸", 17, color)
			ui.text(x + 192, base, after, 20, color, 78)
		ui.rule(x, base + 8, width * 0.46, Color(UI.LINE, 0.48))


func draw_equip() -> void:
	var actor: Dictionary = data.actor
	var slot := int(data.slot)
	glass.set_shader_parameter("panel_right", 1280.0)
	navigation("equip", 823, "")
	ui.text(193, 92, actor.name, 19, UI.INK, 281, HORIZONTAL_ALIGNMENT_LEFT, true)
	actors_rail(actor)
	ui.text(491, 91, "LV  %d" % int(actor.level), 16, UI.MUTED)
	equipment(actor, 180, 99, 643, slot, not data.list.active)
	parameters(actor, 478, 643, data.preview)
	draw_rect(Rect2(824, 0, 456, 668), Color(0, 0, 0, 0.24))
	var title := "候选装备"
	if slot >= 0 and slot < actor.slots.size():
		title = actor.slots[slot]
		if slot + 2 < CATEGORIES.size():
			symbol(CATEGORIES[slot + 2], 1172, 18, 72, 0.22)
	ui.text(837, 92, title, 19, UI.INK, 310, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.heading(823, 99, 457, "名称", "持有数")
	rows(data.list, 823, 1280, "equip", data.list.active)
	var help := str(data.get("help", ""))
	ui.footer(help if help else ("请选择装备" if data.list.active else "请选择要更换的部位"))


func draw_portrait(actor: Dictionary) -> void:
	var ref: Variant = data.get("portrait")
	var image: Texture2D
	var opacity := 1.0
	var crop := Rect2()
	if ref is Dictionary:
		image = asset(ref)
		opacity = float(ref.get("opacity", 255)) / 255.0
		var region: Array = ref.get("region", [])
		if region.size() == 4:
			crop = Rect2(region[0], region[1], region[2], region[3])
	if not image:
		image = named("Battlers", str(actor.battler))
		crop = Rect2()
		opacity = 1.0
	if not image:
		walking(actor, Rect2(957, 205, 284, 290))
		return
	var full := Rect2(Vector2.ZERO, image.get_size())
	crop = crop.intersection(full) if crop.has_area() else full
	if not crop.has_area():
		return
	var extent := crop.size * minf(353 / crop.size.x, 600 / crop.size.y)
	var origin := Vector2(1103 - extent.x * 0.5, 668 - extent.y)
	# Fade only the left edge of the original source region.
	for limits in [Vector2(0, 0.18), Vector2(0.18, 1)]:
		var points := PackedVector2Array()
		var uv := PackedVector2Array()
		var colors := PackedColorArray()
		for p in [Vector2(limits.x, 0), Vector2(limits.y, 0), Vector2(limits.y, 1), Vector2(limits.x, 1)]:
			points.append(origin + extent * p)
			uv.append((crop.position + crop.size * p) / full.size)
			colors.append(Color(1, 1, 1, 0.0 if p.x == 0 else opacity))
		draw_polygon(points, colors, uv, image)


func draw_status() -> void:
	var actor: Dictionary = data.actor
	glass.set_shader_parameter("panel_right", 926.0)
	glass.set_shader_parameter("party", false)
	navigation("status", 926, "")
	actors_rail(actor)
	draw_portrait(actor)
	walking(actor, Rect2(230, 77, 100, 99))
	ui.text(390, 102, actor.name, 20, UI.INK, 415, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.rule(376, 115, 549)
	ui.text(390, 140, "LV  %d" % int(actor.level), 18)
	ui.text(485, 140, actor.job, 18, UI.INK, 336)
	var experience := "—"
	if actor.get("exp") != null and actor.get("next_exp") != null:
		experience = "%d / %d" % [int(actor.exp), int(actor.next_exp)]
	ui.text(390, 167, "EXP    " + experience, 17, UI.MUTED)
	ui.text(193, 92, "%d / %d" % [int(data.actor_index) + 1, int(data.party_size)], 15, UI.MUTED)
	draw_rect(Rect2(180, 188, 746, 51), Color(0, 0, 0, 0.45))
	ui.gauge(195, 217, 367, "HP", int(actor.hp), int(actor.maxhp), UI.HP)
	ui.gauge(406, 217, 578, "SP", int(actor.sp), int(actor.maxsp), UI.SP)
	var states := " / ".join(actor.states)
	ui.text(612, 217, states if states else "状态正常", 17, UI.MUTED, 292)
	ui.rule(180, 239, 746)
	parameters(actor, 262, 746)
	equipment(actor, 180, 463, 746, -1, false)
	ui.footer("查看角色的能力值与装备")


func draw_tasks() -> void:
	var entries: Array = data.list
	var selected := int(data.index)
	ui.window(Rect2(126, 112, 1084, 476))
	ui.divider(556, 117, 584)
	ui.text(150, 156, "当前任务", 19, UI.INK, 372, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.rule(126, 169, 430)
	ui.footer("查看任务详情", [["B" if ui.pad else "Esc", "返回"]])
	if entries.is_empty():
		ui.text(150, 206, "暂无任务", 20, UI.MUTED)
		return
	var first := clampi(selected - 12, 0, maxi(0, entries.size() - 14))
	for i in range(first, mini(first + 14, entries.size())):
		var entry: Dictionary = entries[i]
		var y := 181 + (i - first) * 28
		if i == selected:
			ui.cursor(Rect2(126, y, 430, 28), "tasks")
		ui.text(146, y + 21, "◆ %02d" % (i + 1), 16, UI.MUTED, 60)
		ui.text(210, y + 21, entry.name, 20, UI.INK, 232)
		ui.text(452, y + 21, entry.type, 15, UI.MUTED, 80, UI.RIGHT)
	ui.scroll(Rect2(549, 181, 2, 392), first, 14, entries.size())
	if selected < 0 or selected >= entries.size():
		return
	var task: Dictionary = entries[selected]
	ui.text(584, 156, task.name, 19, UI.INK, 404, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.text(994, 155, "%s · %s" % [task.type, task.status], 16, UI.MUTED, 188, UI.RIGHT)
	ui.rule(556, 169, 654)
	draw_task_detail(Rect2(584, 190, 585, 374), str(data.detail), float(data.scroll))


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
		layout.add_string(line, ui.title if heading else ui.body, 17 if heading else 20)
		for i in range(layout.get_line_count()):
			var height := layout.get_line_size(i).y + 6.0
			lines.append({"layout": layout, "index": i, "top": total, "height": height, "heading": heading})
			total += height
	var offset := minf(scroll * 0.8, maxf(total - rect.size.y, 0.0))
	for line in lines:
		var y := float(line["top"]) - offset
		if y >= 0.0 and y + float(line["height"]) <= rect.size.y:
			var at := rect.position + Vector2(0, y)
			ui.paragraph_line(line.layout, at, line.index, UI.MUTED if line.heading else UI.INK)
	ui.scroll(Rect2(rect.end.x + 24, rect.position.y, 2, rect.size.y), int(offset), int(rect.size.y), ceili(total))


func draw_saves() -> void:
	var index := int(data.index)
	var pages := ceili(int(data.slots) / 4.0)
	ui.window(Rect2(164, 94, 952, 530))
	ui.text(190, 139, "存档", 19, UI.INK, 200, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.text(824, 139, "‹   %d / %d   ›" % [floori(index / 4.0) + 1, pages], 17, UI.MUTED, 261, UI.RIGHT)
	for i in range(data.files.size()):
		var file: Dictionary = data.files[i]
		var y := 154 + i * 114
		ui.rule(164, y, 952)
		if int(file.index) == index:
			ui.cursor(Rect2(164, y + 1, 952, 113), "file")
		ui.text(189, y + 62, "◆ %02d" % (int(file.index) + 1), 18)
		if not file.exists:
			ui.text(282, y + 62, "空存档", 18, UI.MUTED)
			continue
		ui.text(282, y + 62, file.map, 20, UI.INK, 222)
		for j in range(file.party.size()):
			var member: Dictionary = file.party[j]
			var x := 509 + j * 87
			walking(member, Rect2(x, y + 2, 80, 85))
			if member.get("level") != null:
				ui.text(x, y + 101, "LV %d" % int(member.level), 15, UI.MUTED, 80, UI.CENTER)
		ui.text(877, y + 51, clock_label(int(file.seconds)), 20, UI.INK, 208, UI.RIGHT)
		ui.text(877, y + 80, file.date, 16, UI.MUTED, 208, UI.RIGHT)
	ui.footer(data.help)


func draw_exit() -> void:
	var commands: Dictionary = data.commands
	var height: int = 108 + 32 * commands.rows.size()
	var top := 360 - height * 0.5
	ui.window(Rect2(435, top, 410, height))
	ui.text(461, top + 44, TITLES.exit, 19, UI.INK, 356, HORIZONTAL_ALIGNMENT_LEFT, true)
	ui.rule(435, top + 58, 410)
	for i in range(commands.rows.size()):
		var y := top + 73 + i * 32
		if i == int(commands.index):
			ui.cursor(Rect2(435, y, 410, 28), "exit")
		var enabled := i != 0 or bool(data.can_load)
		ui.text(466, y + 21, str(commands.rows[i]).strip_edges(), 20, UI.INK if enabled else UI.DISABLED, 348)
	ui.footer("请选择操作")


func draw_shop() -> void:
	glass.set_shader_parameter("panel_right", 823.0)
	var commands: Dictionary = data.commands
	var index := int(commands.index)
	var trading := data.get("list") is Dictionary
	var quantity: Variant = data.get("number")
	var item: Variant = data.get("item")
	ui.header(TITLES.shop)
	ui.divider(136)
	ui.divider(180)
	ui.divider(823)
	ui.divider(960)
	for i in range(commands.rows.size()):
		var y := 92 + i * 48
		if index == i:
			ui.cursor(Rect2(0, y, 126, 40), "trade", false)
		var icon: String = ["物品-1日圆硬币", "物品-包裹", "物品-钥匙1"][mini(i, 2)]
		tab(y, 127, i == index, icon, commands.rows[i])
	ui.text(193, 92, commands.rows[clampi(index, 0, commands.rows.size() - 1)] if not commands.rows.is_empty() else "", 19, UI.INK, 492, HORIZONTAL_ALIGNMENT_LEFT, true)
	symbol("物品-包裹", 737, 17, 72, 0.22)
	symbol("物品-1日圆硬币", 1000, 66, 22, 1, UI.KEY)
	ui.text(1032, 85, int(data.gold), 20, UI.INK, 201, UI.RIGHT)
	if trading:
		ui.heading(180, 99, 643, "名称")
		ui.text(558, 115, "持有数", 15, UI.MUTED, 98, UI.RIGHT)
		ui.text(666, 115, "价格", 15, UI.MUTED, 134, UI.RIGHT)
		rows(data.list, 180, 823, "shop", quantity == null and data.list.active)
	if item is Dictionary:
		artwork(named("Icons", str(item.get("icon", ""))), Rect2(981, 116, 20, 20))
		ui.text(1008, 133, item.name, 18, UI.INK, 252)
		ui.text(1008, 157, "持有数  %d" % int(item.count), 15, UI.MUTED)
		for i in range(data.comparison.size()):
			var change: Dictionary = data.comparison[i]
			var y := 205 + i * 114
			ui.rule(977, y - 27, 292)
			ui.text(990, y, change.actor, 17, UI.INK, 265, HORIZONTAL_ALIGNMENT_LEFT, true)
			ui.text(990, y + 27, "装备中　" + str(change.equipped.name), 17, UI.MUTED, 268)
			var delta: Variant = change.get("delta")
			if delta == null:
				ui.text(990, y + 54, "不可装备", 17, UI.DISABLED)
			else:
				ui.text(990, y + 54, "综合变化", 17)
				ui.text(1110, y + 54, "%+d" % int(delta), 20, UI.UP if int(delta) > 0 else UI.MUTED, 122, UI.RIGHT)
	if quantity is Dictionary:
		ui.window(Rect2(402, 268, 476, 184))
		ui.text(428, 312, "交易数量", 21, UI.INK, 251, HORIZONTAL_ALIGNMENT_LEFT, true)
		ui.cursor(Rect2(402, 334, 476, 28), "quantity")
		ui.text(429, 355, "‹   %d / %d   ›" % [int(quantity.number), int(quantity.max)], 20, UI.INK, 420, UI.CENTER)
		ui.text(429, 412, "合计    %d G" % (int(quantity.number) * int(quantity.price)), 20, UI.INK, 420, UI.RIGHT)
	ui.footer("请选择数量" if quantity is Dictionary else (str(data.help) if data.get("help") else "请选择交易方式"))


func draw_viewer(viewer: Dictionary) -> void:
	var layout := str(viewer.get("layout", ""))
	var images: Array = viewer.get("images", [])
	if layout == "Window_Cg" or layout == "<null>" or layout.is_empty():
		draw_rect(Rect2(Vector2.ZERO, DESIGN), UI.DARK)
		for ref in images:
			art_ref(ref, Rect2(60, 15, 1160, 652))
		return
	glass.set_shader_parameter("panel_right", 1280.0)
	var cards := layout != "Window_Cgbook"
	ui.header("卡片图鉴" if cards else "CG 图鉴")
	ui.text(958, 37, "第 %d 页" % int(viewer.page), 18, UI.INK, 291, UI.RIGHT)
	var thumbs: Array = viewer.thumbnails
	var columns := 4 if cards else 3
	var rows_count := maxi(3, ceili(float(thumbs.size()) / columns))
	var cell := Vector2(1152.0 / columns, 569.0 / rows_count)
	for i in thumbs.size():
		var rect := Rect2(Vector2(64, 76) + Vector2(i % columns, floori(float(i) / columns)) * cell, cell)
		if viewer.get("index") != null and i == int(viewer.index):
			ui.cursor(rect, "gallery")
		art_ref(thumbs[i], rect.grow(-9))
		if cards:
			var count: Variant = thumbs[i].get("count")
			var base := rect.end - Vector2(76, 37)
			draw_rect(Rect2(base, Vector2(64, 26)), Color(0, 0, 0, 0.7))
			ui.text(base.x, base.y + 20, "×%d" % int(count) if count != null else "—", 17, UI.INK, 64, UI.CENTER)
	if layout == "Window_Card":
		draw_rect(Rect2(Vector2.ZERO, DESIGN), Color(0, 0, 0, 0.65))
		ui.window(Rect2(399, 98, 482, 523))
		for ref in images:
			art_ref(ref, Rect2(420, 118, 440, 484))
	ui.footer("", [["B" if ui.pad else "Esc", "返回"]])
