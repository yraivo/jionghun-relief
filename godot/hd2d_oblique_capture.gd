extends SceneTree
## Forward+ audit entry point. Normal map captures reuse Main's camera and lens.

const Main = preload("res://main.gd")
const World = preload("res://world_builder.gd")
const XP = preload("res://xp_assets.gd")
const Daylight = preload("res://daylight.gd")
const Battle = preload("res://hd2d_battle_ui.gd")
const Overlay = preload("res://rgss_overlay.gd")
const Walker = preload("res://walker.gd")
const CLEAR_TRANSMITTANCE := 0.90
const VISIBILITY_SIZE := Vector2i(640, 360)

const ALBEDO_SHADER := """
shader_type spatial;
render_mode unshaded, fog_disabled, cull_disabled, shadows_disabled;
uniform sampler2D tiles : source_color, filter_nearest, repeat_disable;
uniform bool textured;
uniform mat4 shear;

void vertex() {
	POSITION = shear * MODEL_MATRIX * vec4(VERTEX, 1.0);
}

void fragment() {
	vec4 pixel = textured ? texture(tiles, UV) : COLOR;
	if (textured && pixel.a < 0.5) {
		discard;
	}
	ALBEDO = pixel.rgb;
}
"""

const DIAGNOSTIC_UNIFORMS := """
uniform int audit_object;
uniform float audit_floor;
uniform bool audit_height;
uniform float audit_density;
uniform bool audit_reference;
uniform vec2 audit_origin;
uniform vec2 audit_map_min;
uniform vec2 audit_map_max;
uniform vec2 audit_range;
"""

const DIAGNOSTIC_FRAGMENT := """
	vec3 point = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	if (audit_height) {
		float dy = point.y - audit_floor;
		// RGBA16F stores unsigned magnitudes and exact small integer tags.
		// A black background has tag 0. The low bit of the tag carries the sign.
		ALBEDO = vec3(abs(dy), float(audit_object & 1023),
			float(1 + 2 * (audit_object >> 10) + int(dy < 0.0)));
	} else {
		vec2 cell = floor(point.xz - audit_origin);
		vec2 outside = point.xz - clamp(point.xz, audit_map_min, audit_map_max);
		float boundary = audit_range.y > audit_range.x ?
			smoothstep(audit_range.x, audit_range.y, length(outside)) : 0.0;
		float transmittance = (1.0 - boundary) * exp(-audit_density * length(VERTEX));
		ALBEDO = vec3(cell + vec2(512.0), audit_reference ? 1.0 : transmittance);
	}
}
"""

const FOG_SHADER := """
shader_type canvas_item;
uniform sampler2D fog_texture : filter_linear, repeat_enable;
uniform float zoom = 1.0;
uniform float opacity = 0.0;
uniform float hue = 0.0;
uniform vec2 offset;
uniform vec4 tone;
void fragment() {
	vec4 pixel = texture(fog_texture, UV * vec2(2.0, 1.125) / zoom + offset);
	vec3 axis = vec3(0.57735027);
	vec3 rotated = pixel.rgb * cos(hue) + cross(axis, pixel.rgb) * sin(hue)
		+ axis * dot(axis, pixel.rgb) * (1.0 - cos(hue));
	rotated = mix(rotated, vec3(dot(rotated, vec3(0.299, 0.587, 0.114))), tone.a);
	COLOR = vec4(rotated + tone.rgb, pixel.a * opacity);
}
"""


