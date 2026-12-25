extends Control

signal travel_requested(map_id: int)
signal debug_changed(key: String, enabled: bool, req_seq: int)
signal close_requested

const UI = preload("res://hd2d_ui.gd")
const SEARCH := Rect2(28, 68, 660, 40)
const ROW_HEIGHT := 28
const LANDMARK_BUTTONS := 10

var ui: UI
var actions: Array[Rect2] = []
var hover_point := Vector2.INF
var search := LineEdit.new()
var maps: Array = []
var by_id: Dictionary = {}
var landmarks: Dictionary = {}
var landmark_ids: Array = []
var page_size := 18
var table := Rect2(24, 144, 696, page_size * ROW_HEIGHT)
var results: Array = []
var selected := 0
var first := 0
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
var unfocused := false


func setup(face: Font, catalog: Array, preview: bool, pack_landmarks: Dictionary) -> void:
	ui = UI.new(self, face)
	offline = preview
	maps = catalog
	for entry: Dictionary in maps:
		by_id[int(entry["map_id"])] = entry
	for id in pack_landmarks:
		landmarks[int(id)] = pack_landmarks[id]
	landmark_ids = landmarks.keys()
	landmark_ids.sort()
	# Search still covers every landmark outside the shortcut column.
	landmark_ids = landmark_ids.slice(0, LANDMARK_BUTTONS)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size = UI.DESIGN
	search.position = SEARCH.position
	search.size = SEARCH.size
	search.placeholder_text = "搜索地图名称、首字母或编号"
	search.clear_button_enabled = true
	search.set_oversampling_with_scale(CanvasItem.OVERSAMPLING_WITH_SCALE_ENABLED)
	search.add_theme_font_override("font", ui.body)
	search.add_theme_font_size_override("font_size", 19)
	search.add_theme_color_override("font_color", UI.INK)
	search.add_theme_color_override("font_placeholder_color", UI.MUTED)
	search.add_theme_color_override("caret_color", UI.INK)
	search.add_theme_color_override("selection_color", UI.BLUE)
	var entry_style := StyleBoxFlat.new()
	entry_style.bg_color = Color(0, 0, 0, 0.45)
	entry_style.content_margin_left = 12
	entry_style.content_margin_right = 12
	search.add_theme_stylebox_override("normal", entry_style)
	search.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	add_child(search)
	search.text_changed.connect(filter_maps)
	get_window().focus_exited.connect(set_window_focus.bind(false))
	get_window().focus_entered.connect(set_window_focus.bind(true))
	get_viewport().size_changed.connect(fit_window)
	fit_window()
	hide()


func fit_window() -> void:
	var window := get_viewport_rect().size
	var fit := minf(window.x / UI.DESIGN.x, window.y / UI.DESIGN.y)
	scale = Vector2.ONE * fit
	position = (window - UI.DESIGN * fit) * 0.5
	queue_redraw()


func _input(event: InputEvent) -> void:
	# Capture the device used to open F6, even when the panel was hidden.
	ui.observe(event)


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
	reset_stick()
	ui.cursors.clear()
	hover_point = Vector2.INF
	hide()


func reset_stick() -> void:
	stick_direction = 0
	repeat_at = 0


func set_window_focus(focused: bool) -> void:
	unfocused = not focused
	# A release while another window is focused may never reach this panel.
	reset_stick()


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
	return Rect2(960, 176 + index * 36, 320, 36)


# Return false for native text editing and search field mouse interaction.
func route(event: InputEvent) -> bool:
	ui.observe(event)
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
		if not unfocused and event.axis == JOY_AXIS_LEFT_Y:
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
			hover_point = point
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
					elif point.y >= 668:
						for i in actions.size():
							if actions[i].has_point(point):
								match i:
									0: toggle_debug("noclip")
									1: toggle_debug("free_roam")
									2: travel_selected()
									3: close_requested.emit()
								break
					else:
						for index in range(landmark_ids.size()):
							if landmark_rect(index).has_point(point):
								travel(landmark_ids[index])
								break
		return true
	return true


func _process(_delta: float) -> void:
	if not visible:
		return
	if stick_direction != 0 and Time.get_ticks_msec() >= repeat_at:
		select_row(selected + stick_direction)
		repeat_at = Time.get_ticks_msec() + 115
	queue_redraw()


func _draw() -> void:
	if ui == null or not visible:
		return
	# This Control is scaled together with the native search field.
	ui.set_resolution()
	ui.header("地图传送")
	ui.divider(720)
	ui.divider(960)
	ui.rule(SEARCH.position.x, SEARCH.end.y, SEARCH.size.x)
	ui.heading(24, 121, 696, "编号", "%d 张地图" % results.size())
	ui.text(112, 137, "地图名称", 15, UI.MUTED)
	ui.text(398, 137, "图集", 15, UI.MUTED)
	for index in range(first, mini(first + page_size, results.size())):
		var row: Dictionary = results[index]
		var y := table.position.y + (index - first) * ROW_HEIGHT
		var rect := Rect2(table.position.x, y, table.size.x, ROW_HEIGHT)
		if index == selected:
			ui.cursor(rect, "map")
		elif rect.has_point(hover_point):
			ui.fade(rect, Color(1, 1, 1, 0.15))
		ui.text(40, y + 21, "%03d" % int(row.map_id), 18, UI.MUTED)
		ui.text(112, y + 21, row.name, 20, UI.INK, 274)
		ui.text(398, y + 21, "%03d  %s" % [int(row.tileset_id), row.tileset_name], 17, UI.MUTED, 246)
		if row.get("classic_only", false):
			ui.text(655, y + 21, "2D", 16, UI.INK)
	ui.scroll(Rect2(714, table.position.y, 2, table.size.y), first, page_size, results.size())
	if results.is_empty():
		ui.text(40, 176, "没有符合条件的地图", 19, UI.MUTED)
	var entry: Dictionary = by_id.get(current, {})
	var where := "标题画面" if current <= 0 else "%03d   %s" % [current, entry.get("name", "")]
	ui.text(985, 67, "当前位置", 16, UI.MUTED)
	ui.text(985, 102, where, 19, UI.INK, 270, HORIZONTAL_ALIGNMENT_LEFT, true)
	if not landmark_ids.is_empty():
		ui.heading(960, 145, 320, "常用地点")
	for index in landmark_ids.size():
		var id: int = landmark_ids[index]
		var r := landmark_rect(index)
		if r.has_point(hover_point):
			ui.fade(r, Color(1, 1, 1, 0.15))
		ui.text(985, r.position.y + 24, "%03d" % id, 16, UI.MUTED)
		ui.text(1043, r.position.y + 24, landmarks[id], 19, UI.INK if by_id.has(id) else UI.DISABLED,
			216, HORIZONTAL_ALIGNMENT_LEFT, id == current)
		ui.rule(978, r.end.y, 297, Color(UI.LINE, 0.45))
	var hint := "方向键选择地图，左右翻页" if ui.pad else "输入关键词搜索，双击地图前往"
	actions = ui.footer(message if not message.is_empty() else hint, [
		["X" if ui.pad else "Tab", "穿墙　" + ("开" if debug_enabled("noclip") else "关")],
		["Y" if ui.pad else "Ctrl+R", "漫游　" + ("开" if debug_enabled("free_roam") else "关")],
		["A" if ui.pad else "Enter", "前往"], ["B" if ui.pad else "Esc", "关闭"]])
