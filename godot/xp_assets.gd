extends RefCounted

const TILE := 32
const TILESET_START := 384
const ART_TEXTURE_LIMIT := 32
const SMALL_TEXTURE_LIMIT := 96
const ACTOR = preload("res://hd2d_actor.gdshader")
static var actor_variants: Dictionary = {}
const PARTS := [
	[27,28,33,34], [5,28,33,34], [27,6,33,34], [5,6,33,34],
	[27,28,33,12], [5,28,33,12], [27,6,33,12], [5,6,33,12],
	[27,28,11,34], [5,28,11,34], [27,6,11,34], [5,6,11,34],
	[27,28,11,12], [5,28,11,12], [27,6,11,12], [5,6,11,12],
	[25,26,31,32], [25,6,31,32], [25,26,31,12], [25,6,31,12],
	[15,16,21,22], [15,16,21,12], [15,16,11,22], [15,16,11,12],
	[29,30,35,36], [29,30,11,36], [5,30,35,36], [5,30,11,36],
	[39,40,45,46], [5,40,45,46], [39,6,45,46], [5,6,45,46],
	[25,30,31,36], [15,16,45,46], [13,14,19,20], [13,14,19,12],
	[17,18,23,24], [17,18,11,24], [41,42,47,48], [5,42,47,48],
	[37,38,43,44], [37,6,43,44], [13,18,19,24], [13,14,43,44],
	[37,42,43,48], [17,18,47,48], [13,18,43,48], [1,2,7,8]
]

class TextureCache:
	var capacity: int
	var entries: Dictionary = {}

	func _init(max_entries: int) -> void:
		capacity = max_entries

	func fetch(key: Variant, load_image: Callable) -> Texture2D:
		var texture: Texture2D
		if entries.has(key):
			texture = entries[key]
			entries.erase(key)
		else:
			var image: Image = load_image.call()
			if image != null:
				texture = ImageTexture.create_from_image(image)
		# Dictionary keys retain insertion order. Reinserting marks the newest use.
		entries[key] = texture
		if entries.size() > capacity:
			entries.erase(entries.keys().front())
		return texture

	func clear() -> void:
		entries.clear()


var game_dir: String
var map_data: Dictionary
var tile_info: Dictionary = {}
var cache_decoded_images: bool
var images: Dictionary = {}
var named_images: Dictionary = {}
var tiles: Dictionary = {}
var characters := TextureCache.new(SMALL_TEXTURE_LIMIT)
var pbr_sheets: Dictionary = {}
var pbr_dir: String


func _init(folder: String, data: Dictionary, cache_images: bool = true) -> void:
	game_dir = folder
	map_data = data
	cache_decoded_images = cache_images
	for info in data["used_tiles"]:
		tile_info[int(info["tile_id"])] = info
	var workspace := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir()
	var args := OS.get_cmdline_user_args()
	var export_arg := args.find("--export-dir")
	if export_arg >= 0 and export_arg + 1 < args.size() and not args[export_arg + 1].begins_with("--"):
		var folder_arg := args[export_arg + 1].replace("\\", "/")
		pbr_dir = (folder_arg if folder_arg.is_absolute_path() else workspace.path_join(folder_arg)).path_join("pbr")
	else:
		pbr_dir = workspace.path_join("out/jionghun/pbr")  # main.gd's default --export-dir
	# A --game-dir override has its own export cache. The optional material
	# bundle is installed under the single game profile in this distribution.
	if not DirAccess.dir_exists_absolute(pbr_dir):
		pbr_dir = workspace.path_join("out/jionghun/pbr")


static func read_json(path: String, optional: bool = false) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		if not optional:
			push_error("Cannot read " + path)
		return {}
	var parser := JSON.new()
	if parser.parse(file.get_as_text()) != OK or not parser.data is Dictionary:
		push_error("Invalid JSON object in %s at line %d" % [path, parser.get_error_line()])
		return {}
	return parser.data


static func grid(value: Array) -> Vector2i:
	return Vector2i(int(value[0]), int(value[1]))


static func vec3(value: Array) -> Vector3:
	return Vector3(value[0], value[1], value[2])