class MapCapture extends Main:
	var probe: SceneTree
	var results := {}
	var framing := {}
	var player_pixels := {}
	var saves: Array[int] = []
	var capture_fog: ColorRect
	var classic_preview: TextureRect
	var canvas_background: ColorRect
	var audit_job := {}
	var locked_shaders := {}
	var shader_swaps: Array[Dictionary] = []
	var water_swaps: Array[Dictionary] = []
	var original_fog: bool
	var floor_y := 0.0

	func _ready() -> void:
		var workspace := ProjectSettings.globalize_path("res://").simplify_path().trim_suffix("/").get_base_dir()
		var options := probe.options as Dictionary
		game_dir = normalize_path(options["--game-dir"], workspace)
		export_dir = normalize_path(options["--export-dir"], workspace)
		pack_dir = normalize_path(options["--pack-dir"], workspace)
		capture_dir = normalize_path(options["--capture-dir"], workspace)
		capture_mode = true
		get_window().borderless = true
		get_window().unresizable = true
		get_window().size = CAPTURE_SIZE
		pack = XP.read_json(pack_dir.path_join("pack.json"))
		player = XP.read_json(export_dir.path_join("player.json"), true)
		camera.near = 0.1
		camera.far = CAMERA_FAR_DISTANCE
		camera.attributes = lens
		lens.dof_blur_far_enabled = true
		lens.dof_blur_near_enabled = true
		add_child(camera)
		camera.make_current()
		build_hud(false)
		overlay = Overlay.new()
		add_child(overlay)
		overlay.setup(game_dir)
		overlay.show_classic(false)
		battle_ui = Battle.new()
		add_child(battle_ui)
		battle_ui.setup(game_dir, export_dir, overlay.font)
		var background_layer := CanvasLayer.new()
		background_layer.layer = 1
		add_child(background_layer)
		canvas_background = ColorRect.new()
		canvas_background.color = Color.BLACK
		background_layer.add_child(canvas_background)
		canvas_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		classic_preview = TextureRect.new()
		classic_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		classic_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		classic_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		background_layer.add_child(classic_preview)
		classic_preview.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		await capture_all()

	func capture_all() -> void:
		var tasks: Array = audit_job.get("captures", pack.get("captures", []))
		var columns := {}
		var measurements := {}
		for capture: Dictionary in tasks:
			var filename := str(capture["file"])
			if not probe.safe_file(filename):
				fail("Invalid capture file: " + filename)
				return
			var kind := str(capture.get("kind", "map"))
			if kind == "map":
				if not prepare_map(capture):
					fail("Could not prepare " + filename)
					return
			else:
				if not prepare_canvas(capture):
					fail("Could not prepare " + filename)
					return
			if bool(capture.get("measure_player", false)):
				if not await survey_frame(filename, int(capture.get("settle_frames", 5)), capture.get("near", [])):
					return
			elif not await save_frame(filename, int(capture.get("settle_frames", 5))):
				return
			if kind == "map":
				var target := camera.position - camera.basis.z * camera_distance
				var record := {"actual_cell": [walker.cell.x, walker.cell.y] if walker.figure.visible else null,
					"actual_distance": camera_distance, "actual_fov": camera.fov,
					"anchor_mode": capture.get("anchor_mode", "preview"),
					"yaw": rad_to_deg(atan2(camera.basis.z.x, camera.basis.z.z)),
					"pitch": rad_to_deg(asin(camera.basis.z.y)),
					"blur_amount": lens.dof_blur_amount, "blur_near_distance": lens.dof_blur_near_distance,
					"blur_far_distance": lens.dof_blur_far_distance, "dof_enabled": lens.dof_blur_far_enabled,
					"camera_position": probe.xyz(camera.position), "target": probe.xyz(target),
					"projection": "orthogonal" if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else "perspective",
					"panorama_visible": daylight.panorama_visible, "fog_enabled": daylight.environment.fog_enabled,
					"boundary_fog_visible": daylight.boundary_fog != null and daylight.boundary_fog.visible}
				if room_masked:
					record["active_room"] = room_partition.active_room
				if capture.has("macro"):
					if not await record_macro(capture["macro"], record):
						fail("Could not write height evidence for " + filename)
						return
				framing[filename] = record
			if bool(capture.get("measure_columns", false)):
				var visible: Dictionary = await probe.visible_columns(world, camera, daylight)
				if capture.get("calibration", false):
					measurements[filename] = probe.visibility_summary(visible, false)
				else:
					probe.merge_visibility(columns, map_id, visible)
			if capture.get("lock_time", false):
				unlock_shot()
		for id in columns:
			results[id] = probe.visibility_summary(columns[id], true)
		for task in saves:
			WorkerThreadPool.wait_for_task_completion(task)
		if not player_pixels.is_empty() and not probe.write_json("player.json", player_pixels):
			fail("Could not write player visibility")
			return
		if not probe.write_json("visibility.json", {"maps": results, "shots": measurements}) \
				or not probe.write_json("framing.json", framing):
			fail("Could not write capture measurements")
			return
		get_tree().quit()

	# One readback serves both the picture and the player count. PNG encoding
	# runs on worker threads because it costs more than drawing the frame.
	func survey_frame(filename: String, settle_frames: int, near: Array) -> bool:
		for index in settle_frames:
			await RenderingServer.frame_post_draw
		var image := get_viewport().get_texture().get_image()
		if image == null or image.get_size() != CAPTURE_SIZE:
			fail("The viewport did not render " + filename)
			return false
		if walker.figure.visible:
			player_pixels[filename] = await measure_player(image)
			if not near.is_empty():
				player_pixels[filename]["floor"] = await measure_floor(near)
		image.convert(Image.FORMAT_RGB8)
		var path := capture_dir.path_join(filename)
		if saves.size() >= 12:
			WorkerThreadPool.wait_for_task_completion(saves.pop_front())
		saves.append(WorkerThreadPool.add_task(func() -> void:
			if image.save_png(path) != OK:
				printerr("ERROR: Could not write " + path)))
		return true

	# Count screen pixels the player actually owns: draw once more without the
	# sprite and compare inside its projected box. `visible` stays true so the
	# production cutaway around the player does not switch off.
	func measure_player(before: Image) -> Dictionary:
		var foot := walker.position
		var head := foot + Vector3.UP * (walker.figure.position.y * 2.0 + 0.031)
		var a := camera.unproject_position(foot)
		var b := camera.unproject_position(head)
		var height := absf(a.y - b.y)
		var box := Rect2i(Vector2i(int(minf(a.x, b.x) - height * 0.45), int(b.y)),
			Vector2i(int(height * 0.9), int(height))).intersection(Rect2i(Vector2i.ZERO, CAPTURE_SIZE))
		var result := {"height": height, "box": [box.position.x, box.position.y, box.size.x, box.size.y], "pixels": 0}
		if not box.has_area():
			return result
		var figure_layers := walker.figure.layers
		var contact_layers := walker.contact.layers
		walker.figure.layers = 0
		walker.contact.layers = 0
		for index in 2:
			await RenderingServer.frame_post_draw
		var after := get_viewport().get_texture().get_image()
		walker.figure.layers = figure_layers
		walker.contact.layers = contact_layers
		var count := 0
		for y in range(box.position.y, box.end.y):
			for x in range(box.position.x, box.end.x):
				var p := before.get_pixel(x, y)
				var q := after.get_pixel(x, y)
				if absf(p.r - q.r) + absf(p.g - q.g) + absf(p.b - q.b) > 0.12:
					count += 1
		result["pixels"] = count
		return result

	# Share of the nearby walkable floor that is really on screen. The cutaway
	# keeps the player visible even when a tree covers every path around them.
	func measure_floor(cells: Array) -> Variant:
		var mesh := PlaneMesh.new()
		mesh.size = Vector2(0.7, 0.7)
		var paint := StandardMaterial3D.new()
		paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		paint.albedo_color = Color(1.0, 0.0, 1.0)
		paint.disable_fog = true
		paint.disable_receive_shadows = true
		mesh.material = paint
		var marks := MultiMesh.new()
		marks.transform_format = MultiMesh.TRANSFORM_3D
		marks.mesh = mesh
		marks.instance_count = cells.size()
		var region := Rect2()
		for index in cells.size():
			var point := world.actor_surface_point(Vector2(XP.grid(cells[index])) + Vector2(0.5, 0.5)) + Vector3.UP * 0.05
			marks.set_instance_transform(index, Transform3D(Basis(), point))
			for corner: Vector3 in [Vector3(-0.35, 0, -0.35), Vector3(0.35, 0, -0.35), Vector3(-0.35, 0, 0.35), Vector3(0.35, 0, 0.35)]:
				var at := Rect2(camera.unproject_position(point + corner), Vector2.ONE)
				region = at if not region.has_area() else region.merge(at)
		var box := Rect2i(region).intersection(Rect2i(Vector2i.ZERO, CAPTURE_SIZE))
		if not box.has_area():
			return null
		var painted := MultiMeshInstance3D.new()
		painted.multimesh = marks
		painted.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		world.add_child(painted)
		var frames: Array[Image] = []
		for pass_index in 3:
			painted.visible = pass_index > 0
			paint.no_depth_test = pass_index == 2
			for index in 2:
				await RenderingServer.frame_post_draw
			frames.append(get_viewport().get_texture().get_image())
		painted.queue_free()
		var shown := 0
		var total := 0
		for y in range(box.position.y, box.end.y, 2):
			for x in range(box.position.x, box.end.x, 2):
				var plain := frames[0].get_pixel(x, y)
				if magenta_gain(plain, frames[2].get_pixel(x, y)) > 0.12:
					total += 1
					if magenta_gain(plain, frames[1].get_pixel(x, y)) > 0.12:
						shown += 1
		return snappedf(float(shown) / total, 0.001) if total > 0 else null

	static func magenta_gain(plain: Color, painted: Color) -> float:
		return (painted.r + painted.b) * 0.5 - painted.g - (plain.r + plain.b) * 0.5 + plain.g

	func prepare_map(capture: Dictionary) -> bool:
		var id := int(capture["map_id"])
		time_state = Daylight.STATES.find(capture["state"])
		if time_state < 0 or (map_id != id and not load_map(id)):
			return false
		capture_unclamped = bool(capture.get("unclamped_camera", false))
		capture_camera = capture.get("camera", {}).duplicate()
		camera.projection = Camera3D.PROJECTION_ORTHOGONAL if capture.has("ortho_size") else Camera3D.PROJECTION_PERSPECTIVE
		if capture.has("ortho_size"):
			camera.size = float(capture["ortho_size"])
		shot = pack["camera"].duplicate()
		shot.merge(layout["camera"], true)
		follow_offset = Vector3.ZERO
		ready_to_walk = true
		world.show()
		daylight.show()
		walker.show()
		walker.figure.visible = capture.get("cell") != null
		walker.contact.visible = walker.figure.visible
		if walker.figure.visible:
			walker.teleport(XP.grid(capture["cell"]))
			if not capture_camera.has("target") and not Walker.is_karin(world):
				follow_offset = live_preview_target() - XP.vec3(shot["target"])
		elif capture.has("spectator_cell"):
			var center := Vector2(XP.grid(capture["spectator_cell"])) + Vector2(0.5, 0.5)
			capture_camera["target"] = probe.xyz(world.actor_surface_point(center) + Vector3.UP * 0.54)
		if capture.has("macro"):
			var spec: Dictionary = capture["macro"]
			var center := Vector2(XP.grid(spec["floor_cell"])) + Vector2(0.5, 0.5)
			floor_y = world.actor_surface_point(center).y
			var box: Array = spec["box"]
			var target_y := floor_y + 1.0
			if spec.has("profile"):
				var line: Array = spec["profile"]
				var start := world.actor_surface_point(Vector2(line[0][0], line[0][1])).y
				var finish := world.actor_surface_point(Vector2(line[1][0], line[1][1])).y
				if absf(start - finish) > 6.0:
					# The tall discontinuity needs a steeper matched pair to fit in 720 px.
					target_y = (start + finish) * 0.5
					capture_camera["pitch"] = maxf(float(capture_camera["pitch"]), 63.0)
			capture_camera["target"] = [(box[0] + box[2]) * 0.5, target_y, (box[1] + box[3]) * 0.5]
		if overlay != null:
			canvas_background.hide()
			classic_preview.hide()
			overlay.clear_map_pictures()
			battle_ui.show_native(false)
			configure_screen(capture)
		if capture.has("panorama"):
			world.set_meta("rgss_panorama", capture["panorama"])
		elif world.has_meta("rgss_panorama"):
			world.remove_meta("rgss_panorama")
		if capture.get("lock_time", false):
			daylight.elapsed = 0.0
		daylight.set_state(time_state, true)
		daylight.advance(0.0)
		place_camera()
		update_room_visibility()
		if capture.get("lock_time", false):
			lock_shot(bool(capture.get("fog_off", false)))
		return true

	func lock_shot(fog_off: bool) -> void:
		set_process(false)
		lens.dof_blur_near_enabled = false
		lens.dof_blur_far_enabled = false
		var time_token := RegEx.create_from_string("\\bTIME\\b")
		var seen := {}
		for visual: GeometryInstance3D in probe.map_visuals(world):
			for source: Material in probe.visual_materials(visual):
				if not source is ShaderMaterial or seen.has(source) or source.shader == null:
					continue
				seen[source] = true
				if source.shader.code.contains("TIME"):
					var original: Shader = source.shader
					if not locked_shaders.has(original):
						var frozen_shader := Shader.new()
						frozen_shader.code = time_token.sub(original.code, "0.0", true)
						locked_shaders[original] = frozen_shader
					shader_swaps.append({"material": source, "shader": original})
					source.shader = locked_shaders[original]
				if fog_off and source.shader.code.contains("water_mask("):
					water_swaps.append({"material": source, "size": source.get_shader_parameter("map_size")})
					source.set_shader_parameter("map_size", Vector2.ZERO)
		original_fog = daylight.environment.fog_enabled
		if fog_off:
			daylight.environment.fog_enabled = false
			if daylight.boundary_fog != null:
				daylight.boundary_fog.hide()

	func unlock_shot() -> void:
		for entry in shader_swaps:
			entry["material"].shader = entry["shader"]
		shader_swaps.clear()
		for entry in water_swaps:
			entry["material"].set_shader_parameter("map_size", entry["size"])
		water_swaps.clear()
		daylight.environment.fog_enabled = original_fog
		if daylight.boundary_fog != null:
			daylight.boundary_fog.visible = not daylight.panorama_visible
		lens.dof_blur_near_enabled = true
		lens.dof_blur_far_enabled = true
		set_process(true)

	func record_macro(spec: Dictionary, record: Dictionary) -> bool:
		var box: Array = spec["box"]
		var bounds := AABB(Vector3(box[0], floor_y - 1.15, box[1]),
			Vector3(box[2] - box[0], 5.0, box[3] - box[1]))
		var feet := []
		var event_ids: Array = spec.get("event_ids", []).map(func(value: Variant) -> int: return int(value))
		for visual: GeometryInstance3D in probe.map_visuals(world):
			var event_id: int = probe.visual_event_id(visual)
			if event_id < 0 or not event_id in event_ids:
				continue
			var sprite_bounds := visual.get_aabb()
			bounds = bounds.merge(visual.global_transform * sprite_bounds)
			var foot := visual.to_global(Vector3(0, sprite_bounds.position.y, 0))
			feet.append({"event_id": event_id, "x_z_delta_y": [foot.x, foot.z, foot.y - floor_y]})
		var samples := []
		if spec.has("profile"):
			samples = probe.stair_profile(world, spec["profile"], floor_y)
			for sample: Dictionary in samples:
				bounds = bounds.expand(Vector3(sample["xz"][0], floor_y + sample["actor_dy"], sample["xz"][1]))
		var crop: Dictionary = probe.projected_crop(camera, bounds)
		record["crop_px"] = crop["box"]
		record["crop_clipped"] = crop["clipped"]
		record["floor_y"] = floor_y
		record["floor_cell"] = spec["floor_cell"]
		record["pixels_per_world_unit"] = CAPTURE_SIZE.y / camera.size
		record["minimum_ground_pixels_per_tile"] = CAPTURE_SIZE.y / camera.size * absf(camera.basis.z.y)
		record["ortho_size"] = camera.size
		if spec.has("height_file"):
			var evidence: Dictionary = await probe.height_evidence(world, camera, daylight, floor_y, spec["height_file"])
			if evidence.is_empty():
				return false
			evidence["profile"] = samples
			evidence["event_feet"] = feet
			record["elevation"] = evidence
		return true

	func live_preview_target() -> Vector3:
		# Same target policy as Main.live_follow_position().
		var extent := Vector2(world.size)
		var inset := (extent * 0.11).min(Vector2(1.45, 1.8))
		var aim := Vector2(walker.position.x, walker.position.z).clamp(inset, extent - inset)
		return Vector3(aim.x, walker.position.y + maxf(0.54, walker.figure.position.y), aim.y)

	func configure_screen(capture: Dictionary) -> void:
		overlay.update_screen({"tone": capture.get("tone", [0, 0, 0, 0]), "flash": [0, 0, 0, 0],
			"brightness": 255, "weather_type": 0, "weather_max": 0}, 0.0)
		if capture_fog != null:
			capture_fog.hide()
		var fog: Dictionary = capture.get("fog", {})
		if fog.is_empty() or str(fog["name"]).is_empty():
			return
		var image: Image = overlay.toast_assets.named_image("Fogs", fog["name"])
		if image == null:
			return
		if capture_fog == null:
			var layer := CanvasLayer.new()
			layer.layer = 2
			add_child(layer)
			capture_fog = ColorRect.new()
			capture_fog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			layer.add_child(capture_fog)
		var material := ShaderMaterial.new()
		var shader := Shader.new()
		var blend := int(fog.get("blend", 0))
		var render_mode := ["blend_mix", "blend_add", "blend_sub"][clampi(blend, 0, 2)] as String
		shader.code = FOG_SHADER.replace("shader_type canvas_item;", "shader_type canvas_item;\nrender_mode %s;" % render_mode)
		material.shader = shader
		material.set_shader_parameter("fog_texture", ImageTexture.create_from_image(image))
		material.set_shader_parameter("zoom", maxf(0.01, float(fog.get("zoom", 100)) / 100.0))
		material.set_shader_parameter("opacity", float(fog.get("opacity", 64)) / 255.0)
		material.set_shader_parameter("hue", deg_to_rad(float(fog.get("hue", 0))))
		material.set_shader_parameter("tone", Overlay.tone(fog.get("tone", [0, 0, 0, 0])))
		material.set_shader_parameter("offset", Vector2(float(fog.get("sx", 0)), float(fog.get("sy", 0))) / 256.0)
		capture_fog.material = material
		capture_fog.show()

	func prepare_canvas(capture: Dictionary) -> bool:
		ready_to_walk = false
		canvas_background.show()
		classic_preview.hide()
		if world != null:
			world.hide()
			walker.hide()
			daylight.hide()
		configure_screen({})
		overlay.clear_map_pictures()
		battle_ui.observe({})
		battle_ui.show_native(false)
		if capture["kind"] == "battle":
			battle_ui.observe({"seq": 1, "fps": 40, "battle": capture["battle"]})
			battle_ui.show_native(true)
		elif capture["kind"] == "pictures":
			overlay.update_pictures(capture["pictures"])
		elif capture["kind"] == "classic_canvas":
			var filename := str(capture["image"])
			if not probe.safe_file(filename):
				return false
			var image := Image.load_from_file(capture_dir.path_join(filename))
			if image == null:
				return false
			classic_preview.texture = ImageTexture.create_from_image(image)
			classic_preview.show()
		else:
			return false
		return true


