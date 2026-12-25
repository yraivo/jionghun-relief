extends Node

const CLASSIC := "step3_01_classic_fallback.png"
const FUKI := "step3_02_map002_live_fuki.png"
const TRANSFER := "step3_03_map003_live_transfer_7_20.png"
const TOGGLE := "step3_04_map003_f3_classic_toggle.png"
const TOAST := "step3b_item_toast.png"
const MENU := "step3b_hd_menu_backdrop.png"
const MENU_MAIN := "menu_01_main.png"
const MENU_ITEMS := "menu_02_item.png"
const MENU_EQUIP := "menu_03_equip.png"
const MENU_STATUS := "menu_04_status.png"
const MENU_TASKS := "menu_05_task.png"
const MENU_SAVE := "menu_06_save.png"
const MENU_PORTRAIT := "dialogue_no_flash_portrait.png"
const MENU_SPEED := "turbo_175x_badge.png"
const QOL_SPEED := "speed_125x_badge.png"
const QOL_TIME := "time_dusk_badge.png"
const QOL_CURTAIN := "map_transition_black_curtain.png"
const FOREST := "map_004_forest_south.png"
const WALK_DIRECTIONS := [Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP]
const WALK_KEYS := [KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_UP]
const WALK_BITS := [1, 2, 4, 8]

enum ControlsCheck { INACTIVE, HD, DUSK, NIGHT, DAY, MENU, ITEM_MENU, TASK_MENU, RETURN,
	WALK_DOWN, WALK_UP, CADENCE, APPROACH_LOOT, FACE_LOOT, PICKUP, SECOND_LOOT, SECOND_PICKUP,
	LEAVE_PICKUP, NORTH_EXIT, FOREST_PATH }

enum MenuCheck { INACTIVE, OPEN, MAIN, ITEMS, CG_BOOK, CG_IMAGE, CG_CLOSE, SKILLS, EQUIP, STATUS, TASKS, SAVE, SAVED,
	TITLE, LOAD, LOADED, SPEED, SPRINT, RESTORE, DUSK, NIGHT, DAY, SPEED_CYCLE }
const SPEED_FPS := [40, 50, 60, 70, 80, 90, 100, 40]
var menu_check := MenuCheck.INACTIVE
var verify_menu := false
var inspected_seq := -1
var pressed_at := 0
var dialogue_reads := -1
var dialogue_frames := 0
var dialogue_fade_frames := 0
var dialogue_messages := {}
var menu_reads := -1
var menu_packets := 0
var equip_tried := -1
var load_epoch := -1
var saved_signature: Dictionary = {}
var intro_speed := false

var scene: Node3D
var directory: String
var qol_directory: String
var curtain_capture_started := false
var map_trace: Array[int] = []
var map_video: Dictionary = {}
var classic_texture_frames := 0
var opaque_curtain_frames: Dictionary = {}
var speed_cycle_index := 2
var captures: Dictionary = {}
var observed_messages: Dictionary = {}
var opening_pictures: Dictionary = {}
var title_confirmed := false
var menu_input_seq := -30
var last_confirmed := -1
var map002_epoch := -1
var landing: Dictionary = {}
var busy := false
var controls_check := ControlsCheck.INACTIVE
var checks: Dictionary = {}
var movement_samples := 0
var cadence_start := 0
var cadence_seq := 0
var cadence_frames := 0
var last_progress := ""
var key_seq := -1
var next_cell := Vector2i(-1, -1)
var step_retried := false
var blocked_steps: Dictionary = {}
var loot_start := 0
var first_toast := 0
var pickup_packets := {}
var exit_landing: Dictionary = {}
var task_confirmed := false
var transfer_used_classic := false


func setup(main: Node3D, output: String, hd_menu: bool = false) -> void:
	scene = main
	directory = output
	verify_menu = hd_menu
	process_priority = 10
	if verify_menu:
		qol_directory = output.get_base_dir().path_join("qol_verify")
		for filename in [QOL_SPEED, QOL_TIME, QOL_CURTAIN]:
			if scene.linked_output(output.get_base_dir(), qol_directory.path_join(filename)):
				stop("Q1 capture path is redirected.")
				return
		if DirAccess.make_dir_recursive_absolute(qol_directory) != OK:
			stop("Could not create " + qol_directory)


func tap(code: Key) -> void:
	pressed_at = Time.get_ticks_msec()
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = code
		event.keycode = code
		event.pressed = pressed
		Input.parse_input_event(event)


func joy_button(button: JoyButton) -> void:
	pressed_at = Time.get_ticks_msec()
	for pressed in [true, false]:
		var event := InputEventJoypadButton.new()
		event.device = 0
		event.button_index = button
		event.pressed = pressed
		Input.parse_input_event(event)


