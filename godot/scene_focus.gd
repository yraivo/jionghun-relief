extends RefCounted

const Daylight = preload("res://daylight.gd")

# Stops of falloff at the edge of the lit area, ordered day / dusk / night.
var stops := Vector3.ZERO
var passages: ImageTexture
var last_view := Vector4.INF
var origin := Vector4.ZERO


func bind(settings: Dictionary, daylight: Daylight) -> void:
	var world := daylight.world
	last_view = Vector4.INF
	stops = Vector3.ZERO
	if not settings.is_empty() and not daylight.black_stage and daylight.tower == null \
			and not world.layout.get("sky_void", world.rules.get("sky_void", false)):
		var levels: Array = settings["interior" if daylight.indoor else "exterior"]
		levels = settings.get("tilesets", {}).get(str(int(world.map["tileset"]["id"])), levels)
		levels = settings.get("maps", {}).get(str(int(world.map["map_id"])), levels)
		stops = Vector3(levels[0], levels[1], levels[2])
	if not stops.is_zero_approx():
		passages = passage_field(world.map)
		RenderingServer.global_shader_parameter_set("focus_passages", passages)


# The export contains triggers, not event scripts. Protect stationary touch
# events including invisible thresholds. One byte per tile, padded so that
# clamped samples on scenery beyond the map don't extend an opening.
static func passage_field(data: Dictionary) -> ImageTexture:
	var field := Image.create_empty(int(data.width) + 4, int(data.height) + 4, false, Image.FORMAT_R8)
	var bounds := Rect2i(0, 0, data.width, data.height)
	for event: Dictionary in data.events:
		var cell := Vector2i(event.x, event.y)
		if not bounds.has_point(cell):
			continue
		for page: Dictionary in event.pages:
			if page.get("trigger", -1) != 1 or page.get("move_type", 0) != 0:
				continue
			for y in range(-1, 2):
				for x in range(-1, 2):
					var at := cell + Vector2i(x + 2, y + 2)
					var weight := 1.0 if x == 0 and y == 0 else (0.50 if x * y == 0 else 0.25)
					if field.get_pixelv(at).r < weight:
						field.set_pixelv(at, Color(weight, 0, 0))
			break
	return ImageTexture.create_from_image(field)


func update(daylight: Daylight, foot: Vector3, yaw: float, pitch: float, half_height: float, visible: bool) -> void:
	if not visible or stops.is_zero_approx() or daylight.panorama_visible:
		if origin != Vector4.ZERO:
			origin = Vector4.ZERO
			last_view = Vector4.INF
			RenderingServer.global_shader_parameter_set(&"focus_origin", origin)
		return
	# Only the origin moves during an ordinary walk. A stationary view
	# needs no global uniform writes, even with animated weather.
	var view := Vector4(yaw, pitch, half_height, daylight.current["night_amount"])
	if view != last_view:
		last_view = view
		update_view(yaw, pitch, half_height, view.w)
	elif Vector3(origin.x, origin.y, origin.z) == foot:
		return
	origin = Vector4(foot.x, foot.y, foot.z, origin.w)
	RenderingServer.global_shader_parameter_set(&"focus_origin", origin)


func update_view(yaw: float, pitch: float, half_height: float, night: float) -> void:
	# Follow the same continuous blend as the sun, including interrupted fades.
	var day_weight := 1.0 - clampf(night / 0.42, 0.0, 1.0)
	var night_weight := clampf((night - 0.42) / 0.58, 0.0, 1.0)
	var dusk_weight := 1.0 - day_weight - night_weight
	var amount := stops.dot(Vector3(day_weight, dusk_weight, night_weight))
	amount *= 1.0 - 0.80 * smoothstep(deg_to_rad(41.0), deg_to_rad(57.0), pitch)
	# Higher absorption in red at noon and night, in green at sunset.
	var absorption := Vector3(1.19, 1.0, 0.87) * day_weight + Vector3(0.99, 1.12, 0.78) * dusk_weight \
		+ Vector3(1.14, 1.02, 0.79) * night_weight
	var scale := 1.0 / clampf(half_height, 4.4, 8.0)
	origin.w = amount
	RenderingServer.global_shader_parameter_set(&"focus_axis", Vector2(sin(yaw), cos(yaw)) * scale)
	RenderingServer.global_shader_parameter_set(&"focus_absorption", absorption)