var options := {}
var output_dir: String
var shader: Shader
var diagnostic_shaders := {}


func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() % 2:
		abort("Incomplete audit arguments")
		return
	for index in range(0, args.size(), 2):
		options[args[index]] = args[index + 1]
	var workspace := ProjectSettings.globalize_path("res://").simplify_path().trim_suffix("/").get_base_dir()
	for key in ["--game-dir", "--export-dir", "--pack-dir", "--capture-dir"]:
		if not options.has(key):
			abort("Missing " + key)
			return
		options[key] = Main.normalize_path(options[key], workspace)
	output_dir = options["--capture-dir"]
	if not output_dir.begins_with(workspace.path_join("out") + "/") or Main.linked_output(workspace, output_dir):
		abort("Audit output must be a local directory under out/")
		return
	if RenderingServer.get_current_rendering_method() != "forward_plus" or RenderingServer.get_rendering_device() == null:
		abort("Audit capture requires a Forward+ rendering device")
		return
	shader = Shader.new()
	shader.code = ALBEDO_SHADER
	var job := XP.read_json(options["--job"]) if options.has("--job") else {}
	if options.has("--job") and job.is_empty():
		abort("Empty audit job")
		return
	if job.has("oblique_maps"):
		await run_oblique(job["oblique_maps"])
	else:
		var main := MapCapture.new()
		main.probe = self
		main.audit_job = job
		root.add_child(main)