func right_trigger(value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.device = 0
	event.axis = JOY_AXIS_TRIGGER_RIGHT
	event.axis_value = value
	Input.parse_input_event(event)


func observe_packet(snapshot: Dictionary) -> void:
	# The overlay can acknowledge a toast before this frame's final packet.
	if controls_check in [ControlsCheck.PICKUP, ControlsCheck.SECOND_PICKUP]:
		for item in snapshot.get("toasts", []):
			var item_id := int(item["id"])
			if not pickup_packets.has(item_id):
				pickup_packets[item_id] = {"item": item, "seq": int(snapshot["seq"])}
	if not verify_menu:
		return
	if snapshot.get("kind") != "state":
		if not map_trace.is_empty() and snapshot["scene"] == "Scene_Map" and not snapshot["frames"].is_empty():
			stop("A freeze/transition framebuffer arrived during HD traversal.")
		return
	if snapshot.get("scene") == "Scene_Map" and int(snapshot["map_id"]) in [2, 3, 4]:
		var id := int(snapshot["map_id"])
		if map_trace.is_empty() or map_trace.back() != id:
			map_trace.append(id)
		if not snapshot["frames"].is_empty():
			stop("A Scene_Map state carried framebuffer pixels during HD traversal.")
	map_video = snapshot.get("map_video", {})
	for id in ["2", "3", "4"]:
		if int(map_video.get(id, {}).get("captures", 0)) != 0:
			stop("Graphics.snap_to_bitmap ran on HD Map " + id)
	var reads := int(snapshot.get("framebuffer_reads", -1))
	var menu: Variant = snapshot.get("menu")
	if menu is Dictionary:
		if snapshot.get("classic") != null or not snapshot["frames"].is_empty() or not snapshot.get("windows", []).is_empty():
			stop("The native menu sent framebuffer pixels.")
		if menu_reads >= 0 and reads != menu_reads:
			stop("A framebuffer read occurred while staying in native menus.")
		menu_reads = reads
		menu_packets += 1
	else:
		menu_reads = -1
	var message: Variant = snapshot.get("message")
	if int(snapshot.get("map_id", 0)) != 2:
		if dialogue_reads >= 0:
			checks["dialogue"] = {"framebuffer_reads": 0, "observed_frames": dialogue_frames,
				"fade_frames": dialogue_fade_frames, "message_count": dialogue_messages.size()}
		dialogue_reads = -1
		return
	if dialogue_reads < 0:
		if message is Dictionary and snapshot.get("classic") == null:
			dialogue_reads = reads
		else:
			return
	if not snapshot["frames"].is_empty() or not snapshot.get("windows", []).is_empty() or reads != dialogue_reads:
		stop("A classic or window-rectangle capture interrupted the Map 002 HD dialogue sequence.")
	dialogue_frames += 1
	if message is Dictionary:
		dialogue_messages[int(message["id"])] = true
		if message.get("fading", false):
			dialogue_fade_frames += 1


func observe_view() -> void:
	if not verify_menu or map_trace.is_empty() or scene.live.get("scene") != "Scene_Map":
		return
	if scene.overlay.classic_frame.is_visible_in_tree() and scene.overlay.classic_frame.texture != null:
		classic_texture_frames += 1
		stop("Godot displayed a classic texture during HD traversal.")
	var curtain: ColorRect = scene.overlay.black_curtain
	if not curtain.is_visible_in_tree() or curtain.color.a != 1.0:
		return
	var id := int(scene.live["map_id"])
	opaque_curtain_frames[id] = int(opaque_curtain_frames.get(id, 0)) + 1
	if not curtain_capture_started and id == 3:
		curtain_capture_started = true
		var evidence := {"map_id": 3, "seq": scene.live["seq"], "from_map": 2}
		if await scene.save_frame(QOL_CURTAIN, 1, qol_directory):
			var image := Image.load_from_file(qol_directory.path_join(QOL_CURTAIN))
			image.convert(Image.FORMAT_RGB8)
			var pixels := image.get_data()
			if pixels.count(0) != pixels.size():
				stop("The transfer screenshot contains non-black pixels.")
				return
			captures[QOL_CURTAIN] = evidence


func _process(_delta: float) -> void:
	if busy or scene.live.is_empty():
		return
	var snapshot: Dictionary = scene.live
	var id := int(snapshot["map_id"])
	var seq := int(snapshot["seq"])
	var message: Variant = snapshot.get("message")
	var progress := "%s map=%d epoch=%d view=%s" % [snapshot["scene"], id, snapshot["epoch"], scene.live_view_reason]
	if last_progress != progress:
		last_progress = progress
		print("Opening verification ", progress)
	if menu_check != MenuCheck.INACTIVE:
		await check_menu(snapshot)
		return
	if controls_check != ControlsCheck.INACTIVE:
		check_controls(snapshot)
		return
	if snapshot["scene"] == "Scene_Title":
		var title: Dictionary = snapshot["title"]
		if title_confirmed or not title["ready"] or scene.classic_frame_seq < 0:
			return
		if not verify_menu and not captures.has(CLASSIC):
			await capture(CLASSIC, {"scene": snapshot["scene"], "seq": seq, "reason": scene.live_view_reason})
			return
		if seq - menu_input_seq < 16 or scene.classic_frame_seq != seq:
			return
		var title_index := int(title.get("index", -1))
		if title_index == 1 or title_index == 2:
			menu_input_seq = seq
			tap(KEY_UP if title_index == 1 else KEY_DOWN)
		elif title_index == 0:
			title_confirmed = true
			tap(KEY_ENTER)
		return
	if snapshot["scene"] != "Scene_Map":
		return
	if verify_menu and id == 1 and not intro_speed:
		intro_speed = true
		scene.bridge.send("speed", {"scale": 2.5})
	if id == 2:
		if verify_menu and intro_speed:
			intro_speed = false
			scene.bridge.send("speed", {"scale": 1.0})
		map002_epoch = int(snapshot["epoch"])
		for picture in snapshot["pictures"]:
			var number := int(picture["number"])
			if scene.overlay.picture_sprites.has(number):
				var sprite: Sprite2D = scene.overlay.picture_sprites[number]
				if sprite.texture != null and sprite.modulate.a > 0.0:
					opening_pictures[picture["name"]] = number
	if id == 3:
		if scene.live_view_reason == "loading":
			return
		await verify_landing(snapshot)
		return
	if not message is Dictionary or not message["ready"] or last_confirmed == int(message["id"]):
		return
	var message_id := int(message["id"])
	observed_messages[message_id] = id
	if verify_menu and id == 2 and not captures.has(MENU_PORTRAIT) and message.get("portrait") is Dictionary \
			and scene.overlay.portrait_frame.visible and scene.live_view_reason.is_empty():
		await capture(MENU_PORTRAIT, {"map_id": id, "seq": seq, "portrait": message["portrait"],
			"message_id": message_id, "event_id": message.get("event_id")}, 5)
		return
	if not verify_menu and id == 2 and not captures.has(FUKI) and message.get("target") is Dictionary and scene.live_view_reason.is_empty():
		var anchor: Vector2 = scene.overlay.anchor_on_screen
		if anchor.is_finite() and scene.overlay.tail.visible and not str(message["text"]).is_empty():
			var actor: Node3D = scene.live_actors.speaker(message["target"])
			var projected: Vector2 = scene.camera.unproject_position(actor.head())
			if projected.distance_to(anchor) > 0.5 or scene.overlay.tail_border.polygon[1].distance_to(anchor) > 0.5:
				stop("FUKI tail disagrees with the projected actor head.")
				return
			await capture(FUKI, {"map_id": id, "seq": seq, "epoch": map002_epoch, "target": message["target"],
				"event_id": message.get("event_id"), "page_index": message.get("page_index"),
				"speaker": message["speaker"], "anchor_pixels": [projected.x, projected.y]})
			return
	last_confirmed = message_id
	tap(KEY_ENTER)


func verify_landing(snapshot: Dictionary) -> void:
	var player: Dictionary = snapshot["player"]
	var audio: Dictionary = snapshot["audio"]
	var transfer: Variant = snapshot.get("transfer")
	if transfer == null or int(transfer.get("from_map", 0)) != 2 or int(transfer["to_map"]) != 3:
		stop("Map 003 was reached without the expected Map 002 transfer.")
		return
	if int(transfer["event_id"]) != 1 or int(transfer["page_index"]) != 1 or int(transfer["command_index"]) != 140:
		stop("Unexpected opening transfer command: " + JSON.stringify(transfer))
		return
	if Vector2i(player["x"], player["y"]) != Vector2i(7, 20) or Vector2(player["grid_x"], player["grid_y"]) != Vector2(7, 20):
		stop("RGSS player missed the landing at (7, 20).")
		return
	if audio.get("owner") != "mkxp-z" or audio.get("bgm", {}).get("name") != "木屋外":
		stop("Unexpected audio state: " + JSON.stringify(audio))
		return
	if scene.map_id != 3 or scene.live_epoch != int(snapshot["epoch"]) or scene.live_epoch <= map002_epoch:
		stop("Godot did not apply the Map 003 epoch.")
		return
	if scene.live_actors.player.position.x != 7.5 or scene.live_actors.player.position.z != 20.5:
		stop("Godot interpolated across the transfer.")
		return
	var actors: Dictionary = scene.live_actors.events
	if snapshot["events"].size() != 39 or actors.size() != 39:
		stop("Expected 39 events from RGSS and in Godot.")
		return
	var pages := {}
	var visible_count := 0
	for event in snapshot["events"]:
		var event_id := int(event["id"])
		if not actors.has(event_id) or actors[event_id].state != event:
			stop("Godot event state disagrees with RGSS for event " + str(event_id))
			return
		pages[str(event_id)] = event["page_index"]
		if actors[event_id].figure.visible:
			visible_count += 1
	if not captures.has(TRANSFER):
		if not scene.live_view_reason.is_empty():
			return
		if verify_menu:
			if pass_opening_menu(snapshot):
				controls_check = ControlsCheck.APPROACH_LOOT
			return
		if not captures.has(FUKI) or opening_pictures.is_empty():
			stop("The Map 002 FUKI or picture performance was not observed.")
			return
		if landing.is_empty():
			landing = {"seq": snapshot["seq"], "epoch": snapshot["epoch"], "position": [7, 20]}
		# Map 003's own autorun turns the player on the spot before unlocking the menu.
		# Let it finish before taking the matching HD and classic comparison frames.
		var message: Variant = snapshot.get("message")
		if message is Dictionary:
			if message["ready"] and last_confirmed != int(message["id"]):
				last_confirmed = int(message["id"])
				observed_messages[last_confirmed] = 3
				tap(KEY_ENTER)
			return
		if not snapshot["interpreter"].is_empty():
			return
		await capture(TRANSFER, {"map_id": 3, "seq": snapshot["seq"], "epoch": snapshot["epoch"],
			"position": [7, 20], "event_count": actors.size(), "visible_events": visible_count,
			"event_pages": pages, "audio": audio, "transfer": transfer, "initial_landing": landing}, 24)
		tap(KEY_F3)
	elif not captures.has(TOGGLE):
		if scene.live_view_reason == "manual" and scene.classic_frame_seq == int(snapshot["seq"]):
			var frame: Texture2D = scene.overlay.classic_texture
			if frame.get_size() != Vector2(640, 480) or scene.overlay.classic_frame.size != Vector2(960, 720):
				stop("Classic mode did not scale the 640×480 image to 960×720.")
				return
			await capture(TOGGLE, {"map_id": 3, "seq": snapshot["seq"], "epoch": snapshot["epoch"],
				"position": [7, 20], "reason": scene.live_view_reason, "source_size": [640, 480],
				"frame_seq": scene.classic_frame_seq})
			controls_check = ControlsCheck.HD
			tap(KEY_F3)


func check_controls(snapshot: Dictionary) -> void:
	var in_hd: bool = snapshot["scene"] == "Scene_Map" and scene.live_view_reason.is_empty()
	var grid_y := float(snapshot.get("player", {}).get("grid_y", -1))
	match controls_check:
		ControlsCheck.HD:
			if not in_hd:
				return
			checks["returned_to_hd2d"] = true
			controls_check = ControlsCheck.DUSK
			tap(KEY_N)
		ControlsCheck.DUSK:
			if scene.time_state == 1 and scene.daylight.state == 1:
				controls_check = ControlsCheck.NIGHT
				tap(KEY_TAB)
		ControlsCheck.NIGHT:
			if scene.time_state == 2 and scene.daylight.state == 2:
				controls_check = ControlsCheck.DAY
				tap(KEY_N)
		ControlsCheck.DAY:
			if scene.time_state != 0 or scene.daylight.state != 0:
				return
			checks["daylight_keys"] = true
			controls_check = ControlsCheck.MENU
			tap(KEY_ESCAPE)
		ControlsCheck.MENU:
			if menu_over_world(snapshot, "Scene_Menu") and scene.menu_blend > 0.8:
				checks["native_menu_backdrop"] = true
				await capture(MENU, {"scene": snapshot["scene"], "map_id": scene.map_id,
					"frame_size": [960, 720], "dof": scene.lens.dof_blur_amount})
				controls_check = ControlsCheck.ITEM_MENU
				tap(KEY_ENTER)
		ControlsCheck.ITEM_MENU:
			if menu_over_world(snapshot, "Scene_Item"):
				checks["item_menu_backdrop"] = true
				controls_check = ControlsCheck.TASK_MENU
				tap(KEY_ESCAPE)
		ControlsCheck.TASK_MENU:
			if menu_over_world(snapshot, "Scene_Menu"):
				if key_seq < 0:
					for index in range(4):
						tap(KEY_DOWN)
					key_seq = int(snapshot["seq"])
				elif int(snapshot["seq"]) - key_seq >= 12 and not task_confirmed:
					task_confirmed = true
					tap(KEY_ENTER)
			elif menu_over_world(snapshot, "Scene_Task"):
				checks["task_menu_backdrop"] = true
				controls_check = ControlsCheck.RETURN
				key_seq = int(snapshot["seq"])
				tap(KEY_ESCAPE)
		ControlsCheck.RETURN:
			if in_hd:
				controls_check = ControlsCheck.WALK_DOWN
				tap(KEY_DOWN)
			elif menu_over_world(snapshot, "Scene_Menu") and int(snapshot["seq"]) > key_seq:
				tap(KEY_ESCAPE)
				key_seq = int(snapshot["seq"]) + 2
		ControlsCheck.WALK_DOWN:
			if grid_y > 20.0 and grid_y < 21.0:
				movement_samples += 1
			if in_hd and grid_y == 21.0:
				controls_check = ControlsCheck.WALK_UP
				tap(KEY_UP)
		ControlsCheck.WALK_UP:
			if grid_y > 20.0 and grid_y < 21.0:
				movement_samples += 1
			if in_hd and grid_y == 20.0 and is_equal_approx(scene.live_actors.player.position.z, 20.5):
				if movement_samples == 0 or int(snapshot["fps"]) != 40:
					stop("Ordinary map movement did not deliver fractional 40 Hz position samples.")
					return
				checks["movement_round_trip"] = [[7, 20], [7, 21], [7, 20]]
				checks["fractional_movement_samples"] = movement_samples
				controls_check = ControlsCheck.CADENCE
				cadence_start = Time.get_ticks_usec()
				cadence_seq = int(snapshot["seq"])
		ControlsCheck.CADENCE:
			cadence_frames += 1
			var seconds := (Time.get_ticks_usec() - cadence_start) / 1000000.0
			if seconds >= 1.25:
				checks["rgss_ticks_per_second"] = (int(snapshot["seq"]) - cadence_seq) / seconds
				checks["godot_frames_per_second"] = cadence_frames / seconds
				checks["bgm_position"] = snapshot["audio"]["bgm"]["position"]
				controls_check = ControlsCheck.APPROACH_LOOT
		ControlsCheck.APPROACH_LOOT:
			if in_hd and walk_to(snapshot, Vector2i(9, 22)):
				controls_check = ControlsCheck.FACE_LOOT
		ControlsCheck.FACE_LOOT:
			if in_hd and walk_to(snapshot, Vector2i(9, 23)):
				if int(snapshot["player"]["direction"]) != 2:
					stop("The player did not face the southern pickup.")
					return
				begin_pickup(snapshot, ControlsCheck.PICKUP)
		ControlsCheck.PICKUP:
			var toast := pickup_toast(snapshot, 0)
			if not toast.is_empty():
				first_toast = int(toast["id"])
				checks["pickup_first_ticks"] = int(snapshot["seq"]) - loot_start
				controls_check = ControlsCheck.SECOND_LOOT
		ControlsCheck.SECOND_LOOT:
			if in_hd and walk_to(snapshot, Vector2i(10, 23)):
				if int(snapshot["seq"]) - loot_start > 33:
					stop("Movement immediately after the first pickup exceeded 33 RGSS ticks.")
					return
				begin_pickup(snapshot, ControlsCheck.SECOND_PICKUP)
		ControlsCheck.SECOND_PICKUP:
			var toast := pickup_toast(snapshot, first_toast)
			if not toast.is_empty():
				if verify_menu:
					controls_check = ControlsCheck.INACTIVE
					menu_check = MenuCheck.OPEN
					return
				await capture(TOAST, {"map_id": 3, "toast": toast, "first_id": first_toast,
					"second_pickup_ticks": int(snapshot["seq"]) - loot_start}, 42)
				controls_check = ControlsCheck.LEAVE_PICKUP
		ControlsCheck.LEAVE_PICKUP:
			if in_hd and walk_to(snapshot, Vector2i(10, 22)):
				controls_check = ControlsCheck.NORTH_EXIT
		ControlsCheck.NORTH_EXIT:
			transfer_used_classic = transfer_used_classic or scene.overlay.classic_frame.is_visible_in_tree()
			if int(snapshot["map_id"]) == 3 and in_hd:
				walk_to(snapshot, Vector2i(12, 0))
			elif in_hd and int(snapshot["map_id"]) == 4:
				var transfer: Dictionary = snapshot.get("transfer", {})
				if transfer.get("from_map") != 3 or transfer.get("to_map") != 4 or scene.map_id != 4:
					stop("The forest did not open from the native Map 003 northern exit.")
					return
				exit_landing = {"map_id": 4, "position": [snapshot["player"]["x"], snapshot["player"]["y"]],
					"epoch": snapshot["epoch"], "transfer": transfer, "classic_frame_used": transfer_used_classic}
				next_cell = Vector2i(-1, -1)
				blocked_steps.clear()
				controls_check = ControlsCheck.FOREST_PATH
		ControlsCheck.FOREST_PATH:
			if not in_hd or int(snapshot["map_id"]) != 4:
				return
			var message: Variant = snapshot.get("message")
			if message is Dictionary:
				if message["ready"] and int(message["id"]) != last_confirmed:
					last_confirmed = int(message["id"])
					observed_messages[last_confirmed] = 4
					tap(KEY_ENTER)
				return
			if walk_to(snapshot, Vector2i(9, 34)):
				var point: Vector3 = scene.live_actors.player.position
				var screen: Vector2 = scene.camera.unproject_position(point + Vector3.UP * 0.5)
				var in_view := scene.get_viewport().get_visible_rect().has_point(screen)
				if not in_view or (not verify_menu and screen.distance_to(Vector2(640, 360)) > 95.0):
					stop("The live camera lost the player on the forest path at %s." % screen)
					return
				checks["north_exit"] = exit_landing
				await capture(FOREST, {"map_id": 4, "grid_position": [9, 34], "player_screen": [screen.x, screen.y]}, 22)
				finish()


func pass_opening_menu(snapshot: Dictionary) -> bool:
	var message: Variant = snapshot.get("message")
	if message is Dictionary:
		if message["ready"] and last_confirmed != int(message["id"]):
			last_confirmed = int(message["id"])
			tap(KEY_ENTER)
		return false
	if not snapshot["interpreter"].is_empty():
		return false
	if not captures.has(MENU_PORTRAIT) or dialogue_messages.size() < 2 or dialogue_fade_frames == 0:
		stop("The opening did not exercise a portrait, consecutive dialogue lines and their fade.")
		return false
	return true


func go_to_command(menu: Dictionary, command: int) -> void:
	if menu.get("kind") != "main":
		return
	if menu.get("actor_index") != null:
		joy_button(JOY_BUTTON_A)
		return
	var index := int(menu["commands"]["index"])
	if index != command:
		tap(KEY_DOWN if index < command else KEY_UP)
	else:
		joy_button(JOY_BUTTON_A)


func check_menu(snapshot: Dictionary) -> void:
	var seq := int(snapshot["seq"])
	# Packets queue up while a screenshot is saved, so also give the last press time to show.
	if seq - inspected_seq < 5 or Time.get_ticks_msec() - pressed_at < 500:
		return
	inspected_seq = seq
	var menu: Dictionary = snapshot.get("menu", {})
	var kind := str(menu.get("kind", ""))
	var in_map: bool = snapshot["scene"] == "Scene_Map" and scene.live_view_reason.is_empty()
	match menu_check:
		MenuCheck.OPEN:
			if in_map and snapshot["interpreter"].is_empty() and snapshot.get("message") == null:
				menu_check = MenuCheck.MAIN
				joy_button(JOY_BUTTON_START)
		MenuCheck.MAIN:
			if kind == "main" and scene.menu_blend > 0.88:
				await capture(MENU_MAIN, {"seq": seq, "event": "joypad_start", "world": menu["backdrop"]})
				menu_check = MenuCheck.ITEMS
				joy_button(JOY_BUTTON_A)
		MenuCheck.ITEMS:
			if kind == "items":
				if menu["list"]["rows"].is_empty():
					stop("The item scene did not show the live inventory.")
					return
				await capture(MENU_ITEMS, {"seq": seq, "tabs": menu["tabs"]["rows"].size(), "items": menu["list"]["total"]})
				menu_check = MenuCheck.CG_BOOK
				joy_button(JOY_BUTTON_A)
		MenuCheck.CG_BOOK:
			var viewer: Variant = menu.get("viewer")
			if viewer is Dictionary and viewer["layout"] == "Window_Cgbook":
				menu_check = MenuCheck.CG_IMAGE
				joy_button(JOY_BUTTON_A)
			elif kind == "items" and menu["list"]["active"]:
				joy_button(JOY_BUTTON_A)
		MenuCheck.CG_IMAGE:
			var viewer: Variant = menu.get("viewer")
			if viewer is Dictionary and viewer["layout"] == "Window_Cg":
				if viewer["images"].is_empty() or scene.overlay.menu_ui.asset(viewer["images"][0]) == null:
					stop("The CG album could not load the original illustration.")
					return
				checks["native_cg"] = viewer["images"][0]
				menu_check = MenuCheck.CG_CLOSE
				joy_button(JOY_BUTTON_B)
		MenuCheck.CG_CLOSE:
			if kind == "main":
				menu_check = MenuCheck.SKILLS
			elif kind == "items":
				joy_button(JOY_BUTTON_B)
		MenuCheck.SKILLS:
			if kind == "skills":
				checks["skills_actor"] = menu["actor"]["id"]
				menu_check = MenuCheck.EQUIP
				joy_button(JOY_BUTTON_B)
			else:
				go_to_command(menu, 1)
		MenuCheck.EQUIP:
			if kind != "equip":
				go_to_command(menu, 2)
				return
			var has_difference := false
			for stat in menu["preview"]:
				var next: Variant = menu["preview"][stat]
				if next != null and int(next) != int(menu["actor"]["stats"][stat]):
					has_difference = true
			if has_difference:
				await capture(MENU_EQUIP, {"seq": seq, "stats": menu["actor"]["stats"], "preview": menu["preview"]})
				menu_check = MenuCheck.STATUS
				joy_button(JOY_BUTTON_B)
				return
			if menu["list"]["active"]:
				var list: Dictionary = menu["list"]
				if int(list["total"]) > 1 and int(list["index"]) < int(list["total"]) - 1:
					tap(KEY_DOWN)
				else:
					joy_button(JOY_BUTTON_B)
			elif equip_tried == int(menu["slot"]):
				if equip_tried >= 4:
					stop("No opening-game equipment candidate changed an attribute.")
					return
				tap(KEY_DOWN)
			else:
				equip_tried = int(menu["slot"])
				joy_button(JOY_BUTTON_A)
		MenuCheck.STATUS:
			if kind == "status":
				await capture(MENU_STATUS, {"seq": seq, "actor": menu["actor"]["id"], "portrait": menu.get("portrait")})
				menu_check = MenuCheck.TASKS
				joy_button(JOY_BUTTON_B)
			elif kind == "equip":
				joy_button(JOY_BUTTON_B)
			else:
				go_to_command(menu, 3)
		MenuCheck.TASKS:
			if kind == "tasks":
				await capture(MENU_TASKS, {"seq": seq, "tasks": menu["list"].size()})
				menu_check = MenuCheck.SAVE
				joy_button(JOY_BUTTON_B)
			else:
				go_to_command(menu, 4)
		MenuCheck.SAVE:
			if kind == "save":
				saved_signature = snapshot.get("save_signature", {}).duplicate(true)
				if saved_signature.is_empty():
					stop("Missing pre-save state.")
					return
				menu_check = MenuCheck.SAVED
				joy_button(JOY_BUTTON_A)
			else:
				go_to_command(menu, 5)
		MenuCheck.SAVED:
			if kind == "save":
				for slot in menu["files"]:
					if int(slot["index"]) == int(menu["index"]) and slot["exists"]:
						await capture(MENU_SAVE, {"seq": seq, "page_slots": menu["files"].size(), "saved_slot": slot})
						menu_check = MenuCheck.TITLE
						joy_button(JOY_BUTTON_B)
						return
			elif in_map:
				joy_button(JOY_BUTTON_START)
			else:
				go_to_command(menu, 5)
		MenuCheck.TITLE:
			if kind == "exit":
				if int(menu["commands"]["index"]) == 1:
					joy_button(JOY_BUTTON_A)
				else:
					tap(KEY_DOWN if int(menu["commands"]["index"]) == 0 else KEY_UP)
			elif snapshot["scene"] == "Scene_Title" and snapshot["title"]["ready"]:
				if int(snapshot["title"]["index"]) == 1:
					menu_check = MenuCheck.LOAD
					joy_button(JOY_BUTTON_A)
				else:
					tap(KEY_DOWN if int(snapshot["title"]["index"]) == 0 else KEY_UP)
			else:
				go_to_command(menu, 6)
		MenuCheck.LOAD:
			if kind == "load":
				for slot in menu["files"]:
					if int(slot["index"]) == int(menu["index"]) and slot["exists"] and not slot["party"].is_empty() \
							and slot["party"][0].get("level") != null and not menu["backdrop"]:
						checks["title_load"] = {"seq": seq, "slot": slot, "backdrop": menu["backdrop"]}
				if not checks.has("title_load"):
					stop("Title load did not mirror the isolated save.")
					return
				load_epoch = int(snapshot["epoch"])
				menu_check = MenuCheck.LOADED
				joy_button(JOY_BUTTON_A)
		MenuCheck.LOADED:
			if in_map and int(snapshot["epoch"]) > load_epoch:
				var restored: Dictionary = snapshot.get("save_signature", {})
				if restored != saved_signature:
					stop("Reload changed party, position, inventory or switches: %s -> %s" % [saved_signature, restored])
					return
				checks["save_roundtrip"] = {"before": saved_signature, "after": restored}
				menu_check = MenuCheck.SPEED
				joy_button(JOY_BUTTON_RIGHT_STICK)
		MenuCheck.SPEED:
			if int(snapshot["fps"]) == 50 and scene.overlay.speed_badge.visible:
				if not scene.overlay.speed_text.text.ends_with("1.25×"):
					stop("R3 did not display the acknowledged 1.25× speed.")
					return
				await capture(QOL_SPEED, {"seq": seq, "fps": snapshot["fps"], "input": "R3"}, 5)
				menu_check = MenuCheck.SPRINT
				right_trigger(0.8)
		MenuCheck.SPRINT:
			if int(snapshot["fps"]) != 50:
				stop("RT changed gameplay speed.")
				return
			else:
				menu_check = MenuCheck.RESTORE
				right_trigger(0.0)
		MenuCheck.RESTORE:
			if int(snapshot["fps"]) == 50:
				checks["trigger_speed"] = [50, 50, 50]
				menu_check = MenuCheck.DUSK
				joy_button(JOY_BUTTON_LEFT_STICK)
		MenuCheck.DUSK:
			if scene.time_state == 1 and scene.daylight.state == 1 and scene.daylight.progress >= 1.0 \
					and scene.overlay.time_badge.visible:
				await capture(QOL_TIME, {"seq": seq, "state": "dusk", "input": "L3"}, 4)
				menu_check = MenuCheck.NIGHT
				tap(KEY_N)
		MenuCheck.NIGHT:
			if scene.time_state == 2 and scene.daylight.state == 2 and scene.overlay.time_text.text.ends_with("夜晚"):
				menu_check = MenuCheck.DAY
				tap(KEY_TAB)
		MenuCheck.DAY:
			if scene.time_state == 0 and scene.daylight.state == 0 and scene.overlay.time_text.text.ends_with("白昼"):
				checks["daylight_inputs"] = ["L3", "N", "Tab"]
				menu_check = MenuCheck.SPEED_CYCLE
				tap(KEY_F4)
		MenuCheck.SPEED_CYCLE:
			if int(snapshot["fps"]) != SPEED_FPS[speed_cycle_index]:
				return
			if speed_cycle_index == SPEED_FPS.size() - 1:
				checks["speed_cycle"] = SPEED_FPS
				checks["menu_packets_without_framebuffer"] = menu_packets
				menu_check = MenuCheck.INACTIVE
				controls_check = ControlsCheck.LEAVE_PICKUP
				return
			# Keep the launcher's existing menu capture milestone at its named speed.
			if int(snapshot["fps"]) == 70:
				await capture(MENU_SPEED, {"seq": seq, "fps": snapshot["fps"], "scale": snapshot["speed"]}, 5)
			speed_cycle_index += 1
			tap(KEY_BRACKETRIGHT)


func menu_over_world(snapshot: Dictionary, expected: String) -> bool:
	return snapshot["scene"] == expected and scene.live_view_reason == "menu" and scene.overlay.menu_visible \
		and scene.map_id == 3 and scene.overlay.menu_ui.visible and not scene.overlay.classic_frame.visible


func begin_pickup(snapshot: Dictionary, next: ControlsCheck) -> void:
	loot_start = int(snapshot["seq"])
	pickup_packets.clear()
	controls_check = next
	tap(KEY_ENTER)


func pickup_toast(snapshot: Dictionary, after: int) -> Dictionary:
	for packet: Dictionary in pickup_packets.values():
		var item: Dictionary = packet["item"]
		if int(item["id"]) > after and item["kind"] == "item" and int(item["amount"]) == 1 and not str(item["icon_name"]).is_empty():
			if int(packet["seq"]) - loot_start > 12:
				stop("The pickup notification missed its 12-tick deadline.")
				return {}
			return item
	if int(snapshot["seq"]) - loot_start > 45:
		stop("No item notification arrived from the original pickup event.")
	return {}


func walk_to(snapshot: Dictionary, target: Vector2i) -> bool:
	var player: Dictionary = snapshot["player"]
	var cell := Vector2i(player["x"], player["y"])
	if Vector2(player["grid_x"], player["grid_y"]) != Vector2(cell) or not snapshot["interpreter"].is_empty():
		return false
	if next_cell.x >= 0 and next_cell != cell:
		if int(snapshot["seq"]) - key_seq <= 21:
			return false
		var step_direction := WALK_DIRECTIONS.find(next_cell - cell)
		if not step_retried and step_direction >= 0:
			step_retried = true
			key_seq = int(snapshot["seq"])
			tap(WALK_KEYS[step_direction])
			return false
		blocked_steps[Vector3i(cell.x, cell.y, step_direction)] = true
	next_cell = Vector2i(-1, -1)
	step_retried = false
	if cell == target:
		return true
	var direction := next_walk_direction(snapshot, cell, target)
	if direction < 0:
		stop("No passable path from %s to %s." % [cell, target])
		return false
	next_cell = cell + WALK_DIRECTIONS[direction]
	key_seq = int(snapshot["seq"])
	tap(WALK_KEYS[direction])
	return false


func next_walk_direction(snapshot: Dictionary, start: Vector2i, target: Vector2i) -> int:
	var blocked := {}
	for event in snapshot["events"]:
		if not event["through"] and (not str(event["character_name"]).is_empty() or int(event["tile_id"]) >= 384):
			blocked[Vector2i(event["x"], event["y"])] = true
	var passability: Array = scene.map_data["cells"]["passage_mask"]
	var bounds := Rect2i(Vector2i.ZERO, scene.world.size)
	var queue: Array[Vector2i] = [start]
	var seen := {start: -1}
	var index := 0
	while index < queue.size():
		var cell := queue[index]
		index += 1
		for direction in range(WALK_DIRECTIONS.size()):
			var next: Vector2i = cell + WALK_DIRECTIONS[direction]
			if not bounds.has_point(next) or seen.has(next) or blocked.has(next) or blocked_steps.has(Vector3i(cell.x, cell.y, direction)):
				continue
			if (int(passability[cell.y][cell.x]) & WALK_BITS[direction]) or (int(passability[next.y][next.x]) & WALK_BITS[3 - direction]):
				continue
			var first := direction if cell == start else int(seen[cell])
			if next == target:
				return first
			seen[next] = first
			queue.append(next)
	return -1


func capture(filename: String, evidence: Dictionary, settle_frames: int = 8) -> void:
	busy = true
	var output := qol_directory if filename in [QOL_SPEED, QOL_TIME] else directory
	if await scene.save_frame(filename, settle_frames, output):
		if filename in [CLASSIC, TOGGLE]:
			var source: Image = scene.overlay.classic_texture.get_image()
			var viewport: Image = scene.get_viewport().get_texture().get_image()
			var origin := Vector2(scene.overlay.classic_frame.position)
			for y in range(3, source.get_height(), 17):
				for x in range(3, source.get_width(), 17):
					var sample := Vector2i(origin + (Vector2(x, y) + Vector2(0.5, 0.5)) * 1.5)
					var expected := source.get_pixel(x, y)
					var actual := viewport.get_pixelv(sample)
					var error := maxf(absf(actual.r - expected.r), maxf(absf(actual.g - expected.g), absf(actual.b - expected.b)))
					if error > 2.0 / 255.0:
						stop("Sharp-bilinear scaling changed a texel center at " + filename)
						return
			evidence["sharp_texel_centers"] = true
		if filename in [TRANSFER, TOGGLE]:
			var player: Dictionary = scene.live["player"]
			evidence["seq"] = int(scene.live["seq"])
			evidence["pose"] = [int(player["x"]), int(player["y"]), int(player["direction"]), int(player["pattern"])]
			if filename == TOGGLE and evidence["pose"] != captures[TRANSFER]["pose"]:
				stop("The RGSS player changed pose between the comparison frames.")
				return
			if filename == TOGGLE:
				evidence["frame_seq"] = scene.classic_frame_seq
		captures[filename] = evidence
		busy = false


func stop(message: String) -> void:
	busy = true
	push_error("Opening verification: " + message)
	get_tree().quit(1)


func finish() -> void:
	busy = true
	if verify_menu:
		if map_trace != [2, 3, 4] or classic_texture_frames != 0 or not opaque_curtain_frames.has_all([2, 3, 4]) \
				or not captures.has(QOL_CURTAIN) or not captures.has(QOL_SPEED) or not captures.has(QOL_TIME):
			stop("The Q1 traversal or its black curtain and badge evidence is incomplete.")
			return
		var captures_by_map := {}
		for id in ["2", "3", "4"]:
			if int(map_video.get(id, {}).get("frames", 0)) == 0 or int(map_video[id].get("captures", 0)) != 0:
				stop("Missing zero-capture bridge evidence for map " + id)
				return
			captures_by_map[id] = map_video[id].merged({"captures": 0})
		checks["black_curtain"] = {"maps": map_trace, "bridge": captures_by_map,
			"godot_classic_texture_frames": classic_texture_frames, "opaque_curtain_frames_by_map": opaque_curtain_frames}
	var path := directory.path_join("menu_verification.json" if verify_menu else "step3_verification.json")
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		stop("Could not write " + path)
		return
	var report := {"passed": true, "captures": captures, "map002_pictures": opening_pictures,
		"messages_advanced": observed_messages.size(), "controls": checks}
	file.store_string(JSON.stringify(report, "\t") + "\n")
	file.close()
	print("Opening verification passed.")
	get_tree().quit()
