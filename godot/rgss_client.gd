extends RefCounted

signal time_cycle_requested
signal session_started

const VERSION := 1
const MAX_HEADER := 512 * 1024
const MAX_PAYLOAD := 12 * 1024 * 1024
const KEY_BUTTONS := {
	KEY_DOWN: ["DOWN"], KEY_S: ["DOWN"], KEY_LEFT: ["LEFT"], KEY_A: ["LEFT"],
	KEY_RIGHT: ["RIGHT"], KEY_D: ["RIGHT"], KEY_UP: ["UP"], KEY_W: ["UP"],
	KEY_ENTER: ["C"], KEY_KP_ENTER: ["C"], KEY_SPACE: ["C"], KEY_Z: ["C"],
	KEY_ESCAPE: ["B"], KEY_X: ["B"], KEY_BACKSPACE: ["B"],
	KEY_SHIFT: ["A", "SHIFT"], KEY_CTRL: ["CTRL"], KEY_ALT: ["ALT"],
	KEY_J: ["X"], KEY_K: ["Y"], KEY_L: ["Z"],
	KEY_Q: ["L"], KEY_PAGEUP: ["L"], KEY_E: ["R"], KEY_PAGEDOWN: ["R"],
	KEY_F6: ["F6"], KEY_F7: ["F7"], KEY_F8: ["F8"], KEY_F9: ["F9"]
}

const JOY_BUTTONS := {
	JOY_BUTTON_A: ["C"], JOY_BUTTON_B: ["B"], JOY_BUTTON_Y: ["B"], JOY_BUTTON_START: ["B"],
	JOY_BUTTON_X: ["A", "SHIFT"], JOY_BUTTON_DPAD_UP: ["UP"], JOY_BUTTON_DPAD_DOWN: ["DOWN"],
	JOY_BUTTON_DPAD_LEFT: ["LEFT"], JOY_BUTTON_DPAD_RIGHT: ["RIGHT"]
}
const STICK_DEAD_ZONE := 0.24
const SPEED_STEPS := [1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5]

var socket := StreamPeerTCP.new()
var port: int
var retry_at := 0
var connected := false
var capabilities: Dictionary = {}
var classic_requested := false
var rendered_map := 0
var outgoing := PackedByteArray()
var incoming := PackedByteArray()
var active_keys: Dictionary = {}
var held: Dictionary = {}
var joy_peek: Dictionary = {}
var sprint_sources: Dictionary = {}
var speed_index := 0
var last_seq := -1
var epoch := -1


func _init(bridge_port: int) -> void:
	port = bridge_port


func poll() -> Array[Dictionary]:
	var packets: Array[Dictionary] = []
	socket.poll()
	match socket.get_status():
		StreamPeerTCP.STATUS_NONE, StreamPeerTCP.STATUS_ERROR:
			if connected:
				disconnected()
			if Time.get_ticks_msec() >= retry_at:
				socket.disconnect_from_host()
				socket.connect_to_host("127.0.0.1", port)
				retry_at = Time.get_ticks_msec() + 250
			return packets
		StreamPeerTCP.STATUS_CONNECTING:
			return packets
	if not connected:
		connected = true
		socket.set_no_delay(true)
		send_capabilities(capabilities)
		send_view()
		send_speed()
		# A fresh RGSS peer has no held input. Restore movement once per
		# direction, without repeating actions such as confirm or cancel.
		for button in held:
			if button in ["LEFT", "RIGHT", "UP", "DOWN"]:
				send("key", {"button": button, "pressed": true})
		if connected:
			session_started.emit()
	flush()
	var available := socket.get_available_bytes()
	if available > 0:
		var result := socket.get_partial_data(mini(available, MAX_PAYLOAD))
		if result[0] != OK:
			disconnected()
			return packets
		incoming.append_array(result[1])
	var offset := 0
	while incoming.size() - offset >= 8:
		var header := incoming.decode_u32(offset)
		var payload := incoming.decode_u32(offset + 4)
		if header == 0 or header > MAX_HEADER or payload > MAX_PAYLOAD:
			push_error("Invalid RGSS bridge packet size")
			disconnected()
			return packets
		var start := offset + 8
		var end := start + header + payload
		if end > incoming.size():
			break
		var metadata: Variant = JSON.parse_string(incoming.slice(start, start + header).get_string_from_utf8())
		if metadata is Dictionary and int(metadata.get("v", 0)) == VERSION and accept_packet(metadata):
			packets.append({"state": metadata, "pixels": incoming.slice(start + header, end)})
		offset = end
	if offset > 0:
		incoming = incoming.slice(offset)
	return packets


func accept_packet(metadata: Dictionary) -> bool:
	var kind: String = metadata.get("kind", "")
	var next_seq := int(metadata.get("seq", -1))
	var next_epoch := int(metadata.get("epoch", -1))
	if next_seq < last_seq or next_epoch < epoch:
		return false
	if kind != "state":
		return kind in ["freeze", "transition", "curtain"]
	if next_seq == last_seq:
		return false
	last_seq = next_seq
	epoch = next_epoch
	return true


static func decode_frames(metadata: Dictionary, data: PackedByteArray) -> Array[Image]:
	var frames: Array[Image] = []
	var offset := 0
	for descriptor in metadata.get("frames", []):
		if not descriptor is Array or descriptor.size() != 3:
			return []
		var width := int(descriptor[0])
		var height := int(descriptor[1])
		var length := int(descriptor[2])
		if width <= 0 or height <= 0 or width > 4096 or height > 4096 or length <= 0 or offset + length > data.size():
			return []
		var expected := width * height * 4
		var pixels := data.slice(offset, offset + length).decompress(expected, FileAccess.COMPRESSION_DEFLATE)
		if pixels.size() != expected:
			return []
		frames.append(Image.create_from_data(width, height, false, Image.FORMAT_RGBA8, pixels))
		offset += length
	if offset != data.size():
		return []
	return frames


