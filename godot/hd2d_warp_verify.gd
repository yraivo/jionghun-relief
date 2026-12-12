extends Node

var flashed_classic := false
var scene: Node3D


func observe(packet: Dictionary) -> void:
	if packet.get("scene") == "Scene_Title" or not packet.get("frames", []).is_empty():
		flashed_classic = true


func tap(code: Key, character: int = 0, control: bool = false) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.physical_keycode = code
		event.keycode = code
		event.unicode = character
		event.ctrl_pressed = control
		event.pressed = pressed
		Input.parse_input_event(event)
		await get_tree().process_frame


func wait_for(condition: Callable, failure: String) -> bool:
	var deadline := Time.get_ticks_msec() + 15000
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			scene.fail(failure)
			return false
		await get_tree().process_frame
	return true


func landed(id: int) -> bool:
	return (scene.map_id == id and scene.live.get("scene") == "Scene_Map"
		and scene.live_view_reason.is_empty() and not scene.overlay.black_curtain.visible)


func debug_synced(key: String, enabled: bool) -> bool:
	return (scene.live.get("debug", {}).get(key) == enabled and scene.warp_ui.states.get(key) == enabled
		and not scene.warp_ui.pending.has(key))


func verify_debug_toggle(key: String, code: Key, control: bool = false) -> bool:
	var initial: bool = scene.live.get("debug", {}).get(key, false)
	if not scene.warp_ui.search.has_focus() or not debug_synced(key, initial):
		scene.fail("F6 search focus or initial debug state is unavailable for %s." % key)
		return false
	await tap(code, 0, control)
	if not await wait_for(func() -> bool: return debug_synced(key, not initial),
		"Debug toggle %s did not reach RGSS and sync back to F6." % key):
		return false
	if initial:
		await tap(code, 0, control)
		if not await wait_for(func() -> bool: return debug_synced(key, true),
			"Debug toggle %s did not sync back on re-enable." % key):
			return false
	if not scene.warp_ui.search.has_focus():
		scene.fail("F6 search lost keyboard focus after toggling %s." % key)
		return false
	return true


func run(main: Node3D) -> void:
	scene = main
	if not await wait_for(func() -> bool: return landed(14), "Warp startup did not reach Map 014 in HD."):
		return
	if flashed_classic:
		scene.fail("Warp startup emitted a title or classic frame.")
		return
	if not await scene.save_frame("warp_01_direct_map014.png", 8):
		return
	await tap(KEY_F6)
	if not scene.warp_ui.visible:
		scene.fail("F6 did not open the warp panel.")
		return
	for character in "森林":
		await tap(KEY_NONE, character.unicode_at(0))
	var matches: Array = scene.warp_ui.results
	var selection := matches.find_custom(func(entry: Dictionary) -> bool: return int(entry["map_id"]) == 11)
	if scene.warp_ui.search.text != "森林" or selection < 0 or matches.size() >= scene.warp_ui.maps.size():
		scene.fail("Chinese search returned %d maps for '%s'." % [matches.size(), scene.warp_ui.search.text])
		return
	for step in range(selection):
		await tap(KEY_DOWN)
	if not await scene.save_frame("warp_02_f6_panel.png", 8):
		return
	if not await verify_debug_toggle("noclip", KEY_TAB) or not await verify_debug_toggle("free_roam", KEY_R, true):
		return
	await tap(KEY_ENTER)
	if not await wait_for(func() -> bool: return landed(11), "Panel transfer did not reach Map 011 in HD."):
		return
	if flashed_classic:
		scene.fail("A classic frame appeared during the panel transfer.")
		return
	if not debug_synced("noclip", true) or not debug_synced("free_roam", true):
		scene.fail("Debug flags did not persist across the panel transfer.")
		return
	var previous := int(scene.live.get("debug", {}).get("ack_seq", 0))
	await tap(KEY_F7)
	if not await wait_for(func() -> bool: return int(scene.live.get("debug", {}).get("ack_seq", 0)) > previous and debug_synced("free_roam", true), "F7 not acknowledged."):
		return
	var report := FileAccess.open(scene.capture_dir.path_join("warp_verification.json"), FileAccess.WRITE)
	if report == null:
		scene.fail("Cannot write warp verification report.")
		return
	report.store_string(JSON.stringify({
		"passed": true, "direct_map": 14, "filtered_query": "森林", "panel_map": 11,
		"noclip": true, "free_roam": true, "unstick_ack": true, "classic_flash": false,
	}, "  ") + "\n")
	report.close()
	get_tree().quit()
