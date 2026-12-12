extends Control

signal travel_requested(map_id: int)
signal debug_changed(key: String, enabled: bool, req_seq: int)
signal close_requested

const DESIGN := Vector2(1160, 640)
const SEARCH := Rect2(645, 34, 482, 48)
const TABLE_BOTTOM := 539.0
const ROW_HEIGHT := 36
const LANDMARK_COLUMNS := 5
const LANDMARK_BUTTONS := 10
const INK := Color("#f7e9d2")
const GOLD := Color("#e8bf81")
const MUTED := Color("#bda992")
const LINE := Color("#a27c524f")
const DARK := Color("#201711ed")
const TRAVEL := Rect2(33, 574, 254, 38)
const NOCLIP := Rect2(299, 574, 258, 38)
const ROAM := Rect2(569, 574, 323, 38)
const CLOSE := Rect2(904, 574, 223, 38)

var font: Font
var search := LineEdit.new()
var maps: Array = []
var by_id: Dictionary = {}
var landmarks: Dictionary = {}
var landmark_ids: Array = []
var table: Rect2
var page_size: int
var results: Array = []
var selected := 0
var first := 0
var hovered := -1
var current := 0
var offline := false
var states := {"noclip": false, "free_roam": false}
var intent := {}
var debug_seq := 0
var debug_ack := 0
var pending := {}
var message := ""
var stick_direction := 0
var repeat_at := 0


