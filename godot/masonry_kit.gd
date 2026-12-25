extends RefCounted
## An opt-in kit for missing side faces and coping. The XP floor, events and
## collision grid are never edited. Only solid cells can own a module.
const XP = preload("res://xp_assets.gd")
const DIRECTIONS := [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP]
const CORNERS := [Vector3(1,0,1), Vector3.BACK, Vector3.ZERO, Vector3.RIGHT]
const EDGES := [Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT]
const LIP_DEPTH := 0.22

var heights := {}
var fronts := {}
var aprons := {}
var material := ""


func index(stage, options: Dictionary) -> void:
	material = options.get("asset", "")
	if material not in ["slate", "source"] or stage.layout["space"] != "interior":
		return
	var pairs := {}
	for pair: Array in options.get("courses", []):
		pairs[XP.tile_id(pair[0])] = XP.tile_id(pair[1])
	for cell: Vector2i in stage.sill_heights:
		if stage.stair_cells.has(cell) or stage.cutout.has(cell):
			continue
		# XP paints the back lip and the walkable ground on one tile.
		# Keep the southern lip in front of a crossing actor.
		var a := cell + Vector2i.DOWN
		var has_lip: bool = options.has("walk_tile") and a.y < stage.size.y and blocked(stage, a)
		var solid := blocked(stage, cell)
		if has_lip and solid and hidden_blockers(stage, cell):
			solid = false
		if solid:
			heights[cell] = maxf(0.58, stage.sill_heights[cell])
		elif has_lip:
			aprons[cell] = minf(0.58, float(stage.sill_heights[cell]))
		var b := a + Vector2i.DOWN
		if b.y >= stage.size.y or not blocked(stage, a) or not blocked(stage, b):
			continue
		var top: int = stage.layers[0][a.y][a.x]
		if not pairs.has(top) or pairs[top] != int(stage.layers[0][b.y][b.x]):
			continue
		var h := 0.58 if stage.indoor_floor_north.get(a, false) else 1.60
		for section: Dictionary in stage.layout.get("indoor_wall_sections", []):
			if XP.rect(section["rect"]).has_point(a):
				h = float(section["height"])
		heights[a] = h
		heights[b] = h
		fronts[b] = [top, pairs[top]]
		stage.facade_fronts[b] = b.y + 1.0


static func hidden_blockers(stage, cell: Vector2i) -> bool:
	# XP may block a pit corner with rubble underneath a higher-priority
	# sill. Only the painted lip should contribute to the wall silhouette.
	var blockers: Array[Vector3i] = []
	for layer in range(stage.layers.size()):
		var key := Vector3i(cell.x, cell.y, layer)
		var id: int = stage.tile_at(key)
		if id < 48 or (int(stage.assets.tile_info[id]["passage"]) & 15) == 0:
			continue
		if layer == 0 or not stage.covered_in_xp(key):
			return false
		blockers.append(key)
	for key in blockers:
		stage.authored_tiles[key] = true
	return not blockers.is_empty()


static func blocked(stage, cell: Vector2i) -> bool:
	return (int(stage.map["cells"]["passage_mask"][cell.y][cell.x]) & 15) == 15 \
		and not stage.stair_cells.has(cell) and not stage.cutout.has(cell)


# Procedural 32-pixel dressed stone. All variants share the same edge texels
# and are packed with the standard atlas gutter, including the cap trim.
static func stone(face: bool, variant: int) -> Image:
	var image := Image.create_empty(32, 32, false, Image.FORMAT_RGBA8)
	var colors := [Color("#475564"), Color("#506170"), Color("#435564"), Color("#52616b")]
	for y in 32:
		for x in 32:
			var row := y >> (3 if face else 4)
			var u := (x + (row % 2) * 8) % 16
			var v := y % (8 if face else 16)
			var block := (x + (row % 2) * 8) >> 4
			var tint: Color = colors[(row * 3 + block + variant) % 4]
			var hash_id := (x * 23687 + y * 3911 + x * y * 13 + variant * 591) % 79
			if u == 0 or v == 0:
				tint = Color("#212b37")
			elif u == 1 or v == 1:
				tint = tint.lightened(0.18 if hash_id > 12 else 0.05)
			elif u == 15 or v == (7 if face else 15):
				tint = tint.darkened(0.20)
			elif hash_id < 10:
				tint = tint.darkened(0.13)
			elif hash_id > 73:
				tint = tint.lightened(0.066)
			image.set_pixel(x, y, tint if face else tint.darkened(0.26))
	return image


