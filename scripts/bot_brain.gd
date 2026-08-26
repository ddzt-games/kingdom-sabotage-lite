extends RefCounted
## Deliberately dumb host-side bot: walk a hand-placed waypoint route, shoot
## whatever it can see, and press E on the objective. No pathfinding solver —
## every graph edge in G.WP_EDGES is a clear straight line by construction.

const ARRIVE_DIST := 26.0
const HOLD_DIST := 44.0        # well inside G.INTERACT_RADIUS (80) so casts hold
const CONTEST_DIST := 300.0
const THINK_DT := 0.25

var p                       # Player
var mm                      # MatchManager
var mode := "attack"
var target_royal := 0
var post := Vector2.ZERO
var lane_via := -1

var path := []
var path_i := 0
var think_t := 0.0
var stuck_t := 0.0
var last_pos := Vector2.ZERO
var jitter := Vector2.ZERO
var jitter_t := 0.0
var seen := []              # enemies with line of sight, refreshed on think

func setup_attacker(player, manager) -> void:
	p = player
	mm = manager
	mode = "attack"
	var lane: Array = G.LANES[randi() % G.LANES.size()]
	lane_via = lane[0]
	target_royal = 0 if lane[1] == G.WP_KING else 1
	_reset_nav()

func setup_defender(player, manager, slot: int) -> void:
	p = player
	mm = manager
	mode = "defend"
	target_royal = slot % 2            # two bots per royal
	lane_via = -1
	post = G.tile_px(G.HOLD_POSTS[target_royal][int(slot / 2.0) % 2])
	_reset_nav()

func _reset_nav() -> void:
	path = []
	path_i = 0
	think_t = 0.0
	stuck_t = 0.0
	jitter_t = 0.0
	seen = []
	last_pos = p.global_position if p != null else Vector2.ZERO

# -----------------------------------------------------------------------------

func tick(delta: float) -> void:
	if p == null or mm == null or not p.alive or mm.phase != G.Phase.LIVE:
		if p != null:
			p.bot_dir = Vector2.ZERO
		return
	think_t -= delta
	if think_t <= 0.0:
		think_t = THINK_DT
		_think()
	_steer(delta)
	_update_channel()       # may override bot_dir to stand still and cast
	_fight()

func _royal_pos(i: int) -> Vector2:
	return mm.m.royals[i].global_position

func _goal_pos() -> Vector2:
	if mode == "attack":
		return _royal_pos(target_royal)
	if mm.poison_active and mm.poison_royal == target_royal:
		return _royal_pos(target_royal)
	return post

func _think() -> void:
	seen = []
	for e in mm.m.players.values():
		if e.team != p.team and e.alive \
				and mm.m.map.has_los(p.global_position, e.global_position):
			seen.append(e)
	if mode == "defend" and mm.poison_active and mm.poison_royal != target_royal:
		# Rotate to whichever royal is actually in trouble.
		target_royal = mm.poison_royal
		post = _royal_pos(target_royal)
		path = []
	if path.is_empty() or path_i >= path.size():
		_repath()

func _repath() -> void:
	var dest_wp := G.WP_KING if target_royal == 0 else G.WP_QUEEN
	var start := G.nearest_wp(p.global_position)
	var nodes: Array = []
	if mode == "attack" and lane_via >= 0:
		var a := G.wp_path(start, lane_via)
		var b := G.wp_path(lane_via, dest_wp)
		if not a.is_empty() and not b.is_empty():
			nodes = a + b.slice(1)
	if nodes.is_empty():
		nodes = G.wp_path(start, dest_wp)
	path = []
	for n in nodes:
		path.append(G.wp_px(n))
	path.append(_goal_pos())
	path_i = 0

func _steer(delta: float) -> void:
	var goal := _goal_pos()
	if p.global_position.distance_to(goal) <= HOLD_DIST:
		p.bot_dir = Vector2.ZERO
		return
	if path_i >= path.size():
		_repath()
	if path.is_empty():
		p.bot_dir = Vector2.ZERO
		return
	var wp: Vector2 = path[min(path_i, path.size() - 1)]
	if p.global_position.distance_to(wp) <= ARRIVE_DIST:
		path_i += 1
		if path_i >= path.size():
			p.bot_dir = Vector2.ZERO
			return
		wp = path[path_i]
	var dir: Vector2 = (wp - p.global_position).normalized()

	# Unstick: barely moved while trying to walk -> shove sideways, then skip
	# the waypoint we cannot reach.
	if p.global_position.distance_to(last_pos) < G.MOVE_SPEED * delta * 0.3:
		stuck_t += delta
	else:
		stuck_t = 0.0
	last_pos = p.global_position
	if jitter_t > 0.0:
		jitter_t -= delta
		dir = (dir + jitter).normalized()
	elif stuck_t > 0.7:
		stuck_t = 0.0
		jitter = Vector2(-dir.y, dir.x) * (1.0 if randf() < 0.5 else -1.0) * 1.4
		jitter_t = 0.45
		path_i = min(path_i + 1, path.size() - 1)

	p.bot_dir = dir
	if dir != Vector2.ZERO:
		p.facing = dir

# -----------------------------------------------------------------------------

func _update_channel() -> void:
	var want := false
	var royal = mm.m.royals[target_royal]
	if p.global_position.distance_to(royal.global_position) <= G.INTERACT_RADIUS * 0.9:
		if mode == "attack":
			var contested := false
			for e in seen:
				if e.global_position.distance_to(p.global_position) < CONTEST_DIST:
					contested = true
					break
			want = royal.alive and not mm.poison_active and not contested
		else:
			want = mm.poison_active and mm.poison_royal == target_royal
	mm.set_channel_input(p.slot_id, want)
	if want:
		p.bot_dir = Vector2.ZERO

func _fight() -> void:
	if p.cd > 0.0:
		return
	var ab: Dictionary = G.ABILITIES[p.role]
	if ab["kind"] == "heal":
		_maybe_heal(ab)
		return
	var reach: float = float(ab["max_range"]) * (1.0 if ab["kind"] == "projectile" else 0.9)
	var best = null
	var best_d := INF
	for e in seen:
		if not e.alive:
			continue
		var d: float = p.global_position.distance_to(e.global_position)
		if d <= reach and d < best_d:
			best_d = d
			best = e
	if best == null:
		return
	# Bots do not lead their shots. They are supposed to be beatable.
	mm.bot_cast(p, (best.global_position - p.global_position).angle())

func _maybe_heal(ab: Dictionary) -> void:
	for a in mm.m.players.values():
		if a.team != p.team or not a.alive:
			continue
		if a.global_position.distance_to(p.global_position) > float(ab["max_range"]):
			continue
		if a.hp <= G.MAX_HP * 0.7:
			mm.bot_cast(p, p.facing.angle())
			return
