extends Node
## Headless verification: static map/graph checks, then a full 8-bot match run
## at accelerated time. Exits non-zero on any failure.
##
##   godot --headless --path . res://tests/Sim.tscn

## Fast-forward without losing fidelity: raising physics_ticks_per_second by the
## same factor as time_scale keeps the per-tick delta at a normal 1/60s, so
## nothing tunnels through walls — we just run more ticks per wall-clock second.
const SPEEDUP := 16
const WALL_CLOCK_LIMIT := 240.0

var failures := []
var notes := []
var mm: Node = null
var m: Node = null
var elapsed := 0.0
var reasons := {}
var _logged_round := -1
var channel_ticks := 0
var feed_seen := {}

func _ready() -> void:
	Engine.max_fps = 0
	Engine.physics_ticks_per_second = 60 * SPEEDUP
	Engine.time_scale = float(SPEEDUP)
	Engine.max_physics_steps_per_frame = 64
	print("=== Kingdom Sabotage Lite — headless verification ===")
	_check_scripts()
	_check_map()
	_check_graph()
	if not failures.is_empty():
		_finish()
		return
	_boot_match()

# --- static checks -----------------------------------------------------------

## Every script must parse. The headless suite only ever opens the Match scene,
## so a parse error in the menu or lobby used to sail straight through.
func _check_scripts() -> void:
	var checked := 0
	for dir in ["res://scripts", "res://tests"]:
		var d := DirAccess.open(dir)
		if d == null:
			_fail("cannot open %s" % dir)
			continue
		for f in d.get_files():
			if not f.ends_with(".gd"):
				continue
			var path := "%s/%s" % [dir, f]
			if ResourceLoader.load(path) == null:
				_fail("%s failed to parse" % path)
			checked += 1
	for scene in ["res://scenes/MainMenu.tscn", "res://scenes/Lobby.tscn",
			"res://scenes/Match.tscn"]:
		var ps = ResourceLoader.load(scene)
		if ps == null or not ps.can_instantiate():
			_fail("%s will not instantiate" % scene)
		checked += 1
	notes.append("scripts+scenes: %d loaded and parsed" % checked)

func _fail(msg: String) -> void:
	failures.append(msg)

func _solid_grid() -> Array:
	var grid := []
	for y in G.MAP_H:
		var row := []
		row.resize(G.MAP_W)
		row.fill(true)
		grid.append(row)
	for r in G.ROOMS:
		for y in range(r[1], r[3] + 1):
			for x in range(r[0], r[2] + 1):
				grid[y][x] = false
	for o in G.OBSTACLES:
		for y in range(o[1], o[3] + 1):
			for x in range(o[0], o[2] + 1):
				grid[y][x] = true
	return grid

func _check_map() -> void:
	var grid := _solid_grid()

	# Every meaningful tile must be walkable floor.
	var must_be_open := []
	for t in G.ROYAL_TILES:
		must_be_open.append(["royal", t])
	for t in G.ATTACK_SPAWN_TILES:
		must_be_open.append(["attacker spawn", t])
	for t in G.DEFEND_SPAWN_TILES:
		must_be_open.append(["defender spawn", t])
	for i in G.WP.size():
		must_be_open.append(["waypoint %d" % i, G.WP[i]])
	for posts in G.HOLD_POSTS:
		for t in posts:
			must_be_open.append(["hold post", [t[0], t[1]]])
			must_be_open.append(["hold post look tile", [t[2], t[3]]])
	for entry in must_be_open:
		var t: Array = entry[1]
		if t[0] < 0 or t[1] < 0 or t[0] >= G.MAP_W or t[1] >= G.MAP_H:
			_fail("%s at %s is off the map" % [entry[0], t])
		elif grid[t[1]][t[0]]:
			_fail("%s at %s is inside a wall" % [entry[0], t])

	# Flood fill from the attacker spawn must reach both royals and the
	# defender spawn, or the map is unplayable.
	var start: Array = G.ATTACK_SPAWN_TILES[0]
	var seen := {}
	var queue := [start]
	seen[start[1] * G.MAP_W + start[0]] = true
	var head := 0
	while head < queue.size():
		var c: Array = queue[head]
		head += 1
		for d in [[1, 0], [-1, 0], [0, 1], [0, -1]]:
			var nx: int = c[0] + d[0]
			var ny: int = c[1] + d[1]
			if nx < 0 or ny < 0 or nx >= G.MAP_W or ny >= G.MAP_H:
				continue
			if grid[ny][nx]:
				continue
			var key := ny * G.MAP_W + nx
			if seen.has(key):
				continue
			seen[key] = true
			queue.append([nx, ny])
	for entry in [["King", G.ROYAL_TILES[0]], ["Queen", G.ROYAL_TILES[1]],
			["defender spawn", G.DEFEND_SPAWN_TILES[0]]]:
		var t: Array = entry[1]
		if not seen.has(t[1] * G.MAP_W + t[0]):
			_fail("%s is unreachable from the attacker spawn" % entry[0])
	notes.append("map: %d walkable tiles reachable from T spawn" % seen.size())

func _clear_line(grid: Array, a: Vector2, b: Vector2) -> bool:
	var steps := int(a.distance_to(b) / (G.TILE * 0.25)) + 1
	for i in range(steps + 1):
		var p: Vector2 = a.lerp(b, float(i) / steps)
		var tx := int(p.x / G.TILE)
		var ty := int(p.y / G.TILE)
		if tx < 0 or ty < 0 or tx >= G.MAP_W or ty >= G.MAP_H or grid[ty][tx]:
			return false
	return true

