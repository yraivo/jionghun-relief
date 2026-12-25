extends SceneTree
## Launched by live_tour.py. Warps the real game through every listed map and
## photographs what the live bridge shows, instead of the static preview path.
class Tour extends "res://main.gd":
	const PATIENCE := 25000

	func _ready() -> void:
		get_window().set_flag(Window.FLAG_NO_FOCUS, true)
		super._ready()

	func _input(_event: InputEvent) -> void:
		pass

	func settled(id: int) -> bool:
		return (map_id == id and live.get("scene") == "Scene_Map" and int(live.get("map_id", id)) == id
			and live.has("player") and live_view_reason.is_empty() and not overlay.black_curtain.visible)

	func verify_live_smoke(target: int) -> void:
		# Pace frames like real play. An uncapped loop starves the background map
		# builder and makes transfers look several times slower than they are.
		Engine.max_fps = PlayControls.PLAY_FPS
		var ids: Array = JSON.parse_string(OS.get_environment("LIVE_TOUR_MAPS"))
		var rows: Array[Dictionary] = []
		# A request sent before the opening warp lands is dropped.
		while not settled(target):
			await get_tree().process_frame
		var minimize := OS.get_environment("LIVE_TOUR_MINIMIZE") == "1"
		if minimize:
			get_window().mode = Window.MODE_MINIMIZED
		for value: Variant in ids:
			var id := int(value)
			var started := Time.get_ticks_msec()
			if map_id != id:
				bridge.send("warp", {"map_id": id})
			while not settled(id) and Time.get_ticks_msec() - started < PATIENCE:
				await get_tree().process_frame
			var row := {"map_id": id, "landed": settled(id), "seconds": (Time.get_ticks_msec() - started) / 1000.0,
				"can_draw": DisplayServer.window_can_draw()}
			print("Tour capture ", row, " seq=", live.get("seq"))
			var worst := 0
			var previous := Time.get_ticks_usec()
			for index in 24:
				await RenderingServer.frame_post_draw
				var now := Time.get_ticks_usec()
				worst = maxi(worst, now - previous)
				previous = now
			row["worst_frame_ms"] = worst / 1000.0
			row["still_landed"] = settled(id)
			row["reason"] = live_view_reason
			row["scene"] = live.get("scene")
			row["cell"] = [live["player"].get("x"), live["player"].get("y")] if live.has("player") else null
			if not await save_frame("live_%03d.png" % id, 1):
				return
			rows.append(row)
			var file := FileAccess.open(capture_dir.path_join("tour.json"), FileAccess.WRITE)
			if file == null:
				fail("Cannot write tour progress.")
				return
			file.store_string(JSON.stringify(rows, " "))
			file.close()
		if minimize:
			get_window().mode = Window.MODE_WINDOWED
		if map_id != target:
			bridge.send("warp", {"map_id": target})
		await super.verify_live_smoke(target)

func _initialize() -> void:
	root.add_child.call_deferred(Tour.new())