func abort(message: String) -> void:
	printerr(message)
	quit(1)


func safe_file(filename: String) -> bool:
	var dir := DirAccess.open(output_dir)
	return dir != null and filename == filename.validate_filename() and not dir.is_link(filename)


func write_json(filename: String, data: Variant) -> bool:
	if not safe_file(filename):
		return false
	var file := FileAccess.open(output_dir.path_join(filename), FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(data) + "\n")
	return true


static func xyz(point: Vector3) -> Array:
	return [point.x, point.y, point.z]


func probe_viewport(dimensions: Vector2i) -> SubViewport:
	var view := SubViewport.new()
	view.size = dimensions
	view.own_world_3d = true
	view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var camera := Camera3D.new()
	camera.environment = Environment.new()
	camera.environment.background_mode = Environment.BG_COLOR
	camera.environment.background_color = Color.BLACK
	view.add_child(camera)
	root.add_child(view)
	camera.make_current()
	return view


func batch_sources(stage: World) -> Array:
	var sources := []
	var texture: Texture2D
	for child in stage.get_children():
		if child is MeshInstance3D and child.mesh != null and child.mesh.get_surface_count() > 0:
			var material: Material = child.mesh.surface_get_material(0)
			if material is StandardMaterial3D:
				texture = material.albedo_texture
				break
	if texture == null and not stage.surface_materials.is_empty():
		texture = stage.surface_materials[0].get_shader_parameter("tiles")
	sources.append_array([
		[stage.ground, stage.atlas, texture], [stage.solid, stage.atlas, texture],
		[stage.volumes, stage.atlas, null], [stage.peek_batch, stage.atlas, texture],
	])
	for group: Dictionary in stage.water_groups.values():
		sources.append([group["batch"], group["atlas"], group["material"].get_shader_parameter("tiles")])
	return sources


func oblique_foliage(stage: World) -> Array:
	var sources := []
	if stage.foliage_stamps.is_empty():
		return sources
	var texture: Texture2D = stage.surface_materials[0].get_shader_parameter("tiles")
	for stamp: Dictionary in stage.foliage_stamps.values():
		sources.append([stamp["batch"], stage.atlas, texture, stamp["pivot"]])
	return sources


func add_oblique_meshes(view: SubViewport, stage: World, sources: Array) -> Array[ShaderMaterial]:
	var materials: Array[ShaderMaterial] = []
	for index in range(sources.size()):
		var source: Array = sources[index]
		var batch: World.Meshes.Batch = source[0]
		if batch.indices.is_empty():
			continue
		var material := ShaderMaterial.new()
		material.shader = shader
		material.set_shader_parameter("textured", source[2] != null)
		if source[2] != null:
			material.set_shader_parameter("tiles", source[2])
		var indices := PackedInt32Array()
		var vertices := batch.vertices
		if source.size() > 3:
			vertices = vertices.duplicate()
			var pivot: Vector3 = source[3]
			for vertex in range(vertices.size()):
				vertices[vertex] += pivot
		for offset in range(0, batch.indices.size(), 3):
			var a := batch.indices[offset]
			var b := batch.indices[offset + 1]
			var c := batch.indices[offset + 2]
			var center := (vertices[a] + vertices[b] + vertices[c]) / 3.0
			if center.x >= 0 and center.z >= 0 and center.x <= stage.size.x and center.z <= stage.size.y:
				indices.append_array(PackedInt32Array([a, b, c]))
		if indices.is_empty():
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_COLOR] = batch.colors
		arrays[Mesh.ARRAY_TEX_UV] = batch.coords
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var node := MeshInstance3D.new()
		node.mesh = mesh
		node.material_override = material
		# CPU still uses Camera3D's frustum when the shader supplies POSITION.
		node.extra_cull_margin = 16384.0
		view.add_child(node)
		materials.append(material)
	return materials