func _check_graph() -> void:
	var grid := _solid_grid()
	# Every waypoint edge must be a clear straight line, or bots walk into walls.
	for e in G.WP_EDGES:
		if not _clear_line(grid, G.wp_px(e[0]), G.wp_px(e[1])):
			_fail("waypoint edge %s -> %s crosses a wall"
				% [G.WP[e[0]], G.WP[e[1]]])
	# Bots walk straight at the nearest node before they start following the
	# graph, so that first hop has to be clear too.
	var anchors := []
	for t in G.ATTACK_SPAWN_TILES:
		anchors.append(["attacker spawn", t])
	for t in G.DEFEND_SPAWN_TILES:
		anchors.append(["defender spawn", t])
	for posts in G.HOLD_POSTS:
		for t in posts:
			anchors.append(["hold post", [t[0], t[1]]])
	for a in anchors:
		var from: Vector2 = G.tile_px(a[1])
		var node := G.nearest_wp(from)
		if not _clear_line(grid, from, G.wp_px(node)):
			_fail("%s at %s has no clear run to waypoint %d %s"
				% [a[0], a[1], node, G.WP[node]])
	# The graph must connect every lane start to both royals.
	for i in G.WP.size():
		for target in [G.WP_KING, G.WP_QUEEN]:
			if G.wp_path(i, target).is_empty():
				_fail("waypoint %d cannot reach %d" % [i, target])
	notes.append("graph: %d nodes / %d edges all clear and connected"
		% [G.WP.size(), G.WP_EDGES.size()])

# --- live match --------------------------------------------------------------

func _boot_match() -> void:
	var err := Net.host_game(38217)
	if err != "":
		_fail("could not host: %s" % err)
		_finish()
		return
	# All-bot roster so the sim needs no input.
	var roster := []
	var bot_id := -1
	for team in 2:
		for role in G.ROLE_NAMES.size():
			roster.append({"id": bot_id, "name": "%s-%s" % [G.TEAM_NAMES[team],
				G.ROLE_LETTERS[role]], "team": team, "role": role, "is_bot": true})
			bot_id -= 1
	Net.roster = roster
	Net.match_running = true
	get_tree().change_scene_to_file("res://scenes/Match.tscn")

func _process(delta: float) -> void:
	elapsed += delta / max(0.001, Engine.time_scale)
	if elapsed > WALL_CLOCK_LIMIT:
		_fail("match did not finish within %ds of wall clock" % WALL_CLOCK_LIMIT)
		_finish()
		return
	if mm == null:
		m = get_tree().root.get_node_or_null("Match")
		if m == null:
			return
		mm = m.get_node_or_null("MatchManager")
		return
	if not is_instance_valid(mm):
		return
	if not mm.channels.is_empty():
		channel_ticks += 1
	for line in mm.feed:
		feed_seen[line] = true
	if mm.phase == G.Phase.ROUND_END and _logged_round != mm.round_num:
		_logged_round = mm.round_num
		var r: String = mm.last_round_reason
		reasons[r] = int(reasons.get(r, 0)) + 1
	if mm.phase == G.Phase.MATCH_END:
		_verify_match()
		_finish()

func _verify_match() -> void:
	var w: Array = mm.wins
	var total: int = w[0] + w[1]
	notes.append("match: %d rounds played, Mada %d — %d Truv, winner=%s"
		% [total, w[0], w[1],
			"draw" if mm.winner_team == -1 else G.TEAM_NAMES[mm.winner_team]])
	notes.append("round outcomes: %s" % reasons)
	notes.append("channel ticks observed: %d" % channel_ticks)
	var kills := {"Mada": 0, "Truv": 0}
	for line in feed_seen:
		var t := String(line)
		if t.find("killed") >= 0:
			for k in kills:
				if t.begins_with(k):
					kills[k] += 1
	notes.append("kills by team: %s (Mada attacks r1-5, Truv r6-10)" % kills)

	if total != mm.round_num:
		_fail("round count %d does not match wins total %d" % [mm.round_num, total])
	if total > G.MAX_ROUNDS:
		_fail("played %d rounds, max is %d" % [total, G.MAX_ROUNDS])
	if mm.winner_team >= 0 and w[mm.winner_team] < G.WINS_NEEDED and total < G.MAX_ROUNDS:
		_fail("declared a winner before %d round wins" % G.WINS_NEEDED)
	if mm.winner_team == -1 and (w[0] != w[1] or total != G.MAX_ROUNDS):
		_fail("declared a draw at %d-%d after %d rounds" % [w[0], w[1], total])
	if not reasons.has("time expired") and not reasons.has("attackers eliminated") \
			and not reasons.has("defenders eliminated"):
		_fail("no round ever ended by elimination or timeout — combat is dead")
	# Bot matches usually resolve by elimination before a 25s poison can land, so
	# assert the objective was *exercised*; tests/PoisonCase.tscn covers the
	# timeout path deterministically.
	var cast_seen := false
	var rescue_seen := false
	for line in feed_seen:
		if String(line).find("poisoned the") >= 0:
			cast_seen = true
		if String(line).find("rescued the") >= 0:
			rescue_seen = true
	if not cast_seen:
		_fail("no attacker bot ever completed a poison cast")
	if not rescue_seen:
		_fail("no defender bot ever completed a rescue")
	if channel_ticks < 60:
		_fail("channels were barely ever active (%d ticks)" % channel_ticks)
	if m.players.size() != G.TEAM_SIZE * 2:
		_fail("expected %d players, found %d" % [G.TEAM_SIZE * 2, m.players.size()])

func _finish() -> void:
	print("")
	for n in notes:
		print("  ok  " + n)
	if failures.is_empty():
		print("\nPASS — all checks green\n")
		get_tree().quit(0)
	else:
		for f in failures:
			printerr("  FAIL  " + f)
		print("\n%d FAILURE(S)\n" % failures.size())
		get_tree().quit(1)
