extends "res://rgss_verify.gd"

const COMMAND := "battle_01_rtab_command.png"
const TARGET := "battle_02_target_enemy_hp.png"
const DRAWER := "battle_03_skill_drawer.png"
const ACTION := "battle_04_action_damage_vfx.png"
const VICTORY := "battle_05_victory_result.png"
var period: Array[float] = []
var last_render_at := 0
var samples_since := 0
var battle_start_seq := 0
var battle_ticks := 0
var fps_report: Dictionary = {}
var last_input := -1
var last_event := 0
var events_seen: Array[Dictionary] = []
var used_attack := false
var used_skill := false
var stones_used := 0
var apples_used := 0
var item_to_use := 81
var pending_item := 0
var native_snapshots := 0
var classic_snapshots := 0
var toggle_step := 0
var toggle_at := 0
var active_troop := 0


func _process(_delta: float) -> void:
	if busy or scene.live.is_empty():
		return
	var snapshot: Dictionary = scene.live
	var id := int(snapshot["map_id"])
	var seq := int(snapshot["seq"])
	var progress := "%s map=%d" % [snapshot["scene"], id]
	if last_progress != progress:
		last_progress = progress
		print("Battle verification ", progress)
	if snapshot["scene"] == "Scene_Title":
		if not title_confirmed and snapshot["title"]["ready"] and seq - last_input > 6:
			if int(snapshot["title"]["index"]) == 0:
				title_confirmed = true
				send_key(KEY_ENTER, seq)
			else:
				send_key(KEY_UP, seq)
		return
	if snapshot["scene"] == "Scene_Battle" and snapshot.get("battle") != null:
		check_battle(snapshot)
		return
	if snapshot["scene"] == "Scene_Gameover":
		stop("The party was defeated before the victory capture.")
		return
	if snapshot["scene"] != "Scene_Map":
		return
	if toggle_step == 3 and id == 5:
		if int(snapshot["fps"]) != 40:
			stop("Map simulation rate was not restored on leaving battle.")
		else:
			finish_battle()
		return
	if id == 5 and scene.map_id == 5 and scene.live_view_reason.is_empty():
		var player: Dictionary = snapshot["player"]
		if int(player["y"]) == 47 and seq - last_input > 15:
			send_key(KEY_UP, seq)


func send_key(code: Key, seq: int) -> void:
	last_input = seq
	tap(code)