static func rect(value: Array) -> Rect2i:
	return Rect2i(value[0], value[1], value[2], value[3])


static func tile_id(coord: Array) -> int:
	return TILESET_START + int(coord[1]) * 8 + int(coord[0])


static func atlas_coord(id: int) -> Vector2i:
	@warning_ignore("integer_division")
	return Vector2i((id - TILESET_START) % 8, (id - TILESET_START) / 8)


static func default_page(event: Dictionary) -> Dictionary:
	var index: Variant = event.get("default_page_index")
	if index == null or int(index) < 1 or int(index) > event["pages"].size():
		return {}
	return event["pages"][int(index) - 1]


func load_image(relative_path: Variant) -> Image:
	if relative_path == null or str(relative_path).is_empty():
		return null
	var path := game_dir.path_join(str(relative_path)).simplify_path()
	if not path.begins_with(game_dir + "/"):
		push_error("External graphics path is outside the game folder: " + path)
		return null
	if images.has(path):
		return images[path]
	var image := Image.new()
	if image.load(path) != OK:
		image = null
	else:
		image.convert(Image.FORMAT_RGBA8)
	if cache_decoded_images:
		images[path] = image
	return image


func tile(id: int, phase: int = 0) -> Image:
	var key := Vector2i(id, phase)
	if tiles.has(key):
		return tiles[key]
	var image: Image
	if id >= TILESET_START:
		var sheet: Image = load_image(map_data["tileset"]["image_path"])
		var crop := Rect2i(atlas_coord(id) * TILE, Vector2i(TILE, TILE))
		if sheet != null and Rect2i(Vector2i.ZERO, sheet.get_size()).encloses(crop):
			image = sheet.get_region(crop)
	elif tile_info.has(id):
		var info: Dictionary = tile_info[id]
		var sheet: Image = load_image(info["image_path"])
		if sheet != null and sheet.get_width() >= int(info.get("frame_width", 32)):
			image = autotile(sheet, int(info["shape"]), phase % int(info["animation_frames"]))
	tiles[key] = image
	return image


func pbr_tile(id: int, channel: String, phase: int = 0) -> Image:
	if pbr_dir.is_empty() or id < 48:
		return null
	var metadata: Dictionary = map_data.get("tileset", {})
	var tileset_id := int(metadata.get("id", 0))
	var stem := "tileset_%03d" % tileset_id
	if id < TILESET_START:
		metadata = tile_info.get(id, {})
		if metadata.is_empty():
			return null
		@warning_ignore("integer_division")
		stem = "autotile_%03d_slot%d" % [tileset_id, id / 48]
	var file := pbr_dir.path_join("%s_%s.png" % [stem, channel])
	if not pbr_sheets.has(file):
		pbr_sheets[file] = null
		if FileAccess.file_exists(file):
			var image := Image.new()
			if image.load(file) == OK:
				image.convert(Image.FORMAT_RGBA8)
				pbr_sheets[file] = image
	var sheet: Image = pbr_sheets[file]
	if sheet == null or sheet.get_width() != int(metadata.get("image_width", 0)) or sheet.get_height() != int(metadata.get("image_height", 0)):
		return null
	if id >= TILESET_START:
		var crop := Rect2i(atlas_coord(id) * TILE, Vector2i(TILE, TILE))
		if Rect2i(Vector2i.ZERO, sheet.get_size()).encloses(crop):
			return sheet.get_region(crop)
	elif int(metadata.get("animation_frames", 0)) > 0:
		return autotile(sheet, int(metadata["shape"]), phase % int(metadata["animation_frames"]))
	return null


static func autotile(sheet: Image, shape: int, phase: int) -> Image:
	if sheet.get_height() == TILE:
		return sheet.get_region(Rect2i(phase * TILE, 0, TILE, TILE))
	var tile_image := Image.create_empty(TILE, TILE, false, Image.FORMAT_RGBA8)
	var bounds := Rect2i(Vector2i.ZERO, sheet.get_size())
	for quadrant in range(4):
		var part: int = PARTS[shape][quadrant] - 1
		@warning_ignore("integer_division")
		var source := Rect2i(phase * TILE * 3 + part % 6 * 16, part / 6 * 16, 16, 16)
		@warning_ignore("integer_division")
		var destination := Vector2i(quadrant % 2, quadrant / 2) * 16
		var available := source.intersection(bounds)
		if available.has_area():
			tile_image.blit_rect(sheet, available, destination + available.position - source.position)
	return tile_image


