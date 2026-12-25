extends RefCounted

const CELL := 32
const GUTTER := 2
const STRIDE := CELL + GUTTER * 2
const COLUMNS := 16
const GUTTER_OFFSET := Vector2i.ONE * GUTTER
const XP = preload("res://xp_assets.gd")
const PBR_NORMAL := Color8(128, 128, 255)
const PBR_ORM := Color8(255, 224, 0, 0)


class Atlas:
	var regions: Dictionary = {}
	var pictures: Array[Image] = []
	var frames: Dictionary = {}
	var page_size: Vector2i
	var size: Vector2i
	var normal_atlas_tex: ImageTexture
	var orm_atlas_tex: ImageTexture
	var prepared_pixels: Image
	var prepared_normal: Image
	var prepared_orm: Image

	func insert(key: Variant, image: Image) -> Rect2:
		if image == null:
			return Rect2()
		if not regions.has(key):
			var index := pictures.size()
			@warning_ignore("integer_division")
			var origin := Vector2i(index % COLUMNS, index / COLUMNS) * STRIDE + GUTTER_OFFSET
			regions[key] = Rect2(origin, image.get_size())
			pictures.append(image)
		return regions[key]

	func prepare(assets: XP = null, phase_count: int = 1) -> void:
		page_size = Vector2i(COLUMNS, maxi(1, ceili(pictures.size() / float(COLUMNS)))) * STRIDE
		size = page_size * Vector2i(phase_count, 1)
		var atlas := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
		for key in regions:
			var origin := Vector2i(regions[key].position)
			var index := slot_index(slot_cell(Vector2(origin)))
			for phase in range(phase_count):
				var image: Image = frames.get(Vector2i(int(key), phase), pictures[index]) if phase_count > 1 else pictures[index]
				blit_with_gutter(atlas, image, image.get_size(), origin + Vector2i(phase * page_size.x, 0))
		prepared_pixels = atlas
		if assets != null and not assets.pbr_dir.is_empty():
			prepared_normal = pbr_atlas(assets, "normal", PBR_NORMAL)
			prepared_orm = pbr_atlas(assets, "orm", PBR_ORM)

	func texture(phase_count: int = 1) -> ImageTexture:
		if prepared_pixels == null:
			prepare(null, phase_count)
		var result := ImageTexture.create_from_image(prepared_pixels)
		prepared_pixels = null
		return result

	static func slot_cell(texel: Vector2) -> Vector2i:
		return Vector2i((texel / STRIDE).floor())

	static func slot_index(cell: Vector2i) -> int:
		return cell.y * COLUMNS + cell.x

	func opaque_at(texel: Vector2) -> bool:
		var cell := slot_cell(texel)
		var index := slot_index(cell)
		if cell.x < 0 or cell.x >= COLUMNS or index < 0 or index >= pictures.size():
			return false
		var image := pictures[index]
		var local := Vector2i(texel.floor()) - cell * STRIDE - GUTTER_OFFSET
		# Only the two copied edge pixels on either side belong to this picture.
		var bounds := Rect2i(Vector2i.ZERO, image.get_size())
		return bounds.grow(GUTTER).has_point(local) and image.get_pixelv(
			local.clamp(Vector2i.ZERO, bounds.end - Vector2i.ONE)).a >= 0.5

	static func blit_with_gutter(target: Image, source: Image, extent: Vector2i, origin: Vector2i) -> void:
		target.blit_rect(source, Rect2i(Vector2i.ZERO, extent), origin)
		for distance in range(1, GUTTER + 1):
			target.blit_rect(source, Rect2i(0, 0, extent.x, 1), origin + Vector2i(0, -distance))
			target.blit_rect(source, Rect2i(0, extent.y - 1, extent.x, 1), origin + Vector2i(0, extent.y - 1 + distance))
			target.blit_rect(source, Rect2i(0, 0, 1, extent.y), origin + Vector2i(-distance, 0))
			target.blit_rect(source, Rect2i(extent.x - 1, 0, 1, extent.y), origin + Vector2i(extent.x - 1 + distance, 0))
		for corner: Vector2i in [Vector2i.ZERO, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.ONE]:
			var pixel := corner * (extent - Vector2i.ONE)
			var outward := corner * 2 - Vector2i.ONE
			var color := source.get_pixelv(pixel)
			for y in range(1, GUTTER + 1):
				for x in range(1, GUTTER + 1):
					target.set_pixelv(origin + pixel + outward * Vector2i(x, y), color)

	func bind_pbr(materials: Array) -> void:
		var normal := prepared_normal
		var orm := prepared_orm
		prepared_normal = null
		prepared_orm = null
		var enabled := normal != null or orm != null
		if enabled:
			normal_atlas_tex = ImageTexture.create_from_image(normal if normal != null else neutral_image(Vector2i.ONE, PBR_NORMAL))
			orm_atlas_tex = ImageTexture.create_from_image(orm if orm != null else neutral_image(Vector2i.ONE, PBR_ORM))
		else:
			normal_atlas_tex = null
			orm_atlas_tex = null
		for material in materials:
			if material is StandardMaterial3D:
				material.normal_enabled = enabled
				material.normal_texture = normal_atlas_tex
				material.roughness_texture = orm_atlas_tex
				material.ao_enabled = enabled
				material.ao_texture = orm_atlas_tex
				if enabled:
					material.normal_scale = 0.72
					material.roughness = 1.0
					material.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
					material.ao_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
			elif material is ShaderMaterial:
				material.set_shader_parameter("pbr_normal", normal_atlas_tex)
				material.set_shader_parameter("pbr_orm", orm_atlas_tex)
				material.set_shader_parameter("pbr_enabled", enabled)

	func pbr_atlas(assets: XP, channel: String, neutral: Color) -> Image:
		var result: Image
		@warning_ignore("integer_division")
		var phase_count := size.x / page_size.x
		for key in regions:
			var region := Rect2i(regions[key])
			var token := str(key).split("/")
			if not key is int and (token.size() < 2 or not token[1].is_valid_int() or token[0] == "side"):
				continue
			var id := int(key) if key is int else int(token[1])
			for phase in range(phase_count):
				var block := assets.pbr_tile(id, channel, phase)
				var destination := region.position + Vector2i(phase * page_size.x, 0)
				if token[0] in ["gable", "supported"] and token.size() == 3:
					var backing := assets.pbr_tile(int(token[2]), channel, phase)
					if backing != null:
						block = composite_pbr(backing, block, assets.tile(id, phase), neutral)
				if block == null:
					continue
				if result == null:
					result = neutral_image(size, neutral)
				if token[0] == "extension" and token.size() == 3:
					var axes := token[2].trim_prefix("(").trim_suffix(")").split(",")
					if axes.size() == 2:
						mirror_pbr(block, int(axes[0]) != 0, int(axes[1]) != 0, channel == "normal")
				blit_with_gutter(result, block, region.size, destination)
		return result

	static func neutral_image(dimensions: Vector2i, color: Color) -> Image:
		var image := Image.create_empty(dimensions.x, dimensions.y, false, Image.FORMAT_RGBA8)
		image.fill(color)
		return image

	static func composite_pbr(backing: Image, front: Image, albedo: Image, neutral: Color) -> Image:
		if albedo == null:
			return backing
		for y in range(CELL):
			for x in range(CELL):
				var opacity := albedo.get_pixel(x, y).a
				if opacity > 0.0:
					var pixel := front.get_pixel(x, y) if front != null else neutral
					backing.set_pixel(x, y, backing.get_pixel(x, y).lerp(pixel, opacity))
		return backing

	static func mirror_pbr(block: Image, mirror_x: bool, mirror_y: bool, normal: bool) -> void:
		if mirror_x:
			block.flip_x()
		if mirror_y:
			block.flip_y()
		if normal and (mirror_x or mirror_y):
			var pixels := block.get_data()
			if mirror_x:
				for index in range(0, pixels.size(), 4):
					pixels[index] = 255 - pixels[index]
			if mirror_y:
				for index in range(1, pixels.size(), 4):
					pixels[index] = 255 - pixels[index]
			block.set_data(CELL, CELL, false, Image.FORMAT_RGBA8, pixels)