func frame(view: SubViewport) -> Image:
	view.render_target_update_mode = SubViewport.UPDATE_ONCE
	await process_frame
	await RenderingServer.frame_post_draw
	return view.get_texture().get_image()


func map_visuals(parent: Node) -> Array[GeometryInstance3D]:
	var result: Array[GeometryInstance3D] = []
	for child in parent.get_children():
		if child is Node3D and not child.is_visible_in_tree():
			continue
		if child is MeshInstance3D or child is Sprite3D:
			result.append(child)
		result.append_array(map_visuals(child))
	return result


func visual_materials(visual: GeometryInstance3D) -> Array[Material]:
	if visual is Sprite3D:
		return [visual.material_override]
	var mesh := visual as MeshInstance3D
	var result: Array[Material] = []
	if mesh.mesh != null:
		for index in range(mesh.mesh.get_surface_count()):
			result.append(mesh.get_active_material(index))
	return result


func visual_event_id(visual: GeometryInstance3D) -> int:
	if visual.has_meta("event_id"):
		return int(visual.get_meta("event_id"))
	var event := str(visual.name).trim_prefix("Event")
	return int(event) if visual is Sprite3D and event.is_valid_int() else -1


func diagnostic_shader(source: Material) -> Shader:
	var prefix: String
	var test: String
	var cull := "cull_disabled"
	var key: Variant = "standard"
	if source is ShaderMaterial and source.shader != null:
		key = source.shader
		if diagnostic_shaders.has(key):
			return diagnostic_shaders[key]
		var code: String = source.shader.code
		var fragment := "void fragment() {"
		var offset := code.find(fragment)
		if offset < 0:
			return null
		prefix = code.left(offset)
		if code.contains("uniform bool peek_enabled"):
			# Keep the production vertex displacement, alpha test and cutaway.
			var start := offset + fragment.length()
			test = code.substr(start, code.find("float facing_up", start) - start)
		elif code.contains("float water_mask("):
			test = """
				vec4 pixel = texelFetch(tiles, ivec2(floor(water_texel(UV))), 0);
				if (pixel.a < 0.5 || (painted_pool > 0 && water_mask(pixel.rgb) < 0.15)) {
					discard;
				}
			"""
		elif code.contains("uniform sampler2D sprite_sheet"):
			if not code.contains("ALPHA_SCISSOR_THRESHOLD"):
				return null
			test = "if (texture(sprite_sheet, UV).a * COLOR.a < 0.45) { discard; }"
		else:
			return null
		var mode_start := prefix.find("render_mode") + "render_mode".length()
		var modes := prefix.substr(mode_start, prefix.find(";", mode_start) - mode_start)
		for mode in ["cull_front", "cull_back", "cull_disabled"]:
			if modes.contains(mode):
				cull = mode
		prefix = prefix.erase(0, prefix.find(";", mode_start) + 1)
	elif source is BaseMaterial3D:
		cull = ["cull_back", "cull_front", "cull_disabled"][source.cull_mode]
		key = cull
		if diagnostic_shaders.has(key):
			return diagnostic_shaders[key]
		prefix = """
			uniform sampler2D audit_texture : filter_nearest, repeat_disable, hint_default_white;
			uniform float audit_alpha;
			uniform float audit_scissor;
			uniform bool audit_vertex_alpha;
			uniform vec2 audit_uv_scale;
			uniform vec2 audit_uv_offset;
		"""
		test = """
			float a = texture(audit_texture, UV * audit_uv_scale + audit_uv_offset).a * audit_alpha;
			if (a * (audit_vertex_alpha ? COLOR.a : 1.0) < audit_scissor) { discard; }
		"""
	else:
		return null
	var material_shader := Shader.new()
	material_shader.code = "shader_type spatial;\nrender_mode unshaded, fog_disabled, shadows_disabled, %s;\n" % cull \
		+ prefix + DIAGNOSTIC_UNIFORMS + "\nvoid fragment() {\n" + test + DIAGNOSTIC_FRAGMENT
	diagnostic_shaders[key] = material_shader
	return material_shader


func diagnostic_material(source: Material, object_id: int, stage: World, daylight: Daylight,
		floor_y: float, height: bool) -> ShaderMaterial:
	if source == null or source == stage.shadow_material or source == stage.overlay_material:
		return null
	var program := diagnostic_shader(source)
	if program == null:
		return null
	var material := ShaderMaterial.new()
	material.shader = program
	var density := daylight.environment.fog_density if daylight.environment.fog_enabled else 0.0
	var origin := Vector2(stage.global_position.x, stage.global_position.z)
	var map_min := origin
	var map_max := origin + Vector2(stage.size)
	var fog_range := Vector2.ZERO
	if daylight.boundary_fog != null and daylight.boundary_fog.is_visible_in_tree():
		map_min = daylight.fog_material.get_shader_parameter("map_min")
		map_max = daylight.fog_material.get_shader_parameter("map_max")
		fog_range = daylight.fog_material.get_shader_parameter("fog_range")
	if source is ShaderMaterial:
		for field in source.shader.get_shader_uniform_list():
			var value: Variant = source.get_shader_parameter(field["name"])
			if value != null:
				material.set_shader_parameter(field["name"], value)
		if source.shader.code.contains("water_mask("):
			# Water samples the opaque color/depth buffers and owns its FOG value.
			var extent: Vector2 = source.get_shader_parameter("map_size") if source.get_shader_parameter("map_size") != null else Vector2.ZERO
			density = 0.0
			map_min = origin
			map_max = origin + extent
			fog_range = source.get_shader_parameter("fog_range") if extent.x > 0.0 else Vector2.ZERO
	elif source is BaseMaterial3D:
		if source.disable_fog:
			density = 0.0
		material.set_shader_parameter("audit_texture", source.albedo_texture)
		material.set_shader_parameter("audit_alpha", source.albedo_color.a)
		material.set_shader_parameter("audit_scissor", source.alpha_scissor_threshold
			if source.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR else 0.0)
		material.set_shader_parameter("audit_vertex_alpha", source.vertex_color_use_as_albedo)
		material.set_shader_parameter("audit_uv_scale", Vector2(source.uv1_scale.x, source.uv1_scale.y))
		material.set_shader_parameter("audit_uv_offset", Vector2(source.uv1_offset.x, source.uv1_offset.y))
	material.set_shader_parameter("audit_object", object_id)
	material.set_shader_parameter("audit_floor", floor_y)
	material.set_shader_parameter("audit_height", height)
	material.set_shader_parameter("audit_density", density)
	material.set_shader_parameter("audit_origin", origin)
	material.set_shader_parameter("audit_map_min", map_min)
	material.set_shader_parameter("audit_map_max", map_max)
	material.set_shader_parameter("audit_range", fog_range)
	return material


