extends SceneTree
## Start one tile before a real touch transfer. Only the lead-in is a warp.
## Times use the same monotonic clock. Post-draw does not measure monitor latency.
class Probe extends "res://main.gd":
	var timings := {}
	var tracking := false
	var last_draw := 0
	var worst_frame := 0
	var predicted := false
	var cold := OS.get_environment("JIONGHUN_COLD_TEST") == "1"

	func _ready() -> void:
		get_window().set_flag(Window.FLAG_NO_FOCUS, true)
		RenderingServer.frame_post_draw.connect(observe_draw)
		super._ready()

	func _input(event: InputEvent) -> void:
		# This is an unattended timing run. Ignore unrelated hardware events.
		if event.device == 177:
			super._input(event)

	func mark(label: String) -> void:
		if not timings.has(label):
			timings[label] = Time.get_ticks_usec()

	func apply_live(metadata: Dictionary) -> void:
		if cold:
			metadata["nearby_map"] = 0
		if int(metadata["map_id"]) == 4:
			mark("packet")
		super.apply_live(metadata)
		if map_id == 4 and bridge.rendered_map == 4:
			mark("ack")

	func load_map(id: int) -> bool:
		if id == 4:
			mark("activate")
		var ok := super.load_map(id)
		if ok and id == 4:
			mark("world_ready")
		return ok

	func observe_draw() -> void:
		if not tracking:
			return
		var now := Time.get_ticks_usec()
		if last_draw:
			worst_frame = maxi(worst_frame, now - last_draw)
		last_draw = now
		if overlay.black_curtain.visible:
			mark("black")
		if map_id != 4:
			return
		mark("draw")
		if live_view_reason.is_empty() and overlay.black_curtain.color.a < 1.0:
			mark("reveal")
		if live_view_reason.is_empty() and not overlay.black_curtain.visible:
			mark("visible")

	func verify_live_smoke(target: int) -> void:
		var check := WarpCheck.new()
		add_child(check)
		check.scene = self
		if not await check.wait_for(func() -> bool: return check.landed(target) and check.debug_synced("free_roam", true), "Could not reach the northern exit."):
			return
		await get_tree().create_timer(1.6).timeout
		predicted = stream.ready_for(4)
		tracking = true
		mark("input")
		var key := InputEventKey.new()
		key.device = 177
		key.keycode = KEY_UP
		key.physical_keycode = KEY_UP
		key.pressed = true
		Input.parse_input_event(key)
		if not await check.wait_for(func() -> bool: return map_id != 3 or int(live.get("player", {}).get("y", 1)) == 0, "Could not step into portal."):
			return
		key = key.duplicate()
		key.pressed = false
		Input.parse_input_event(key)
		if not await check.wait_for(func() -> bool: return timings.has("visible"), "Forest did not become visible."):
			return
		tracking = false
		var transfer: Dictionary = live.get("transfer", {})
		if transfer.get("from_map") != 3 or transfer.get("to_map") != 4 or not timings.has("black") or not timings.has("ack"):
			fail("Missing native transfer or renderer evidence.")
			return
		var trace := FileAccess.open(capture_dir.path_join("portal_timing.json"), FileAccess.WRITE)
		if trace == null:
			fail("Cannot save portal timings.")
			return
		var report := {
			"predicted": predicted, "cold": cold, "transfer": transfer, "timestamps_us": timings,
			"main_ms": (timings.ack - timings.activate) / 1000.0,
			"black_to_visible_ms": (timings.visible - timings.black) / 1000.0,
			"max_frame_gap_ms": worst_frame / 1000.0,
		}
		trace.store_string(JSON.stringify(report, "  ") + "\n")
		trace.close()
		print("Portal timing ", JSON.stringify(report))
		await super.verify_live_smoke(4)


func _initialize() -> void:
	root.add_child.call_deferred(Probe.new())