func key(event: InputEventKey) -> bool:
	var code := event.physical_keycode
	if code in [KEY_F4, KEY_BRACKETLEFT, KEY_BRACKETRIGHT]:
		if event.pressed and not event.echo:
			cycle_speed(-1 if code == KEY_BRACKETLEFT else 1)
		return true
	if code == KEY_BACKSLASH:
		if not event.echo:
			sprint("key", event.pressed)
		return true
	if not KEY_BUTTONS.has(code):
		return false
	if not event.echo:
		set_buttons("key/%d" % code, KEY_BUTTONS[code] if event.pressed else [])
	return true


func joy(event: InputEvent, on_map: bool) -> bool:
	if event is InputEventJoypadButton:
		var button: int = event.button_index
		var source := "joy/%d/button/%d" % [event.device, button]
		if button == JOY_BUTTON_LEFT_STICK:
			if event.pressed:
				time_cycle_requested.emit()
		elif button == JOY_BUTTON_RIGHT_STICK:
			if event.pressed:
				cycle_speed(1)
		elif JOY_BUTTONS.has(button):
			set_buttons(source, JOY_BUTTONS[button] if event.pressed else [])
		elif button in [JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER]:
			var left := button == JOY_BUTTON_LEFT_SHOULDER
			set_buttons(source, ["L" if left else "R"] if event.pressed and not on_map else [])
		else:
			return false
		return true
	if not event is InputEventJoypadMotion:
		return false
	var source := "joy/%d/axis/%d" % [event.device, event.axis]
	var amount: float = event.axis_value
	match event.axis:
		JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y:
			var direction := ""
			if absf(amount) > STICK_DEAD_ZONE:
				direction = ("LEFT" if amount < 0 else "RIGHT") if event.axis == JOY_AXIS_LEFT_X \
					else ("UP" if amount < 0 else "DOWN")
			set_buttons(source, [] if direction.is_empty() else [direction])
		JOY_AXIS_RIGHT_X:
			if absf(amount) <= STICK_DEAD_ZONE:
				joy_peek.erase(source)
			else:
				joy_peek[source] = signf(amount) * inverse_lerp(STICK_DEAD_ZONE, 1.0, absf(amount))
		_:
			return false
	return true


func set_buttons(source: String, buttons: Array) -> void:
	var before: Array = active_keys.get(source, [])
	if before == buttons:
		return
	if buttons.is_empty():
		active_keys.erase(source)
	else:
		active_keys[source] = buttons
	for button in before:
		if button not in buttons:
			var count := int(held[button]) - 1
			if count == 0:
				held.erase(button)
				send("key", {"button": button, "pressed": false})
			else:
				held[button] = count
	for button in buttons:
		if button not in before:
			var count := int(held.get(button, 0)) + 1
			held[button] = count
			if count == 1:
				send("key", {"button": button, "pressed": true})


func camera_peek() -> float:
	var amount := 0.0
	for peek in joy_peek.values():
		amount += float(peek)
	return clampf(amount, -1.0, 1.0)


func joy_connection_changed(device: int, attached: bool) -> void:
	if attached:
		return
	var prefix := "joy/%d/" % device
	for source in active_keys.keys():
		if source.begins_with(prefix):
			set_buttons(source, [])
	for source in joy_peek.keys():
		if source.begins_with(prefix):
			joy_peek.erase(source)
	for source in sprint_sources.keys():
		if source.begins_with(prefix):
			sprint(source, false)


func speed_scale() -> float:
	var rate: float = SPEED_STEPS[speed_index]
	if sprint_sources.is_empty():
		return rate
	return 2.5 if rate >= 2.0 else 2.0


func cycle_speed(step: int) -> void:
	speed_index = posmod(speed_index + step, SPEED_STEPS.size())
	send_speed()


func send_speed() -> void:
	send("speed", {"scale": speed_scale()})


func sprint(source: String, pressed: bool) -> void:
	var previous := speed_scale()
	if pressed:
		sprint_sources[source] = true
	else:
		sprint_sources.erase(source)
	if previous != speed_scale():
		send_speed()


func clear_keys() -> void:
	active_keys.clear()
	held.clear()
	joy_peek.clear()
	sprint_sources.clear()
	send("clear")
	send_speed()


func request_classic(wanted: bool) -> void:
	if wanted != classic_requested:
		classic_requested = wanted
		send_view()


func report_rendered_map(id: int) -> void:
	if rendered_map != id:
		rendered_map = id
		send_view()


func send_view() -> void:
	send("view", {"classic": classic_requested, "map_id": rendered_map})


func send_capabilities(values: Dictionary) -> void:
	capabilities = values.duplicate()
	send("capabilities", {"capabilities": capabilities})


func send(kind: String, fields: Dictionary = {}) -> void:
	if not connected:
		return
	var message := {"kind": kind, "v": VERSION}
	message.merge(fields)
	outgoing.append_array((JSON.stringify(message) + "\n").to_utf8_buffer())
	flush()


func flush() -> void:
	if outgoing.is_empty():
		return
	var result := socket.put_partial_data(outgoing)
	if result[0] != OK:
		disconnected()
	elif int(result[1]) > 0:
		outgoing = outgoing.slice(int(result[1]))


func disconnected() -> void:
	socket.disconnect_from_host()
	connected = false
	# Keep tracking local presses and releases until focus loss or clear_keys.
	joy_peek.clear()
	sprint_sources.clear()
	incoming.clear()
	outgoing.clear()
	# The launcher maintains one RGSS process. Its clock survives a socket reconnect.