func setup(face: Font, catalog: Array, preview: bool, pack_landmarks: Dictionary) -> void:
	font = face
	offline = preview
	maps = catalog
	for entry: Dictionary in maps:
		by_id[int(entry["map_id"])] = entry
	for id in pack_landmarks:
		landmarks[int(id)] = pack_landmarks[id]
	landmark_ids = landmarks.keys()
	landmark_ids.sort()
	# The panel fits two rows of shortcuts. Search still covers every landmark.
	landmark_ids = landmark_ids.slice(0, LANDMARK_BUTTONS)
	var landmark_rows := ceili(landmark_ids.size() / float(LANDMARK_COLUMNS))
	var table_top := 143.0 if landmark_rows == 0 else 177.0 + landmark_rows * 37.0
	page_size = floori((TABLE_BOTTOM - table_top) / ROW_HEIGHT)
	table = Rect2(33, table_top, 1094, page_size * ROW_HEIGHT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size = DESIGN
	search.position = SEARCH.position
	search.size = SEARCH.size
	search.placeholder_text = "搜索地图"
	search.clear_button_enabled = true
	search.add_theme_font_override("font", font)
	search.add_theme_font_size_override("font_size", 19)
	search.add_theme_color_override("font_color", INK)
	search.add_theme_color_override("font_placeholder_color", MUTED)
	search.add_theme_color_override("caret_color", GOLD)
	search.add_theme_stylebox_override("normal", box(Color("#130f0bec"), LINE, 6))
	search.add_theme_stylebox_override("focus", box(Color.TRANSPARENT, Color("#bc905f"), 6))
	add_child(search)
	search.text_changed.connect(filter_maps)
	get_viewport().size_changed.connect(fit_window)
	fit_window()
	hide()


static func box(fill: Color, stroke: Color, radius: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = fill
	style.border_color = stroke
	style.set_border_width_all(1)
	style.set_corner_radius_all(radius)
	style.content_margin_left = 14
	style.content_margin_right = 12
	return style


func fit_window() -> void:
	var window := get_viewport_rect().size
	var fit := minf(window.x / 1280.0, window.y / 720.0)
	scale = Vector2.ONE * fit
	position = (window - DESIGN * fit) * 0.5


func open(map_id: int) -> void:
	current = map_id
	message = ""
	search.clear()
	filter_maps("")
	for index in range(results.size()):
		if int(results[index]["map_id"]) == current:
			select_row(index)
			break
	show()
	search.grab_focus()


func dismiss() -> void:
	search.release_focus()
	stick_direction = 0
	hide()


func sync_debug(values: Dictionary) -> void:
	var ack_seq := int(values.get("ack_seq", 0))
	if ack_seq < debug_ack:
		return
	debug_ack = ack_seq
	debug_seq = maxi(debug_seq, ack_seq)
	var changed := false
	for key: String in states:
		var server: Variant = values.get(key)
		if not server is bool:
			continue
		if pending.has(key) and ack_seq < pending[key]["seq"]:
			continue
		changed = changed or states[key] != server
		states[key] = server
		pending.erase(key)
	if changed and visible:
		queue_redraw()


func replay_debug() -> void:
	debug_ack = 0
	pending.clear()
	for key: String in intent:
		set_debug(key, intent[key])


func retry_debug() -> void:
	var now := Time.get_ticks_msec()
	for key: String in pending:
		var request: Dictionary = pending[key]
		if now >= int(request["deadline"]):
			request["deadline"] = now + 1000
			debug_changed.emit(key, intent[key], request["seq"])


func filter_maps(value: String) -> void:
	var query := value.strip_edges().to_lower()
	results = maps.filter(func(entry: Dictionary) -> bool:
		var id := int(entry["map_id"])
		if query.is_empty():
			return true
		if query.is_valid_int():
			return ("%03d" % id).begins_with(query) or str(id).begins_with(query)
		return (str(entry["name"]).to_lower().contains(query) or str(entry.get("initials", "")).contains(query)
			or str(landmarks.get(id, "")).contains(query))
	)
	if query.is_valid_int():
		var exact := results.find_custom(func(entry: Dictionary) -> bool: return int(entry["map_id"]) == int(query))
		if exact > 0:
			results.push_front(results.pop_at(exact))
	selected = 0
	first = 0
	hovered = -1
	message = ""
	queue_redraw()


func select_row(index: int) -> void:
	if results.is_empty():
		return
	selected = clampi(index, 0, results.size() - 1)
	first = clampi(first, maxi(0, selected - page_size + 1), selected)
	queue_redraw()


func travel(id: int) -> void:
	if not by_id.has(id):
		message = "此地图尚未导出"
		queue_redraw()
		return
	travel_requested.emit(id)


func travel_selected() -> void:
	if not results.is_empty():
		travel(int(results[selected]["map_id"]))


func toggle_debug(key: String) -> void:
	set_debug(key, not debug_enabled(key))


func set_debug(key: String, enabled: bool) -> void:
	var sequence := remember_debug(key, enabled)
	debug_changed.emit(key, enabled, sequence)


func request_unstick() -> int:
	return remember_debug("free_roam", true)


func debug_enabled(key: String) -> bool:
	return bool(intent.get(key, states[key]))


func remember_debug(key: String, enabled: bool) -> int:
	intent[key] = enabled
	debug_seq += 1
	if offline:
		states[key] = enabled
	else:
		pending[key] = {"seq": debug_seq, "deadline": Time.get_ticks_msec() + 1000}
	queue_redraw()
	return debug_seq


func landmark_rect(index: int) -> Rect2:
	return Rect2(33 + (index % LANDMARK_COLUMNS) * 221, 113 + floori(index / float(LANDMARK_COLUMNS)) * 37, 210, 31)


# Return false for native text editing and search field mouse interaction.
func route(event: InputEvent) -> bool:
	if event is InputEventKey:
		var key: int = event.physical_keycode if event.physical_keycode != KEY_NONE else event.keycode
		# The OS can lose its focused window between a key and its release.
		# Query composition on this editor only, including during focus changes.
		if key in [KEY_UP, KEY_DOWN, KEY_ENTER, KEY_KP_ENTER] and search.has_ime_text():
			return false
		if key in [KEY_UP, KEY_DOWN, KEY_PAGEUP, KEY_PAGEDOWN]:
			if event.pressed:
				var distance := page_size if key in [KEY_PAGEUP, KEY_PAGEDOWN] else 1
				select_row(selected + (-distance if key in [KEY_UP, KEY_PAGEUP] else distance))
			return true
		if key in [KEY_ESCAPE, KEY_ENTER, KEY_KP_ENTER, KEY_TAB] or (key == KEY_R and event.ctrl_pressed):
			if event.pressed and not event.echo:
				match key:
					KEY_ESCAPE: close_requested.emit()
					KEY_ENTER, KEY_KP_ENTER: travel_selected()
					KEY_TAB: toggle_debug("noclip")
					KEY_R: toggle_debug("free_roam")
			return true
		return false
	if event is InputEventJoypadButton:
		if event.pressed:
			match event.button_index:
				JOY_BUTTON_B: close_requested.emit()
				JOY_BUTTON_A: travel_selected()
				JOY_BUTTON_X: toggle_debug("noclip")
				JOY_BUTTON_Y: toggle_debug("free_roam")
				JOY_BUTTON_DPAD_UP: select_row(selected - 1)
				JOY_BUTTON_DPAD_DOWN: select_row(selected + 1)
				JOY_BUTTON_DPAD_LEFT: select_row(selected - page_size)
				JOY_BUTTON_DPAD_RIGHT: select_row(selected + page_size)
		return true
	if event is InputEventJoypadMotion:
		if event.axis == JOY_AXIS_LEFT_Y:
			var direction := int(signf(event.axis_value)) if absf(event.axis_value) > 0.45 else 0
			if direction != stick_direction:
				stick_direction = direction
				if direction != 0:
					select_row(selected + direction)
					repeat_at = Time.get_ticks_msec() + 325
		return true
	if event is InputEventMouse:
		var point: Vector2 = get_global_transform_with_canvas().affine_inverse() * event.position
		var row := first + floori((point.y - table.position.y) / ROW_HEIGHT) if table.has_point(point) else -1
		if event is InputEventMouseMotion:
			hovered = row
			queue_redraw()
		if SEARCH.has_point(point):
			return false
		if event is InputEventMouseButton and event.pressed:
			match event.button_index:
				MOUSE_BUTTON_WHEEL_UP: select_row(selected - 3)
				MOUSE_BUTTON_WHEEL_DOWN: select_row(selected + 3)
				MOUSE_BUTTON_LEFT:
					if row >= 0 and row < results.size():
						select_row(row)
						if event.double_click:
							travel_selected()
					elif TRAVEL.has_point(point):
						travel_selected()
					elif NOCLIP.has_point(point):
						toggle_debug("noclip")
					elif ROAM.has_point(point):
						toggle_debug("free_roam")
					elif CLOSE.has_point(point):
						close_requested.emit()
					else:
						for index in range(landmark_ids.size()):
							if landmark_rect(index).has_point(point):
								travel(landmark_ids[index])
								break
		return true
	return true


func _process(_delta: float) -> void:
	if visible and stick_direction != 0 and Time.get_ticks_msec() >= repeat_at:
		select_row(selected + stick_direction)
		repeat_at = Time.get_ticks_msec() + 115


func write(at: Vector2, value: String, px: int, color: Color = INK, width: float = -1.0) -> void:
	draw_string(font, at, value, HORIZONTAL_ALIGNMENT_LEFT, width, px, color)


func pill(rect: Rect2, value: String, active: bool = false) -> void:
	draw_style_box(box(Color("#6a4929") if active else Color("#35271be8"), Color("#bc905f") if active else LINE, 6), rect)
	draw_string(font, rect.position + Vector2(0, rect.size.y * 0.5 + 6), value, HORIZONTAL_ALIGNMENT_CENTER,
		rect.size.x, 16, INK if active else GOLD)


func _draw() -> void:
	if font == null:
		return
	var matte := box(DARK, Color("#ac865e"), 13)
	matte.shadow_color = Color("#080401b5")
	matte.shadow_size = 20
	draw_style_box(matte, Rect2(Vector2.ZERO, DESIGN))
	draw_line(Vector2(33, 96), Vector2(1127, 96), LINE)
	draw_line(Vector2(33, 551), Vector2(1127, 551), LINE)
	write(Vector2(33, 52), "地图", 35)
	var entry: Dictionary = by_id.get(current, {})
	var where := "标题画面" if current <= 0 else "%03d  %s" % [current, entry.get("name", "")]
	write(Vector2(222, 50), "当前  " + where, 18, GOLD, 410)
	for index in range(landmark_ids.size()):
		var id: int = landmark_ids[index]
		var rect := landmark_rect(index)
		if by_id.has(id):
			pill(rect, "%03d   %s" % [id, landmarks[id]], id == current)
		else:
			draw_style_box(box(Color("#292118"), LINE, 6), rect)
			write(rect.position + Vector2(13, 21), "%03d   %s" % [id, landmarks[id]], 15, Color("#8a7866"))
	var heading_y := table.position.y - 18.0
	write(Vector2(49, heading_y), "编号", 15, MUTED)
	write(Vector2(151, heading_y), "地图名称", 15, MUTED)
	write(Vector2(637, heading_y), "图集", 15, MUTED)
	write(Vector2(995, heading_y), "%d 张地图" % results.size(), 15, GOLD)
	for index in range(first, mini(first + page_size, results.size())):
		var row: Dictionary = results[index]
		var y := table.position.y + (index - first) * ROW_HEIGHT
		var rect := Rect2(table.position.x, y, table.size.x - 11, ROW_HEIGHT - 2)
		if index == selected or index == hovered:
			draw_style_box(box(Color("#5b4029") if index == selected else Color("#443021"), GOLD if index == selected else LINE, 5), rect)
			if index == selected:
				draw_rect(Rect2(rect.position + Vector2(0, 8), Vector2(3, 18)), GOLD)
		elif index % 2 == 0:
			draw_rect(rect, Color("#2b2119"))
		write(Vector2(49, y + 24), "%03d" % int(row["map_id"]), 17, GOLD)
		write(Vector2(151, y + 24), str(row["name"]), 19, INK, 455)
		write(Vector2(637, y + 23), "%03d  %s" % [int(row["tileset_id"]), row["tileset_name"]], 16, MUTED, 354)
		if row.get("classic_only", false):
			write(Vector2(1038, y + 23), "[2D]", 16, GOLD)
	if results.size() > page_size:
		var thumb := table.size.y * page_size / results.size()
		draw_rect(Rect2(1121, table.position.y, 3, table.size.y), LINE)
		draw_rect(Rect2(1121, table.position.y + table.size.y * first / results.size(), 3, thumb), GOLD)
	if results.is_empty() or not message.is_empty():
		write(Vector2(49, table.position.y + 33.0), message if not message.is_empty() else "没有符合条件的地图", 18, MUTED)
	pill(TRAVEL, "前往", true)
	var noclip := debug_enabled("noclip")
	var free_roam := debug_enabled("free_roam")
	pill(NOCLIP, "穿墙  " + ("开" if noclip else "关"), noclip)
	pill(ROAM, "漫游  " + ("开" if free_roam else "关"), free_roam)
	pill(CLOSE, "关闭")
