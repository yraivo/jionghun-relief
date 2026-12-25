extends SceneTree

class Live extends "res://main.gd":
	var synchronous_loads := 0

	func load_map(id: int) -> bool:
		if not stream.ready_for(id):
			synchronous_loads += 1
			return false
		return super.load_map(id)

	func _ready() -> void:
		set_process(false)
		capture_mode = true
		game_dir = OS.get_cmdline_user_args()[0]
		export_dir = game_dir
		warp_ui = WarpUI.new()
		add_child(warp_ui)
		warp_ui.hide()
		add_child(camera)


func _initialize() -> void:
	create_timer(16.0).timeout.connect(func() -> void: quit(1))
	run.call_deferred()


func connect_peer(server: TCPServer, scene: Live) -> StreamPeerTCP:
	for i in 200:
		scene.bridge.poll()
		if scene.bridge.connected and server.is_connection_available():
			return server.take_connection()
		await create_timer(0.01).timeout
	return null


func key(scene: Live, code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	scene._input(event)


func key_messages(scene: Live, peer: StreamPeerTCP) -> Array:
	scene.bridge.send("probe_end")
	var bytes := PackedByteArray()
	var keys := []
	for i in 100:
		peer.poll()
		var available := peer.get_available_bytes()
		if available:
			bytes.append_array(peer.get_data(available)[1])
		if bytes.count(10) > 0 and bytes[-1] == 10 and "probe_end" in bytes.get_string_from_utf8():
			for line in bytes.get_string_from_utf8().split("\n", false):
				var packet: Dictionary = JSON.parse_string(line)
				if packet.kind == "key":
					keys.append([packet.button, packet.pressed])
			return keys
		await process_frame
	assert(false, "missing input marker")
	return []


func check_prefetch(scene: Live) -> void:
	var folder := scene.game_dir.path_join("map_077")
	assert(DirAccess.make_dir_absolute(folder) == OK)
	var path := folder.path_join("map.json")
	var stream := scene.stream
	stream.pack = scene.XP.read_json(ProjectSettings.globalize_path("res://").path_join("../packs/jionghun/pack.json"))
	FileAccess.open(path, FileAccess.WRITE).store_string("{}")
	for i in 200:
		stream.poll(77, 0, {})
		if stream.failed == 77:
			break
		await process_frame
	assert(stream.failed == 77)
	stream.poll(77, 0, {})
	assert(stream.target == 0, "repeated the failed hint every frame")
	# Leave the door, then come back after the export was repaired.
	stream.poll(0, 0, {})
	var data := {"map_id": 77, "width": 1, "height": 1, "events": [], "used_tiles": [],
		"tileset": {"id": 1, "name": "field", "image_name": "", "image_path": ""},
		"cells": {"tile_ids": [[[0]], [[0]], [[0]]], "passage_mask": [[0]]}}
	FileAccess.open(path, FileAccess.WRITE).store_string(JSON.stringify(data))
	stream.poll(77, 0, {})
	scene.map_id = 76
	scene.apply_live({"scene": "Scene_Map", "map_id": 77, "player": {}, "classic": "loading"})
	assert(scene.synchronous_loads == 0, "re-entering a repaired map forced a main-thread build")
	for i in 200:
		stream.poll(77, 0, {})
		if stream.ready_for(77):
			break
		await process_frame
	assert(stream.ready_for(77))


func has_warning(scene: Live) -> bool:
	for label: Label in scene.find_children("*", "Label", true, false):
		if label.is_visible_in_tree() and "未响应" in label.text:
			return true
	return false


func run() -> void:
	var server := TCPServer.new()
	assert(server.listen(0, "127.0.0.1") == OK)
	var scene := Live.new()
	root.add_child(scene)
	scene.start_live(server.get_local_port(), false, false)
	scene.warp_ui.setup(scene.overlay.font, [], false, {})
	var peer := await connect_peer(server, scene)
	assert(peer != null)
	for file: String in ["loading.bin", "fallback.bin"]:
		var packet := FileAccess.get_file_as_bytes(scene.game_dir.path_join(file))
		assert(peer.put_data(packet) == OK)
		var seq := int(scene.live.get("seq", -1))
		for i in 100:
			scene.process_live(0.025)
			if int(scene.live.get("seq", -1)) > seq:
				break
			await process_frame
		assert(int(scene.live.get("seq", -1)) > seq)
		var loading := file == "loading.bin"
		assert(scene.overlay.black_curtain.visible == loading, "wrong curtain for " + file)
		assert(scene.overlay.classic_frame.visible != loading)
		if loading:
			assert(not has_warning(scene))
			# Keep TCP connected, but stop publishing RGSS frames.
			var until := Time.get_ticks_msec() + 5300
			while Time.get_ticks_msec() < until:
				scene.process_live(0.025)
				await create_timer(0.025).timeout
			assert(scene.bridge.connected)
			assert(has_warning(scene), "silent bridge left player behind the curtain")
		else:
			assert(not has_warning(scene), "stale warning after recovery")
	assert(scene.overlay.classic_texture != null)
	key(scene, KEY_LEFT, true)
	key(scene, KEY_ENTER, true)
	assert(await key_messages(scene, peer) == [["LEFT", true], ["C", true]])
	peer.disconnect_from_host()
	for i in 100:
		scene.bridge.poll()
		if not scene.bridge.connected:
			break
		await process_frame
	assert(not scene.bridge.connected)
	key(scene, KEY_UP, true)
	key(scene, KEY_W, true)
	key(scene, KEY_RIGHT, true)
	key(scene, KEY_RIGHT, false)
	peer = await connect_peer(server, scene)
	var restored := await key_messages(scene, peer)
	assert(restored == [["LEFT", true], ["UP", true]], "reconnected keys: " + str(restored))
	key(scene, KEY_LEFT, false)
	key(scene, KEY_UP, false)
	assert(await key_messages(scene, peer) == [["LEFT", false]])
	key(scene, KEY_W, false)
	assert(await key_messages(scene, peer) == [["UP", false]])
	scene.bridge.disconnected()
	key(scene, KEY_DOWN, true)
	scene.play_controls.set_focus(false, scene.bridge)
	peer = await connect_peer(server, scene)
	assert(await key_messages(scene, peer) == [], "movement after focus loss")
	await check_prefetch(scene)
	scene.free()
	print("OK Godot fault probes")
	quit()
