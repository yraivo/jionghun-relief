extends SceneTree
## uv run tests/demo_controls.py --resume
## Exercise real minimization, but send focus signals locally so the test
## never has to activate a window or lock the user's desktop.
class Resume extends "res://main.gd":
	func _ready() -> void:
		get_window().set_flag(Window.FLAG_NO_FOCUS, true)
		super._ready()

	func start_live(port: int, verify: bool, verify_menu: bool) -> void:
		# Keep the launcher's private saves and output directory. Use the
		# player's actual vsync, focus handling and background scheduling.
		capture_mode = false
		super.start_live(port, verify, verify_menu)

	func _input(event: InputEvent) -> void:
		if event.device == 177:
			super._input(event)

	func key(code: Key, pressed: bool) -> void:
		var event := InputEventKey.new()
		event.device = 177
		event.keycode = code
		event.physical_keycode = code
		event.pressed = pressed
		Input.parse_input_event(event)

	func verify_live_smoke(target: int) -> void:
		var check := WarpCheck.new()
		add_child(check)
		check.scene = self
		if not await check.wait_for(func() -> bool: return check.landed(target), "initial landing"):
			return
		var window := get_window()
		var origin := {"map_id": target, "x": int(live.player.x), "y": int(live.player.y)}
		window.focus_entered.emit()
		await save_frame("before.png", 12)
		for destination: int in [124, 125, target]:
			key(KEY_SHIFT, true)
			await get_tree().process_frame
			if not bridge.held.has("SHIFT"):
				fail("Synthetic input did not reach the focused game.")
				return
			window.focus_exited.emit()
			key(KEY_SHIFT, false)
			if not bridge.held.is_empty() or Engine.max_fps != PlayControls.BACKGROUND_FPS:
				fail("Lost focus without releasing input or capping background FPS.")
				return
			window.mode = Window.MODE_MINIMIZED
			if not await check.wait_for(func() -> bool: return not DisplayServer.window_can_draw(), "minimize"):
				return
			var seq := int(live.seq)
			bridge.send("warp", origin if destination == target else {"map_id": destination})
			if not await check.wait_for(func() -> bool: return int(live.seq) >= seq + 12, "background bridge"):
				return
			window.mode = Window.MODE_WINDOWED
			if not await check.wait_for(func() -> bool: return DisplayServer.window_can_draw(), "restore"):
				return
			window.focus_entered.emit()
			if Engine.max_fps != PlayControls.PLAY_FPS:
				fail("Frame cap did not recover after restore.")
				return
			if not await check.wait_for(func() -> bool: return check.landed(destination), "resume transfer"):
				return
			print("Resumed ", destination, " seq ", seq, " -> ", int(live.seq))
		key(KEY_F3, true)
		key(KEY_F3, false)
		if not await check.wait_for(func() -> bool: return live_view_reason == "manual", "F3 classic"):
			return
		await save_frame("classic.png", 6)
		key(KEY_F3, true)
		key(KEY_F3, false)
		await super.verify_live_smoke(target)


func _initialize() -> void:
	root.add_child.call_deferred(Resume.new())