func diagnostic_frame(stage: World, original: Camera3D, daylight: Daylight, size: Vector2i,
		height := false, floor_y := 0.0) -> Dictionary:
	var view := probe_viewport(size)
	view.use_hdr_2d = true
	view.transparent_bg = true
	view.msaa_3d = Viewport.MSAA_DISABLED
	view.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	view.use_taa = false
	view.use_debanding = false
	var camera := view.get_camera_3d()
	camera.global_transform = original.global_transform
	camera.keep_aspect = original.keep_aspect
	camera.projection = original.projection
	camera.size = original.size
	camera.fov = original.fov
	camera.near = original.near
	camera.far = original.far
	camera.h_offset = original.h_offset
	camera.v_offset = original.v_offset
	var objects := {}
	var world_bounds := AABB()
	var diagnostic_materials: Array[ShaderMaterial] = []
	var next_id := 1
	for visual: GeometryInstance3D in map_visuals(stage):
		var materials: Array[ShaderMaterial] = []
		for source in visual_materials(visual):
			var material := diagnostic_material(source, next_id, stage, daylight, floor_y, height)
			materials.append(material)
			if material != null:
				diagnostic_materials.append(material)
		if not materials.any(func(value: ShaderMaterial) -> bool: return value != null):
			continue
		var copy: GeometryInstance3D
		if visual is Sprite3D:
			copy = visual.duplicate(0)
			copy.material_override = materials[0]
		else:
			var mesh := MeshInstance3D.new()
			mesh.mesh = (visual as MeshInstance3D).mesh
			for index in range(materials.size()):
				mesh.set_surface_override_material(index, materials[index])
			copy = mesh
		copy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		copy.extra_cull_margin = visual.extra_cull_margin
		view.add_child(copy)
		copy.global_transform = visual.global_transform
		var bounds := visual.global_transform * visual.get_aabb()
		world_bounds = bounds if next_id == 1 else world_bounds.merge(bounds)
		var event_id := visual_event_id(visual)
		objects[next_id] = {"node": str(stage.get_path_to(visual)), "event_id": event_id if event_id >= 0 else null}
		next_id += 1
	var image := await frame(view)
	image.convert(Image.FORMAT_RGBAH)
	var result := {"image": image, "objects": objects, "world_bounds": world_bounds}
	if not height:
		# A unit-transmittance pass exposes mixed silhouette samples even when
		# interpolation happens to leave both encoded coordinates integral.
		for material in diagnostic_materials:
			material.set_shader_parameter("audit_reference", true)
		var reference := await frame(view)
		reference.convert(Image.FORMAT_RGBAH)
		result["reference"] = reference
	view.queue_free()
	return result


func height_evidence(stage: World, camera: Camera3D, daylight: Daylight, floor_y: float,
		filename: String) -> Dictionary:
	if not safe_file(filename):
		return {}
	var capture := await diagnostic_frame(stage, camera, daylight, Main.CAPTURE_SIZE, true, floor_y)
	var image: Image = capture["image"]
	var file := FileAccess.open(output_dir.path_join(filename), FileAccess.WRITE)
	if file == null or image.get_size() != Main.CAPTURE_SIZE:
		return {}
	file.store_buffer(image.get_data())
	file.close()
	return {"file": filename, "size_px": [image.get_width(), image.get_height()], "floor_y": floor_y,
		"format": "little-endian RGBA16F, R=abs(Y-floor), G=id%1024, B=1+2*(id/1024)+negative, B=0 void",
		"objects": capture["objects"], "object_id_basis": "rendered_mesh_instance_or_event_sprite"}


static func projected_crop(camera: Camera3D, bounds: AABB) -> Dictionary:
	var low := Vector2.INF
	var high := -Vector2.INF
	for index in range(8):
		var pixel := camera.unproject_position(bounds.get_endpoint(index))
		low = low.min(pixel)
		high = high.max(pixel)
	low = (low - Vector2(14, 14)).floor()
	high = (high + Vector2(14, 14)).ceil()
	var origin := low.max(Vector2.ZERO)
	var end := high.min(Vector2(Main.CAPTURE_SIZE))
	return {"box": [int(origin.x), int(origin.y), int(end.x), int(end.y)],
		"clipped": origin != low or end != high}


func stair_profile(stage: World, line: Array, floor_y: float) -> Array:
	var start := Vector2(line[0][0], line[0][1])
	var end := Vector2(line[1][0], line[1][1])
	var window := Rect2(start.min(end) - Vector2.ONE * 0.001, (start - end).abs() + Vector2.ONE * 0.002)
	var candidates := []
	for source: Array in batch_sources(stage).slice(0, 3):
		var batch: World.Meshes.Batch = source[0]
		for i in range(0, batch.indices.size(), 3):
			var a := batch.indices[i]
			var b := batch.indices[i + 1]
			var c := batch.indices[i + 2]
			var p := batch.vertices[a]
			var q := batch.vertices[b]
			var r := batch.vertices[c]
			var edge := (r - p).cross(q - p)
			if edge.y <= 0.00001:
				continue
			var low := p.min(q).min(r)
			var high := p.max(q).max(r)
			if not window.intersects(Rect2(low.x, low.z, high.x - low.x, high.z - low.z)):
				continue
			candidates.append([source, p, q, r, batch.coords[a], batch.coords[b], batch.coords[c]])
	var samples := []
	for i in range(33):
		var xz := start.lerp(end, i / 32.0)
		var support := stage.actor_surface_point(xz).y
		var best_gap := INF
		var mesh_height: Variant = null
		for face: Array in candidates:
			var hit: Variant = Geometry3D.ray_intersects_triangle(Vector3(xz.x, support + 50.0, xz.y),
				Vector3.DOWN, face[1], face[2], face[3])
			if hit == null or absf(hit.y - support) >= best_gap:
				continue
			var source: Array = face[0]
			if source[2] != null:
				var uvw := Geometry3D.get_triangle_barycentric_coords(hit, face[1], face[2], face[3])
				var uv: Vector2 = face[4] * uvw.x + face[5] * uvw.y + face[6] * uvw.z
				var atlas: World.Meshes.Atlas = source[1]
				if not atlas.opaque_at(uv * Vector2(atlas.size)):
					continue
			best_gap = absf(hit.y - support)
			mesh_height = hit.y - floor_y
		samples.append({"xz": [xz.x, xz.y], "actor_dy": support - floor_y, "surface_dy": mesh_height})
	return samples