func check_battle(snapshot: Dictionary) -> void:
	var seq := int(snapshot["seq"])
	var battle: Dictionary = snapshot["battle"]
	var ui: CanvasLayer = scene.battle_ui
	active_troop = int(battle["troop_id"])
	if int(snapshot["map_id"]) != 5 or active_troop != 2:
		stop("The encounter did not originate from the Map 005 troop list.")
		return
	var snaps: Dictionary = battle["snap_calls"]
	native_snapshots = int(snaps.get("native", 0))
	classic_snapshots = int(snaps.get("classic", 0))
	if native_snapshots != 0 or (snapshot["classic"] == null and not snapshot["frames"].is_empty()):
		stop("The native battle captured an RGSS frame.")
		return
	for event in snapshot.get("battle_events", []):
		if int(event["id"]) > last_event:
			last_event = int(event["id"])
			events_seen.append(event.duplicate())
	var result: Variant = battle["result"]
	if result != null and not captures.has(VICTORY):
		if not used_attack or not used_skill or not captures.has(ACTION) or not captures.has(TARGET):
			stop("Victory arrived without both commands and an overlapping animation/damage capture.")
			return
		await capture(VICTORY, {"seq": seq, "result": result}, 14)
		return
	if captures.has(VICTORY):
		match toggle_step:
			0:
				toggle_step = 1
				send_key(KEY_F3, seq)
			1:
				if snapshot["classic"] == "manual" and not snapshot["frames"].is_empty() and classic_snapshots > 0:
					checks["classic_seq"] = seq
					toggle_step = 2
					toggle_at = Time.get_ticks_usec()
					send_key(KEY_F3, seq)
			2:
				if ui.visible and not checks.has("f3_native_ms"):
					checks["f3_native_ms"] = (Time.get_ticks_usec() - toggle_at) / 1000.0
					if float(checks["f3_native_ms"]) > 100.0:
						stop("F3 took more than 100 ms to restore the native battle display.")
						return
				if ui.visible and snapshot["classic"] == null:
					checks["return_to_native_seq"] = seq
					toggle_step = 3
			3:
				if seq - last_input > 14:
					send_key(KEY_ENTER, seq)
		return
	if not ui.visible:
		return
	var message: Variant = battle.get("message")
	if message != null:
		if message["ready"] and int(message["id"]) != last_confirmed:
			last_confirmed = int(message["id"])
			send_key(KEY_ENTER, seq)
		return
	if not captures.has(ACTION) and not ui.numbers.is_empty():
		for play in ui.plays:
			if play["loop"] or int(play["id"]) != 40 or play["target"] != ui.numbers.back()["figure"]:
				continue
			for cell in play["cells"]:
				if cell.visible and cell.modulate.a >= 0.28:
					await capture(ACTION, {"seq": seq, "animation_id": play["id"],
						"damage": ui.numbers.back().duplicate()}, 1)
					return
	if seq - last_input < 5:
		return
	var commands: Variant = battle["party_command"]
	if commands != null:
		send_key(KEY_ENTER, seq)
		return
	var actor: Variant = battle["actor_command"]
	if actor != null:
		if not captures.has(COMMAND):
			if fps_report.is_empty():
				measure_render(seq)
				return
			await capture(COMMAND, {"seq": seq, "actors": battle["actors"], "fps": snapshot["fps"]})
			return
		var preferred := 0 if not used_attack else (1 if not used_skill else 3)
		var hp := float(battle["actors"][0]["hp"]) / maxf(1.0, float(battle["actors"][0]["maxhp"]))
		item_to_use = 13 if hp < 0.55 and apples_used < 4 else 81
		var current := int(actor["index"])
		if current != preferred:
			send_key(KEY_DOWN if preferred - current in [1, 2, -3] else KEY_UP, seq)
		else:
			send_key(KEY_ENTER, seq)
		return
	var arrow: Variant = battle["arrow_enemy"]
	if arrow != null:
		if not captures.has(TARGET) and int(arrow["hp_percent"]) < 100:
			if int(arrow["hp_percent"]) != floori(100.0 * float(arrow["hp"]) / float(arrow["maxhp"])):
				stop("Enemy HP percentage differs from script 107.")
				return
			await capture(TARGET, {"seq": seq, "target": arrow})
			return
		if not used_attack:
			used_attack = true
		elif not used_skill:
			used_skill = true
		elif pending_item == 81:
			stones_used += 1
			pending_item = 0
		send_key(KEY_ENTER, seq)
		return
	if battle["arrow_actor"] != null:
		if pending_item == 13:
			apples_used += 1
			pending_item = 0
		send_key(KEY_ENTER, seq)
		return
	var skill: Variant = battle["skill_window"]
	if skill != null:
		if skill["entries"].is_empty() or not skill["entries"][int(skill["index"])]["enabled"]:
			stop("The initial actor's skill was unavailable.")
			return
		if not captures.has(DRAWER):
			await capture(DRAWER, {"seq": seq, "skill_window": skill}, 12)
			return
		send_key(KEY_ENTER, seq)
		return
	var item: Variant = battle["item_window"]
	if item != null:
		var index := int(item["index"])
		var entries: Array = item["entries"]
		var desired := entries.find_custom(func(entry: Dictionary) -> bool:
			return int(entry["id"]) == item_to_use and entry["enabled"])
		if desired == -1:
			stop("The forest battle used all of the fixture consumables.")
		elif desired == index:
			pending_item = item_to_use
			send_key(KEY_ENTER, seq)
		elif (desired % 2) != (index % 2):
			send_key(KEY_RIGHT if desired % 2 == 1 else KEY_LEFT, seq)
		else:
			send_key(KEY_DOWN if desired > index else KEY_UP, seq)


func measure_render(seq: int) -> void:
	var now := Time.get_ticks_usec()
	if samples_since == 0:
		samples_since = now
		last_render_at = now
		battle_start_seq = seq
		return
	period.append((now - last_render_at) / 1000.0)
	last_render_at = now
	var elapsed := (now - samples_since) / 1000000.0
	if elapsed < 2.6:
		return
	battle_ticks = seq - battle_start_seq
	period.sort()
	fps_report = {
		"godot_fps": period.size() / elapsed, "rgss_ticks_per_second": battle_ticks / elapsed,
		"render_p95_ms": period[int((period.size() - 1) * 0.95)], "render_max_ms": period.back(),
		"monitor_hz": DisplayServer.screen_get_refresh_rate(), "samples": period.size()
	}
	print("Battle performance ", JSON.stringify(fps_report))
	if float(fps_report["godot_fps"]) < 58.0 or float(fps_report["render_p95_ms"]) > 24.0:
		stop("The Forward+ render cadence did not sustain 60 Hz.")


func finish_battle() -> void:
	busy = true
	var file := FileAccess.open(directory.path_join("battle_verification.json"), FileAccess.WRITE)
	if file == null:
		stop("Could not write the battle verification report.")
		return
	var report := {"passed": true, "map_id": 5, "troop_id": active_troop, "captures": captures,
		"native_snap_calls": native_snapshots, "classic_snap_calls_after_f3": classic_snapshots,
		"performance": fps_report, "events": events_seen, "controls": checks, "stones_used": stones_used, "apples_used": apples_used,
		"map_fps_after_battle": scene.live["fps"]}
	file.store_string(JSON.stringify(report, "\t") + "\n")
	file.close()
	print("Battle verification passed.")
	get_tree().quit()