func character(name: String, hue: int, preferred: Variant = null) -> Texture2D:
	var key := "%s/%d" % [name, hue]
	return characters.fetch(key, character_image.bind(name, hue, preferred))


func character_image(name: String, hue: int, preferred: Variant) -> Image:
	var image := named_image("Characters", name, preferred)
	if image == null or image.get_width() < 4 or image.get_height() < 4:
		push_error("Missing or invalid XP character sheet: " + name)
		return null
	var dimensions := image.get_size()
	var grid_size := dimensions - Vector2i(dimensions.x % 4, dimensions.y % 4)
	if grid_size != dimensions:
		# XP uses integer division for frame dimensions and ignores the remaining border.
		image = image.get_region(Rect2i(Vector2i.ZERO, grid_size))
	if hue != 0:
		image = image.duplicate()
		for y in range(image.get_height()):
			for x in range(image.get_width()):
				var pixel := image.get_pixel(x, y)
				pixel.h = fposmod(pixel.h + hue / 360.0, 1.0)
				image.set_pixel(x, y, pixel)
	return image


func named_image(folder: String, name: String, preferred: Variant = null) -> Image:
	var base := "Graphics/" + folder + "/" + name.replace("\\", "/")
	if preferred == null and named_images.has(base):
		return named_images[base]
	for path in [preferred, base, base + ".png", base + ".bmp", base + ".jpg", base + ".jpeg"]:
		if path != null and FileAccess.file_exists(game_dir.path_join(path)):
			var image := load_image(path)
			if image != null:
				if cache_decoded_images and preferred == null:
					named_images[base] = image
				return image
	return null


static func sprite(texture: Texture2D, direction: int, pattern: int, scale_factor: float = 1.0) -> Sprite3D:
	var figure := Sprite3D.new()
	figure.texture = texture
	figure.hframes = 4
	figure.vframes = 4
	figure.frame_coords = Vector2i(clampi(pattern, 0, 3), maxi(0, [2, 4, 6, 8].find(direction)))
	figure.pixel_size = scale_factor / TILE
	figure.position.y = texture.get_height() / 8.0 * figure.pixel_size - 0.031
	figure.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	figure.shaded = true
	figure.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	figure.alpha_scissor_threshold = 0.5
	figure.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
	set_actor_material(figure, false)
	return figure


static func place_actor_figure(sprite: Sprite3D, foot: Vector3, pixel_size: float, pixels: Vector2) -> void:
	sprite.pixel_size = pixel_size
	# The actor shader rotates the local X offset with the shared billboard yaw.
	sprite.offset = Vector2(pixels.x, 0.0)
	sprite.position = foot + Vector3.UP * ((sprite.get_item_rect().size.y * 0.5 - pixels.y) * pixel_size - 0.031)


static func set_actor_material(figure: Sprite3D, face_camera: bool, mode: String = "opaque") -> void:
	var shader: Shader = ACTOR
	if mode != "opaque":
		if not actor_variants.has(mode):
			var variant := Shader.new()
			var code: String = ACTOR.code.replace("ALPHA_SCISSOR_THRESHOLD = 0.45;", "")
			if mode == "top":
				code = code.replace("depth_draw_opaque", "depth_test_disabled")
			variant.code = code
			actor_variants[mode] = variant
		shader = actor_variants[mode]
	var material := figure.material_override as ShaderMaterial
	if material == null:
		material = ShaderMaterial.new()
		figure.material_override = material
	material.shader = shader
	material.set_shader_parameter("sprite_sheet", figure.texture)
	material.set_shader_parameter("frame_grid", Vector2(figure.hframes, figure.vframes))
	material.set_shader_parameter("face_camera", face_camera)