func visible_columns(stage: World, camera: Camera3D, daylight: Daylight) -> Dictionary:
	var capture := await diagnostic_frame(stage, camera, daylight, VISIBILITY_SIZE)
	var image: Image = capture["image"]
	var data := image.get_data()
	var reference_image: Image = capture["reference"]
	var reference := reference_image.get_data()
	var result := new_visibility()
	result["sampled_pixels"] = VISIBILITY_SIZE.x * VISIBILITY_SIZE.y
	var bounds := (capture["world_bounds"] as AABB).grow(1.0)
	var low := (bounds.position - stage.global_position).floor()
	var high := (bounds.end - stage.global_position).floor()
	for offset in range(0, data.size(), 8):
		var encoded_x := data.decode_half(offset)
		var encoded_z := data.decode_half(offset + 2)
		if is_zero_approx(encoded_x) and is_zero_approx(encoded_z):
			result["sky_or_background_pixels"] += 1
			continue
		var x := int(encoded_x) - 512
		var z := int(encoded_z) - 512
		# Resolved silhouette samples can mix the numeric data with the clear
		# color. Fractional cells and coordinates outside the mesh are invalid.
		if (encoded_x != floorf(encoded_x) or encoded_z != floorf(encoded_z)
				or x < low.x or x > high.x or z < low.z or z > high.z
				or data.decode_half(offset + 6) < 0.999 or reference.decode_half(offset + 4) != 1.0
				or reference.decode_half(offset) != encoded_x or reference.decode_half(offset + 2) != encoded_z):
			result["discarded_edge_pixels"] += 1
			continue
		var interior := x >= 0 and z >= 0 and x < stage.size.x and z < stage.size.y
		var side: Dictionary = result["interior" if interior else "exterior"]
		var id: Variant = z * stage.size.x + x if interior else Vector2i(x, z)
		var transmittance := data.decode_half(offset + 4)
		side["geometry_pixels"] += 1
		side["geometry_columns"][id] = true
		side["transmittance_sum"] += transmittance
		if transmittance >= CLEAR_TRANSMITTANCE:
			side["unfogged_pixels"] += 1
			side["unfogged_columns"][id] = true
	return result


static func new_visibility() -> Dictionary:
	var side := {"geometry_columns": {}, "unfogged_columns": {}, "geometry_pixels": 0,
		"unfogged_pixels": 0, "transmittance_sum": 0.0}
	return {"interior": side.duplicate(true), "exterior": side.duplicate(true),
		"sampled_pixels": 0, "sky_or_background_pixels": 0, "discarded_edge_pixels": 0}


static func merge_visibility(maps: Dictionary, id: int, sample: Dictionary) -> void:
	if not maps.has(id):
		maps[id] = new_visibility()
	var aggregate: Dictionary = maps[id]
	for field in ["sampled_pixels", "sky_or_background_pixels", "discarded_edge_pixels"]:
		aggregate[field] += sample[field]
	for region in ["interior", "exterior"]:
		for key in ["geometry_columns", "unfogged_columns"]:
			aggregate[region][key].merge(sample[region][key])
		for key in ["geometry_pixels", "unfogged_pixels", "transmittance_sum"]:
			aggregate[region][key] += sample[region][key]


static func visibility_summary(sample: Dictionary, include_interior_ids: bool) -> Dictionary:
	var summary := {"sampled_pixels": sample["sampled_pixels"],
		"sky_or_background_pixels": sample["sky_or_background_pixels"],
		"discarded_edge_pixels": sample["discarded_edge_pixels"], "transmittance_threshold": CLEAR_TRANSMITTANCE}
	for region in ["interior", "exterior"]:
		var side: Dictionary = sample[region]
		var count: int = side["geometry_pixels"]
		var entry := {"geometry_pixels": count, "unfogged_pixels": side["unfogged_pixels"],
			"mean_transmittance": side["transmittance_sum"] / count if count else null}
		for key in ["geometry_columns", "unfogged_columns"]:
			entry[key] = side[key].keys() if include_interior_ids and region == "interior" else side[key].size()
		summary[region] = entry
	return summary


func run_oblique(ids: Array) -> void:
	var pack_dir: String = options["--pack-dir"]
	var pack := XP.read_json(pack_dir.path_join("pack.json"))
	for number in ids:
		var id := int(number)
		var map := XP.read_json(str(options["--export-dir"]).path_join("map_%03d/map.json" % id))
		if map.is_empty():
			abort("Missing map %03d" % id)
			return
		var rule := XP.read_json(pack_dir.path_join("maps/map_%03d.json" % id), true)
		rule.merge(pack.get("map_defaults", {}))
		var tileset := XP.read_json(pack_dir.path_join("tilesets/tileset_%03d.json" % int(map["tileset"]["id"])), true)
		if rule.has("sky_void"):
			tileset["sky_void"] = rule["sky_void"]
		var stage := World.new()
		stage.build(options["--game-dir"], map, tileset, rule, true)
		var sources := batch_sources(stage)
		var stem := "map_%03d" % id
		var view := probe_viewport(Vector2i(32, 32))
		# Foliage has its own local pivots and is visual rather than structural.
		var materials := add_oblique_meshes(view, stage, sources + oblique_foliage(stage))
		var dimensions := stage.size * XP.TILE
		var image := Image.create_empty(dimensions.x, dimensions.y, false, Image.FORMAT_RGBA8)
		# Tile the target to keep render targets bounded even on tall maps.
		var range_depth := float(stage.size.y) + 512.0
		for y in range(0, stage.size.y, 64):
			for x in range(0, stage.size.x, 64):
				var span := (stage.size - Vector2i(x, y)).min(Vector2i(64, 64))
				view.size = span * XP.TILE
				var scale := Vector2(2.0, 2.0) / Vector2(span)
				# Column-major custom projection. Screen Y is Z - Y. Vulkan
				# reverse-Z uses larger depth for closer fragments (Y + Z).
				var shear := Projection(Vector4(scale.x, 0, 0, 0),
					Vector4(0, -scale.y, 1.0 / range_depth, 0),
					Vector4(0, scale.y, 1.0 / range_depth, 0),
					Vector4(-1.0 - x * scale.x, -1.0 - y * scale.y, 256.0 / range_depth, 1))
				for material in materials:
					material.set_shader_parameter("shear", shear)
				var tile := await frame(view)
				tile.convert(Image.FORMAT_RGBA8)
				image.blit_rect(tile, Rect2i(Vector2i.ZERO, view.size), Vector2i(x, y) * XP.TILE)
		var camera: Dictionary = pack["camera"].duplicate()
		camera.merge(stage.layout["camera"], true)
		if not safe_file(stem + ".png") or image.save_png(output_dir.path_join(stem + ".png")) != OK \
				or not geometry(stage, sources, stem, camera):
			abort("Could not publish benchmark capture " + stem)
			return
		view.queue_free()
		stage.free()
		print("Captured ", stem, " ", dimensions)
	quit()


static func atlas_alpha(image: Image) -> Dictionary:
	var entry := {"size": [image.get_width(), image.get_height()], "opaque": image.detect_alpha() == Image.ALPHA_NONE}
	if not entry["opaque"]:
		var rgba := image.duplicate() as Image
		rgba.convert(Image.FORMAT_RGBA8)
		var pixels := rgba.get_data()
		var mask := PackedByteArray()
		mask.resize(ceili(pixels.size() / 32.0))
		for i in range(0, pixels.size(), 4):
			if pixels[i + 3] >= 128:
				mask[i >> 5] |= 1 << ((i >> 2) & 7)
		entry["alpha_scissor_bits"] = Marshalls.raw_to_base64(mask)
	return entry


