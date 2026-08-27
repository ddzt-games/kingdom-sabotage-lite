extends Node2D
## Builds de_dust2-lite: a solid 64x48 grid with G.ROOMS carved out of it.
## Draws the floor and generates merged rectangle collision for the walls.

var solid := []          # solid[y][x] -> bool
var _wall_rects := []    # merged wall rects, in tiles

func _ready() -> void:
	z_index = -10
	_carve()
	_build_collision()

func _carve() -> void:
	solid.resize(G.MAP_H)
	for y in G.MAP_H:
		var row := []
		row.resize(G.MAP_W)
		row.fill(true)
		solid[y] = row
	for r in G.ROOMS:
		for y in range(max(0, r[1]), min(G.MAP_H, r[3] + 1)):
			for x in range(max(0, r[0]), min(G.MAP_W, r[2] + 1)):
				solid[y][x] = false
	# Cover goes back in after the carve, so sites have something to hold.
	for o in G.OBSTACLES:
		for y in range(max(0, o[1]), min(G.MAP_H, o[3] + 1)):
			for x in range(max(0, o[0]), min(G.MAP_W, o[2] + 1)):
				solid[y][x] = true
	# Hard border so nothing can leave the play area.
	for x in G.MAP_W:
		solid[0][x] = true
		solid[G.MAP_H - 1][x] = true
	for y in G.MAP_H:
		solid[y][0] = true
		solid[y][G.MAP_W - 1] = true

## Greedy rectangle merge: far fewer collision shapes than one box per tile.
func _build_collision() -> void:
	var body := StaticBody2D.new()
	body.name = "Walls"
	body.collision_layer = G.L_WALL
	body.collision_mask = 0
	add_child(body)

	var used := []
	for y in G.MAP_H:
		var row := []
		row.resize(G.MAP_W)
		row.fill(false)
		used.append(row)

	for y in G.MAP_H:
		for x in G.MAP_W:
			if not solid[y][x] or used[y][x]:
				continue
			var w := 1
			while x + w < G.MAP_W and solid[y][x + w] and not used[y][x + w]:
				w += 1
			var h := 1
			while y + h < G.MAP_H and _row_free(used, x, y + h, w):
				h += 1
			for yy in range(y, y + h):
				for xx in range(x, x + w):
					used[yy][xx] = true
			_wall_rects.append(Rect2(x, y, w, h))

			var shape := CollisionShape2D.new()
			var rect := RectangleShape2D.new()
			rect.size = Vector2(w * G.TILE, h * G.TILE)
			shape.shape = rect
			shape.position = Vector2((x + w * 0.5) * G.TILE, (y + h * 0.5) * G.TILE)
			body.add_child(shape)

			# Same rect doubles as a shadow caster for the fog lights (issue #4).
			var occ := LightOccluder2D.new()
			var poly := OccluderPolygon2D.new()
			poly.polygon = PackedVector2Array([
				Vector2(x, y) * G.TILE,
				Vector2(x + w, y) * G.TILE,
				Vector2(x + w, y + h) * G.TILE,
				Vector2(x, y + h) * G.TILE,
			])
			occ.occluder = poly
			add_child(occ)

func _row_free(used: Array, x: int, y: int, w: int) -> bool:
	for xx in range(x, x + w):
		if not solid[y][xx] or used[y][xx]:
			return false
	return true

func _draw() -> void:
	# ~220 primitives in one CanvasItem. Cheap if it runs once; ruinous if
	# something is quietly requesting a redraw every frame — hence the timer.
	var t0 := Time.get_ticks_usec()
	_paint()
	Dbg.add_us("map-draw", Time.get_ticks_usec() - t0)

func _paint() -> void:
	draw_rect(Rect2(Vector2.ZERO, G.map_px_size()), G.COL_WALL)
	# Floors first, then tinted zones on top so overlaps read correctly.
	for pass_kind in ["floor", "spawn", "siteA", "siteB"]:
		for r in G.ROOMS:
			if r[4] != pass_kind:
				continue
			var rect := Rect2(
				Vector2(r[0] * G.TILE, r[1] * G.TILE),
				Vector2((r[2] - r[0] + 1) * G.TILE, (r[3] - r[1] + 1) * G.TILE))
			draw_rect(rect, _color_for(pass_kind))
	# Cover sits on top of the floor it was punched out of.
	for o in G.OBSTACLES:
		draw_rect(Rect2(
			Vector2(o[0] * G.TILE, o[1] * G.TILE),
			Vector2((o[2] - o[0] + 1) * G.TILE, (o[3] - o[1] + 1) * G.TILE)),
			G.COL_WALL.lightened(0.10))
	# Faint tile grid for readability.
	var grid := Color(0, 0, 0, 0.10)
	for x in range(0, G.MAP_W + 1):
		draw_line(Vector2(x * G.TILE, 0), Vector2(x * G.TILE, G.MAP_H * G.TILE), grid, 1.0)
	for y in range(0, G.MAP_H + 1):
		draw_line(Vector2(0, y * G.TILE), Vector2(G.MAP_W * G.TILE, y * G.TILE), grid, 1.0)
	# Wall outlines pop the lane silhouettes.
	for wr in _wall_rects:
		draw_rect(Rect2(wr.position * G.TILE, wr.size * G.TILE),
			Color(0, 0, 0, 0.5), false, 2.0)

func _color_for(kind: String) -> Color:
	match kind:
		"siteA": return G.COL_SITE_A
		"siteB": return G.COL_SITE_B
		"spawn": return G.COL_SPAWN
		_: return G.COL_FLOOR

## True when a straight line between two points crosses no wall tile.
func has_los(a: Vector2, b: Vector2) -> bool:
	var steps := int(a.distance_to(b) / (G.TILE * 0.5)) + 1
	for i in range(1, steps + 1):
		var p: Vector2 = a.lerp(b, float(i) / steps)
		var tx := int(p.x / G.TILE)
		var ty := int(p.y / G.TILE)
		if tx < 0 or ty < 0 or tx >= G.MAP_W or ty >= G.MAP_H:
			return false
		if solid[ty][tx]:
			return false
	return true