func emit(stage, options: Dictionary) -> void:
	if heights.is_empty() and aprons.is_empty():
		return
	var base: Rect2 = stage.tile_region(XP.tile_id(options["tile"]), true)
	var tiles := []
	var side := base
	if material == "slate" or not base.has_area():
		for variant in 3:
			tiles.append(stage.atlas.insert("slate/cap/%d" % variant, stone(false, variant)))
		side = stage.atlas.insert("slate/wall", stone(true, 0))
	else:
		tiles.append(base)
	if not aprons.is_empty():
		var floor_uv: Rect2 = stage.tile_region(XP.tile_id(options["walk_tile"]), true)
		var lip_uv: Rect2 = tiles[0]
		lip_uv.size.y *= LIP_DEPTH
		for cell: Vector2i in aprons:
			var foot := Vector3(cell.x, 0.004, cell.y)
			var lip := Vector3(cell.x, aprons[cell], cell.y + 1.0 - LIP_DEPTH)
			stage.solid.quad(foot, Vector3.RIGHT, Vector3.BACK, floor_uv)
			stage.solid.quad(lip, Vector3.RIGHT, Vector3.BACK * LIP_DEPTH, lip_uv)
			var drop := float(aprons[cell]) - float(heights.get(cell + Vector2i.DOWN, 0.0))
			if drop > 0:
				stage.solid.quad(lip + Vector3.BACK * LIP_DEPTH, Vector3.RIGHT, Vector3.DOWN * drop, side)
			stage.solid.quad(lip + Vector3.RIGHT, Vector3.LEFT, Vector3.DOWN * aprons[cell], side)
			for dx in [-1, 1]:
				var next := cell + Vector2i(dx, 0)
				var gap := float(aprons[cell]) - float(aprons.get(next, heights.get(next, 0.0)))
				if gap > 0.0:
					var end := lip if dx == -1 else lip + Vector3(1, 0, LIP_DEPTH)
					stage.solid.quad(end, Vector3.FORWARD * dx * LIP_DEPTH, Vector3.DOWN * gap, side)
	var stone_trim := Color("#727c84") if material == "slate" else Color("#888987")
	for cell: Vector2i in heights:
		var height: float = heights[cell]
		var origin := Vector3(cell.x, height, cell.y)
		var tile: Rect2 = tiles[(cell.x + cell.y * 2) % tiles.size()]
		stage.solid.quad(origin, Vector3.RIGHT, Vector3.BACK, tile, Color(options["color"]))
		for i in 4:
			var next: Vector2i = cell + DIRECTIONS[i]
			var low: float = heights.get(next, 0.0)
			if low >= height:
				continue
			var edge: Vector3 = origin + CORNERS[i]
			var run: Vector3 = EDGES[i]
			var inward := Vector3(-DIRECTIONS[i].x, 0, -DIRECTIONS[i].y)
			if i == 1 and fronts.has(cell) and low == 0:
				# The authored front contains arch and corner art. Keep its two
				# courses in order; only synthesize previously invisible faces.
				for j in 2:
					var key := Vector3i(cell.x, cell.y - 1 + j, 0)
					stage.face(fronts[cell][j], key, edge + Vector3.DOWN * (height * j * 0.5), Vector2(1.0, height * 0.5))
			else:
				stage.solid.quad(edge, run, Vector3.DOWN * (height - low), side)
			# Miter the three bands of trim at each exposed corner, with
			# their top normals pointing up. Keep the small joints on runs.
			var start_cut := float(heights.get(cell + DIRECTIONS[(i + 1) % 4], 0.0)) < height
			var end_cut := float(heights.get(cell + DIRECTIONS[(i + 3) % 4], 0.0)) < height
			var a := edge + run * 0.025
			var b := edge + run * 0.975
			var shades := [stone_trim.lightened(0.20), stone_trim, stone_trim.darkened(0.43)]
			var bands: Array[Vector2] = [Vector2(0.055, 0.042), Vector2(0.123, 0.042), Vector2(0.165, 0)]
			for k in 3:
				var inset: float = bands[k].x
				var p := edge + inward * inset + Vector3.UP * bands[k].y
				var c := p + run * (inset + 0.025 if start_cut else 0.025)
				var d := p + run * (0.975 - inset if end_cut else 0.975)
				stage.volumes.triangle(a, c, b, Rect2(), shades[k])
				stage.volumes.triangle(b, c, d, Rect2(), shades[k])
				a = c
				b = d