static func geometry_anchors(stage: World) -> Dictionary:
	var decks := []
	var mounts := []
	for key: Vector3i in stage.bridge_decks:
		var id := stage.tile_at(key)
		decks.append({"cell": [key.x, key.y], "layer": key.z, "tile_id": id,
			"height": stage.bridge_decks[key], "projection": stage.rule_for(id).get("projection", ""),
			"water_neighbor": stage.border_has_water(Vector2i(key.x, key.y))})
	for key: Vector3i in stage.surfaces:
		var id := stage.tile_at(key)
		if stage.rule_for(id).get("projection") != "wall_mount":
			continue
		for offset in [Vector2i.ZERO, Vector2i.UP]:
			var wall := stage.wall_support(Vector2i(key.x, key.y) + offset, key.z)
			if wall.is_empty():
				continue
			var surface: Dictionary = stage.surfaces[key]
			var top: Vector3 = surface["top"]
			var back := float(wall.get("course_z", wall["front"]))
			var rule := stage.rule_for(id)
			var gap := top.z - back - float(rule.get("depth", 0.0))
			if gap >= -0.001 and gap <= World.WALL_MOUNT_GAP + 0.001:
				mounts.append({"cell": [key.x, key.y], "layer": key.z, "tile_id": id, "wall_face_z": back,
					"gap": gap, "top": xyz(top), "across": xyz(surface["across"]), "down": xyz(surface["down"])})
			break
	return {"bridge_decks": decks, "wall_mounts": mounts}


func geometry(stage: World, sources: Array, stem: String, camera: Dictionary) -> bool:
	var records := PackedFloat32Array()
	var attributes := PackedFloat32Array()
	var patches := []
	var patch_ids := {}
	var materials := []
	var rule_classes := {}
	var categories := []
	var heights := []
	var voids := []
	for y in range(stage.size.y):
		var row := []
		var samples := []
		for x in range(stage.size.x):
			var cell := Vector2i(x, y)
			var category := "ground"
			for layer in range(stage.layers.size()):
				var id := stage.tile_at(Vector3i(x, y, layer))
				if id >= 48:
					var rule := stage.rule_for(id)
					var next := category_for(rule)
					if next != "ground" or layer == 0:
						category = next
			row.append(category)
			samples.append(stage.actor_surface_point(Vector2(cell) + Vector2(0.5, 0.5)).y)
			if stage.cutout.has(cell):
				voids.append([x, y])
		categories.append(row)
		heights.append(samples)
	for index in range(sources.size()):
		var source: Array = sources[index]
		var batch: World.Meshes.Batch = source[0]
		var atlas: World.Meshes.Atlas = source[1]
		var tokens := {}
		var arch_pixels := {}
		var kind: String = ["ground", "solid", "volumes", "peek"][index] if index < 4 else "water"
		materials.append({"name": kind, "depth_write": true, "cull": "disabled",
			"depth_draw": "always" if index >= 4 else "opaque",
			"alpha_test": "nearest_scissor_0.5_phase_0" if source[2] != null else "opaque"})
		for key in atlas.regions:
			var region: Rect2 = atlas.regions[key]
			var atlas_cell := World.Meshes.Atlas.slot_cell(region.position)
			tokens[atlas_cell] = key
			if index == 3 and not str(key).begins_with("bridge/"):
				var picture := atlas.pictures[World.Meshes.Atlas.slot_index(atlas_cell)]
				var count := 0
				for y in range(picture.get_height()):
					for x in range(picture.get_width()):
						if picture.get_pixel(x, y).is_equal_approx(Color("#373442")):
							count += 1
				if count:
					arch_pixels[key] = count
		for offset in range(0, batch.indices.size(), 3):
			var vertex := batch.indices[offset]
			var texel := batch.coords[vertex] * Vector2(atlas.size)
			var atlas_cell := World.Meshes.Atlas.slot_cell(texel)
			var token: Variant = tokens.get(atlas_cell, -1) if source[2] != null else -1
			var parts := str(token).split("/")
			var id := int(token) if token is int or token is float else (int(parts[1]) if parts.size() > 1 else -1)
			if parts[0] == "side":
				var auto: Dictionary = stage.rules_by_slot.get(id, {})
				var side: Dictionary = auto.get("side", {})
				id = int(side.get("slot", 0)) * 48 + int(side.get("shape", 0))
			if index >= 4 and id >= 384:
				id = -1  # Synthesized water extension atlas key.
			if id >= 48 and not rule_classes.has(id):
				var rule := stage.rule_for(id)
				rule_classes[id] = {"category": category_for(rule), "projection": rule.get("projection", ""),
					"waterfall": stage.is_waterfall(id, rule)}
			if id >= 48 and arch_pixels.has(token):
				rule_classes[id]["arch_fill_pixels"] = int(arch_pixels[token])
			var patch_id := -2 if source[2] == null else -1
			var origin := Vector2.ZERO
			if source[2] != null and tokens.has(atlas_cell):
				origin = atlas.regions[token].position
				var key := "%d/%s" % [atlas.get_instance_id(), token]
				if not patch_ids.has(key):
					var mask := atlas_alpha(atlas.pictures[World.Meshes.Atlas.slot_index(atlas_cell)])
					mask["atlas_token"] = str(token)
					patch_ids[key] = patches.size()
					patches.append(mask)
				patch_id = patch_ids[key]
			attributes.append(float(patch_id))
			for corner in range(3):
				var corner_index := batch.indices[offset + corner]
				var point := batch.vertices[corner_index]
				records.append_array(PackedFloat32Array([point.x, point.y, point.z]))
				var uv := batch.coords[corner_index] * Vector2(atlas.size) - origin
				attributes.append_array(PackedFloat32Array([uv.x, uv.y]))
			records.append_array(PackedFloat32Array([float(index), float(id)]))
	if not safe_file(stem + ".triangles") or not safe_file(stem + ".surface"):
		return false
	var file := FileAccess.open(output_dir.path_join(stem + ".triangles"), FileAccess.WRITE)
	if file == null:
		return false
	file.store_buffer(records.to_byte_array())
	file.close()
	file = FileAccess.open(output_dir.path_join(stem + ".surface"), FileAccess.WRITE)
	if file == null:
		return false
	file.store_buffer(attributes.to_byte_array())
	file.close()
	return write_json(stem + ".geometry.json", {"categories": categories, "actor_y": heights,
		"cutout": voids, "rules": rule_classes, "sky_void": stage.layout.get("sky_void", stage.rules.get("sky_void", false)),
		"special_stage": stage.layout.get("special_stage", ""), "space": stage.layout["space"],
		"anchors": geometry_anchors(stage), "camera": camera, "materials": materials,
		"surface_attributes": {"file": stem + ".surface", "format": "little-endian float32: patch, u0, v0, u1, v1, u2, v2",
			"patches": patches}, "boundary_fog_range": [Daylight.BOUNDARY_FOG_START, Daylight.BOUNDARY_FOG_END]
			if stage.layout["space"] == "exterior" else null})


static func category_for(rule: Dictionary) -> String:
	var projection := str(rule.get("projection", ""))
	var kind := str(rule.get("class", "ground"))
	if projection in ["cliff", "cliff_face", "escarpment"] or kind in ["cliff", "cliff_face"]:
		return "cliff"
	if kind == "water":
		return "water"
	if projection in ["terrain", "sill", "platform", "stairs", "bridge", "deck"] or kind in ["terrain", "mass"]:
		return "terrain"
	if kind in ["wall", "roof"] or projection in ["wall", "building", "indoor_wall"]:
		return "wall"
	return "ground" if kind in ["ground", "overlay"] else "prop"
