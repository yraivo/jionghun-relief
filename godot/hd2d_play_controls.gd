extends RefCounted
## Only the focused game window owns a device.
const Client = preload("res://rgss_client.gd")
const PEEK_DEGREES := 42.0
const PLAY_FPS := 60
const BACKGROUND_FPS := 15

var active := true
var _held := {}
var _chord := {}
var _single := {}
var _blocked_axes := {}
var _triggers := {}
var _zoom := {}


func attach(window: Window, client: Client) -> void:
	window.focus_exited.connect(set_focus.bind(false, client))
	window.focus_entered.connect(set_focus.bind(true, client))
	set_focus(window.has_focus(), client)


func set_focus(focused: bool, client: Client) -> void:
	active = focused
	Engine.max_fps = PLAY_FPS if focused else BACKGROUND_FPS
	_held.clear()
	_chord.clear()
	_single.clear()
	_triggers.clear()
	_zoom.clear()
	if not focused:
		client.clear_keys()
	else:
		guard_sticks()


# Held sticks must return to neutral before they can drive a newly focused map.
func guard_sticks() -> void:
	_blocked_axes.clear()
	for device in Input.get_connected_joypads():
		for axis in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y, JOY_AXIS_RIGHT_X, JOY_AXIS_RIGHT_Y, JOY_AXIS_TRIGGER_RIGHT, JOY_AXIS_TRIGGER_LEFT]:
			if absf(Input.get_joy_axis(device, axis)) > Client.STICK_DEAD_ZONE:
				_blocked_axes[Vector2i(device, axis)] = true


func allows(event: InputEvent) -> bool:
	if not active:
		return false
	if event is InputEventJoypadMotion:
		var id := Vector2i(event.device, event.axis)
		if _blocked_axes.has(id):
			if absf(event.axis_value) <= Client.STICK_DEAD_ZONE:
				_blocked_axes.erase(id)
			return false
	return true


# Track each analog trigger until it returns to rest. Holding a trigger across a
# menu transition must not trigger a second camera change.
func camera_motion(event: InputEventJoypadMotion, enabled: bool) -> String:
	if event.axis == JOY_AXIS_RIGHT_Y:
		_zoom.erase(event.device)
		if enabled and absf(event.axis_value) > Client.STICK_DEAD_ZONE:
			var amount := inverse_lerp(Client.STICK_DEAD_ZONE, 1.0, absf(event.axis_value))
			_zoom[event.device] = signf(event.axis_value) * amount
		return "consumed" if enabled else ""
	if event.axis not in [JOY_AXIS_TRIGGER_LEFT, JOY_AXIS_TRIGGER_RIGHT]:
		return ""
	var id := Vector2i(event.device, event.axis)
	if event.axis_value <= Client.STICK_DEAD_ZONE:
		var owned: bool = _triggers.get(id, false)
		_triggers.erase(id)
		return "consumed" if owned else ""
	if not _triggers.has(id):
		if not enabled:
			_triggers[id] = false
		elif event.axis_value >= 0.55:
			_triggers[id] = true
			return "cycle" if event.axis == JOY_AXIS_TRIGGER_LEFT else "reset"
	return "consumed" if _triggers.get(id, enabled) else ""


func zoom_axis(enabled: bool) -> float:
	if not enabled:
		_zoom.clear()
	var axis := 0.0
	for value: float in _zoom.values():
		axis += value
	return clampf(axis, -1.0, 1.0)


func clear_device(device: int, _attached: bool) -> void:
	_zoom.erase(device)
	for trigger in [JOY_AXIS_TRIGGER_LEFT, JOY_AXIS_TRIGGER_RIGHT]:
		_triggers.erase(Vector2i(device, trigger))
	_held.erase(device)
	_chord.erase(device)
	_single.erase(device)
	for id: Vector2i in _blocked_axes.keys():
		if id.x == device:
			_blocked_axes.erase(id)


func cancel_singles() -> void:
	_single.clear()


# A tap is dispatched on release. A chord consumes both releases, in either order.
func shortcut(event: InputEventJoypadButton, modal: bool) -> String:
	if event.button_index not in [JOY_BUTTON_BACK, JOY_BUTTON_START]:
		return ""
	var device := event.device
	var mask: int = _held.get(device, 0)
	var singles: int = _single.get(device, 0)
	var bit := 1 if event.button_index == JOY_BUTTON_BACK else 2
	if event.pressed:
		if not modal:
			_single[device] = singles | bit
		mask |= bit
		_held[device] = mask
		if mask == 3 and not _chord.has(device):
			_chord[device] = true
			return "warp"
	else:
		mask &= ~bit
		_held[device] = mask
		_single[device] = singles & ~bit
		if _chord.has(device):
			if mask == 0:
				_chord.erase(device)
		elif (singles & bit) != 0 and not modal:
			return "classic" if event.button_index == JOY_BUTTON_BACK else "menu"
	return "consumed"
