extends SceneTree
## Launch with the live bridge and --verify-smoke. Inject into this scene only.
class Demo extends "res://main.gd":
	func _ready() -> void:
		get_window().set_flag(Window.FLAG_NO_FOCUS, true)
		super._ready()

	func motion(axis: JoyAxis, value: float) -> void:
		var event := InputEventJoypadMotion.new()
		event.axis = axis
		event.axis_value = value
		event.device = 3
		Input.parse_input_event(event)
		await get_tree().process_frame

	func tap(button: JoyButton) -> void:
		for pressed: bool in [true, false]:
			var event := InputEventJoypadButton.new()
			event.device = 3
			event.button_index = button
			event.pressed = pressed
			Input.parse_input_event(event)
			await get_tree().process_frame

	func verify_live_smoke(target: int) -> void:
		var check := WarpCheck.new()
		add_child(check)
		check.scene = self
		if not await check.wait_for(func() -> bool: return check.landed(target) and check.debug_synced("free_roam", true), "start"): return
		await save_frame("demo_start.png", 10)
		toggle_warp()
		await save_frame("warp.png", 6)
		toggle_warp()
		await tap(JOY_BUTTON_START)
		if not await check.wait_for(func() -> bool: return live.get("scene") == "Scene_Menu" and overlay.menu_visible, "menu"): return
		await save_frame("menu.png", 9)
		await tap(JOY_BUTTON_B)
		if not await check.wait_for(func() -> bool: return check.landed(target), "close menu"): return
		warp_ui.set_debug("free_roam", false)
		if not await check.wait_for(func() -> bool: return check.debug_synced("free_roam", false), "normal mode"): return
		await tap(JOY_BUTTON_RIGHT_SHOULDER)
		await motion(JOY_AXIS_TRIGGER_LEFT, 0.93)
		await motion(JOY_AXIS_TRIGGER_LEFT, 0.0)
		await motion(JOY_AXIS_RIGHT_Y, -1.0)
		await get_tree().create_timer(0.25).timeout
		await motion(JOY_AXIS_RIGHT_Y, 0.0)
		if map_id != target or camera_mode != CameraMode.OVERHEAD or zoom_scale >= 1.12:
			fail("normal controls did not isolate map changes or zoom")
			return
		await motion(JOY_AXIS_TRIGGER_RIGHT, 1.0)
		await motion(JOY_AXIS_TRIGGER_RIGHT, 0.0)
		if camera_mode != CameraMode.STANDARD or bridge.speed_scale() != 1.0:
			fail("normal RT affected speed or failed to reset")
			return
		warp_ui.set_debug("free_roam", true)
		if not await check.wait_for(func() -> bool: return check.debug_synced("free_roam", true), "roam again"): return
		for dest in [4, 3]:
			await tap(JOY_BUTTON_RIGHT_SHOULDER if dest == 4 else JOY_BUTTON_LEFT_SHOULDER)
			if not await check.wait_for(func() -> bool: return check.landed(dest), "map step"): return
			if warp_ui.visible or not is_zero_approx(bridge.camera_peek()):
				fail("shoulder press leaked")
				return
			print("Shoulder warp ", map_id)
		if not await check.wait_for(func() -> bool: return map_controls_available() and live_view_reason.is_empty(), "camera after warp"): return
		await motion(JOY_AXIS_TRIGGER_LEFT, 0.84)
		await motion(JOY_AXIS_TRIGGER_LEFT, 0.96)
		await motion(JOY_AXIS_TRIGGER_LEFT, 0.0)
		if camera_mode != CameraMode.OVERHEAD:
			fail("LT expected overhead, got %d (%s, %s)" % [camera_mode, live_view_reason, map_controls_available()])
			return
		var last_zoom := zoom_scale
		await motion(JOY_AXIS_RIGHT_Y, -0.93)
		await get_tree().create_timer(0.35).timeout
		await motion(JOY_AXIS_RIGHT_Y, 0.0)
		if zoom_scale >= last_zoom:
			fail("stick zoom-in missing")
			return
		print("Zoom ", last_zoom, " -> ", zoom_scale)
		last_zoom = zoom_scale
		await motion(JOY_AXIS_RIGHT_Y, 0.91)
		await get_tree().create_timer(0.26).timeout
		await motion(JOY_AXIS_RIGHT_Y, 0.0)
		if zoom_scale <= last_zoom:
			fail("stick zoom-out missing")
			return
		await motion(JOY_AXIS_TRIGGER_RIGHT, 1.0)
		if camera_mode != CameraMode.STANDARD or bridge.speed_scale() != 1.0 or zoom_scale != 1.0:
			fail("RT did not reset the camera independently of speed")
			return
		await motion(JOY_AXIS_TRIGGER_RIGHT, 0.0)
		await tap(JOY_BUTTON_BACK)
		if not await check.wait_for(func() -> bool: return force_classic and live_view_reason == "manual", "switch to classic"): return
		await get_tree().create_timer(0.4).timeout
		await tap(JOY_BUTTON_START)
		if not await check.wait_for(func() -> bool: return live.get("scene") == "Scene_Menu", "classic menu"): return
		await get_tree().create_timer(1.7).timeout
		await save_frame("classic_menu.png", 8)
		await tap(JOY_BUTTON_B)
		if not await check.wait_for(func() -> bool: return live.get("scene") == "Scene_Map", "close menu"): return
		await tap(JOY_BUTTON_BACK)
		if not await check.wait_for(func() -> bool: return check.landed(target), "return to relief"): return
		await super.verify_live_smoke(target)

func _initialize() -> void:
	root.add_child.call_deferred(Demo.new())