class Batch:
	const CORNERS := [Vector2.ZERO, Vector2.RIGHT, Vector2.DOWN, Vector2.ONE]
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var colors := PackedColorArray()
	var coords := PackedVector2Array()
	var alternate := PackedVector2Array()
	var indices := PackedInt32Array()
	var surface_profile: bool
	var normalized := false

	func _init(use_surface_profile: bool = false) -> void:
		surface_profile = use_surface_profile

	func quad(origin: Vector3, across: Vector3, down: Vector3, region: Rect2,
			color: Color = Color.WHITE, neutral: Rect2 = Rect2(), profile: Vector3 = Vector3.ZERO, far_lift: float = 0.0) -> void:
		var start := vertices.size()
		if not neutral.has_area():
			neutral = region
		if surface_profile and profile.y <= 0.0:
			profile = Vector3(origin.y + minf(0.0, across.y) + minf(0.0, down.y),
				maxf(0.001, absf(across.y) + absf(down.y)), 0.0)
		# A planar quad has one basis. Only the raised far corner requires
		# per-vertex derivatives. Preserve the original vertex and UV order.
		# Add the zero displacement even on flat faces to keep the sign of
		# zero in the packed normals and tangents identical to the lifted path.
		var lift := Vector3.UP * far_lift
		var horizontal := across + lift
		var normal := (down + lift).cross(horizontal).normalized()
		var tangent := horizontal.normalized()
		var same_uv := neutral == region
		for corner: Vector2 in CORNERS:
			var point := origin + across * corner.x + down * corner.y + lift * corner.x * corner.y
			if far_lift != 0.0:
				horizontal = across + lift * corner.y
				var vertical := down + lift * corner.x
				normal = vertical.cross(horizontal).normalized()
				if normal.is_zero_approx():
					normal = (down + Vector3.UP * far_lift).cross(across).normalized()
				tangent = horizontal.normalized()
			vertices.append(point)
			normals.append(normal)
			tangents.append(tangent.x)
			tangents.append(tangent.y)
			tangents.append(tangent.z)
			tangents.append(-1.0)
			colors.append(color)
			var uv := sample(region, corner)
			coords.append(uv)
			if surface_profile:
				var height := clampf((point.y - profile.x) / profile.y, 0.0, 1.0)
				alternate.append(Vector2(height, profile.z * height * height))
			else:
				alternate.append(uv if same_uv else sample(neutral, corner))
		quad_indices(start)

	func quad_indices(start: int) -> void:
		indices.append(start)
		indices.append(start + 1)
		indices.append(start + 2)
		indices.append(start + 2)
		indices.append(start + 1)
		indices.append(start + 3)

	func peek_quad(origin: Vector3, width: float, height: float, region: Rect2, profile: Vector3) -> void:
		var start := vertices.size()
		var across := Vector3.RIGHT * width
		var down := Vector3.DOWN * height
		for corner: Vector2 in CORNERS:
			var point: Vector3 = origin + across * corner.x + down * corner.y
			var dx: float = (corner.x - 0.5) * width
			vertices.append(point)
			normals.append(Vector3.BACK)
			tangents.append(1.0)
			tangents.append(0.0)
			tangents.append(0.0)
			tangents.append(-1.0)
			colors.append(Color(1.0, 1.0, 1.0, clampf(0.5 + dx * 0.25, 0.0, 1.0)))
			coords.append(sample(region, corner))
			var h := clampf((point.y - profile.x) / maxf(0.001, profile.y), 0.0, 1.0)
			alternate.append(Vector2(h, profile.z * h * h))
		quad_indices(start)

	func triangle(a: Vector3, b: Vector3, c: Vector3, region: Rect2, color: Color) -> void:
		var start := vertices.size()
		var normal := (c - a).cross(b - a).normalized()
		var tangent := (b - c).normalized()
		vertices.append_array(PackedVector3Array([a, b, c]))
		for corner in [Vector2(0.5, 0.0), Vector2.ONE, Vector2.DOWN]:
			normals.append(normal)
			tangents.append_array(PackedFloat32Array([tangent.x, tangent.y, tangent.z, -1.0]))
			colors.append(color)
			coords.append(sample(region, corner))
			alternate.append(Vector2(1.0 - corner.y, 0.0) if surface_profile else sample(region, corner))
		indices.append_array(PackedInt32Array([start, start + 1, start + 2]))

	const INSET := Vector2(0.045, 0.045)

	static func sample(region: Rect2, uv: Vector2) -> Vector2:
		return region.position + INSET + (region.size - 2.0 * INSET) * uv

	static func tile_uv(pixel: Vector2i) -> Vector2:
		return ((Vector2(pixel) - INSET) / (Vector2.ONE * CELL - 2.0 * INSET)).clamp(Vector2.ZERO, Vector2.ONE)

	func normalize_uvs(atlas_size: Vector2i) -> void:
		if normalized or atlas_size == Vector2i.ONE:
			return
		var extent := Vector2(atlas_size)
		for index in range(coords.size()):
			coords[index] /= extent
			if not surface_profile:
				alternate[index] /= extent
		normalized = true

	func emit(parent: Node3D, material: Material, atlas_size: Vector2i = Vector2i.ONE,
			casts_shadows: bool = true) -> MeshInstance3D:
		if indices.is_empty():
			return null
		normalize_uvs(atlas_size)
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_TANGENT] = tangents
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = coords
		arrays[Mesh.ARRAY_TEX_UV2] = alternate
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(0, material)
		var instance := MeshInstance3D.new()
		instance.mesh = mesh
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED if casts_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(instance)
		return instance


static func material(texture: Texture2D = null) -> StandardMaterial3D:
	var result := StandardMaterial3D.new()
	result.albedo_texture = texture
	result.vertex_color_use_as_albedo = true
	result.vertex_color_is_srgb = true
	result.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	result.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	result.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
	result.cull_mode = BaseMaterial3D.CULL_DISABLED
	result.roughness = 0.92
	result.metallic_specular = 0.19
	if texture != null:
		result.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		result.alpha_scissor_threshold = 0.5
	return result
