extends Node
## Autoload "G" — rules, tuning numbers, map data and the bot waypoint graph.
## Everything the spec pins down as a number lives here so balance is one file.

enum Team { MADA = 0, TRUV = 1 }
enum Role { SORCERER = 0, ARCHER = 1, KNIGHT = 2, DRUID = 3 }
enum Side { ATTACK = 0, DEFEND = 1 }
enum Phase { NONE = 0, FREEZE = 1, LIVE = 2, ROUND_END = 3, MATCH_END = 4 }

const PHASE_NAMES := ["NONE", "FREEZE", "LIVE", "REND", "MEND"]

const TEAM_NAMES := ["Mada", "Truv"]
const ROLE_NAMES := ["Sorcerer", "Archer", "Knight", "Druid"]
const ROLE_LETTERS := ["S", "A", "K", "D"]
const ROYAL_NAMES := ["King", "Queen"]

const TEAM_COLORS := [Color(0.886, 0.376, 0.247), Color(0.247, 0.525, 0.886)]

# --- match rules -------------------------------------------------------------
const TEAM_SIZE := 4
const WINS_NEEDED := 6
const MAX_ROUNDS := 10
const SWAP_AFTER_ROUND := 5
const ROUND_TIME := 90.0
const FREEZE_TIME := 3.0
const ROUND_END_TIME := 5.0
const POISON_CAST_TIME := 3.0
const POISON_DELAY := 25.0
const RESCUE_TIME := 5.0
const INTERACT_RADIUS := 80.0

# --- player ------------------------------------------------------------------
const MAX_HP := 100.0
const MOVE_SPEED := 220.0
const PLAYER_RADIUS := 14.0

## One ability per role, keyed by Role. `kind` selects the resolution path in
## MatchManager: projectile / melee / heal.
const ABILITIES := {
	0: {"name": "Fireball", "cd": 2.0, "kind": "projectile", "proj": "fireball",
		"speed": 350.0, "damage": 34.0, "max_range": 500.0, "splash": 50.0},
	1: {"name": "Arrow", "cd": 0.8, "kind": "projectile", "proj": "arrow",
		"speed": 550.0, "damage": 18.0, "max_range": 700.0, "splash": 0.0},
	2: {"name": "Swing", "cd": 1.0, "kind": "melee",
		"damage": 45.0, "max_range": 60.0, "arc_deg": 60.0},
	3: {"name": "Heal", "cd": 8.0, "kind": "heal",
		"heal": 30.0, "max_range": 150.0},
}

# --- collision layers --------------------------------------------------------
const L_WALL := 1
const L_PLAYER := 2

# --- map ---------------------------------------------------------------------
const TILE := 32
const MAP_W := 72
const MAP_H := 56

## de_dust2-lite, mirrored (A west, B east) to match the spec's diagram.
## Everything starts solid; ROOMS are carved out, then OBSTACLES are filled
## back in to give the sites cover you can actually hold an angle behind.
## [x1, y1, x2, y2, kind] — inclusive tile bounds. Kind drives floor tinting.
const ROOMS := [
	# --- Site A (King): platform up top, pit dropping down to Long
	[5, 4, 22, 14, "siteA"],       # A main / platform
	[5, 15, 13, 19, "siteA"],      # A pit
	# --- Long A, down the west side
	[5, 20, 12, 27, "floor"],      # long, site end
	[7, 28, 10, 31, "floor"],      # long doors (choke)
	[5, 32, 13, 40, "floor"],      # long, lower
	[5, 41, 20, 48, "floor"],      # outside long / T long
	[20, 45, 31, 50, "floor"],     # T long -> T spawn
	# --- A short / goose / catwalk
	[23, 7, 28, 13, "floor"],      # A short mouth
	[23, 14, 26, 17, "floor"],     # goose
	[24, 18, 28, 29, "floor"],     # catwalk
	[28, 24, 39, 28, "floor"],     # cat -> mid
	# --- Defender spawn + A ramp
	[28, 5, 33, 10, "floor"],      # A ramp
	[33, 3, 48, 12, "spawn"],      # defender (CT) spawn
	# --- Mid, top to bottom
	[38, 13, 45, 18, "floor"],     # CT mid
	[39, 19, 44, 28, "floor"],     # mid
	[40, 29, 43, 32, "floor"],     # mid doors (choke)
	[38, 33, 45, 40, "floor"],     # T mid
	[39, 40, 44, 45, "floor"],     # T mid -> T spawn
	[44, 21, 49, 23, "floor"],     # mid -> B (choke)
	# --- Site B (Queen), tunnels and the CT rotate
	[49, 7, 55, 13, "floor"],      # B doors
	[50, 14, 66, 27, "siteB"],     # B site
	[54, 28, 58, 32, "floor"],     # B tunnels mouth (choke)
	[54, 33, 58, 40, "floor"],     # tunnels ramp
	[52, 41, 58, 48, "floor"],     # upper tunnels
	# --- Attacker spawn
	[30, 44, 52, 52, "spawn"],
]

## Freestanding cover, filled back in after carving. Sites need something to
## hold behind or they are shooting galleries.
const OBSTACLES := [
	[16, 5, 18, 7],                # A site boxes
	[8, 12, 10, 13],
	[40, 5, 42, 7],                # CT spawn crate
	[41, 22, 42, 23],              # mid xbox
	[54, 17, 56, 19],              # B back-plat cover
	[61, 22, 63, 24],              # B site boxes
]

const ROYAL_TILES := [[12, 9], [58, 20]]           # King, Queen
const ATTACK_SPAWN_TILES := [[36, 49], [40, 49], [44, 49], [48, 49]]
const DEFEND_SPAWN_TILES := [[36, 10], [39, 10], [42, 10], [45, 10]]

const COL_WALL := Color(0.10, 0.10, 0.13)
const COL_FLOOR := Color(0.33, 0.30, 0.26)
const COL_SITE_A := Color(0.44, 0.27, 0.25)
const COL_SITE_B := Color(0.24, 0.30, 0.44)
const COL_SPAWN := Color(0.38, 0.37, 0.33)

# --- bot waypoint graph ------------------------------------------------------
## Hand-placed nodes; every edge is a straight line that stays inside carved
## space and clear of OBSTACLES, so bots need no pathfinding solver — just BFS
## over this graph. tests/Sim.tscn re-verifies both properties on every run.
const WP := [
	[34, 48], [42, 48], [50, 48],                 # 0-2   T spawn W/C/E
	[25, 47], [14, 45],                           # 3-4   T long
	[8, 42], [8, 36], [8, 30], [8, 24],           # 5-8   long lane, doors at 7
	[8, 18], [11, 15],                            # 9-10  A pit
	[12, 9], [20, 9],                             # 11-12 KING / A site east
	[25, 10], [25, 16],                           # 13-14 A short / goose
	[26, 22], [26, 27], [34, 26],                 # 15-17 catwalk -> mid
	[40, 26], [41, 31], [41, 36],                 # 18-20 mid low / doors / T mid
	[40, 20], [41, 15], [44, 8],                  # 21-23 mid top / CT mid / CT spawn
	[30, 8],                                      # 24    A ramp
	[52, 10], [53, 16],                           # 25-26 B doors -> B site
	[44, 22], [48, 22],                           # 27-28 mid -> B
	[53, 20], [58, 20],                           # 29-30 B site west / QUEEN
	[56, 30], [56, 36], [55, 44],                 # 31-33 tunnels
]

const WP_EDGES := [
	[0, 1], [1, 2], [0, 3], [3, 4], [4, 5], [5, 6], [6, 7], [7, 8], [8, 9],
	[9, 10], [10, 11], [11, 12], [12, 13], [13, 14], [14, 15], [15, 16],
	[16, 17], [17, 18], [18, 19], [19, 20], [18, 21], [21, 22], [22, 23],
	[23, 24], [24, 12], [23, 25], [25, 26], [26, 29], [29, 30], [21, 27],
	[27, 28], [28, 29], [29, 31], [31, 32], [32, 33], [33, 2], [1, 20],
	[31, 30],
]

const WP_KING := 11
const WP_QUEEN := 30
## Lane variety: attackers route through one of these before reaching the royal.
const LANES := [
	[7, WP_KING],    # Long A, through the doors
	[15, WP_KING],   # catwalk -> A short
	[32, WP_QUEEN],  # tunnels
	[19, WP_QUEEN],  # mid, through mid doors
]
## Defender hold posts, two per royal: [x, y, look_x, look_y]. The look tile
## matters as much as the post — with a 110 degree cone, a bot anchored facing
## the wrong way is simply not defending.
const HOLD_POSTS := [
	[[16, 11, 21, 9], [10, 16, 8, 19]],      # King: watch A short / watch Long
	[[55, 23, 56, 29], [51, 19, 48, 22]],    # Queen: watch tunnels / watch mid
]

# --- vision (issue #4) -------------------------------------------------------
## Eyesight, not LoL fog: a cone where you are aiming plus a small bubble so
## nobody can stand on your back unseen. Walls block. Shared across the team.
const VISION_RANGE := 460.0
const VISION_HALF_ANGLE := 55.0      # degrees, so a 110 degree cone
const VISION_BUBBLE := 110.0
## Unseen terrain is dimmed, not blacked out — you already know the map, the
## secret is where people are. Pitch black just makes it unreadable.
const FOG_DARKNESS := Color(0.52, 0.50, 0.58)

var _adj := {}

func _ready() -> void:
	_setup_input()
	_build_adjacency()

func _setup_input() -> void:
	_bind("move_up", [KEY_W, KEY_UP])
	_bind("move_down", [KEY_S, KEY_DOWN])
	_bind("move_left", [KEY_A, KEY_LEFT])
	_bind("move_right", [KEY_D, KEY_RIGHT])
	_bind("ability", [KEY_Q])
	_bind("interact", [KEY_E])
	_bind("spec_next", [KEY_SPACE])

func _bind(action: String, keys: Array) -> void:
	if InputMap.has_action(action):
		InputMap.erase_action(action)
	InputMap.add_action(action, 0.5)
	for k in keys:
		var ev := InputEventKey.new()
		ev.physical_keycode = k
		InputMap.action_add_event(action, ev)

func _build_adjacency() -> void:
	for i in WP.size():
		_adj[i] = []
	for e in WP_EDGES:
		_adj[e[0]].append(e[1])
		_adj[e[1]].append(e[0])

# --- helpers -----------------------------------------------------------------

func tile_px(t) -> Vector2:
	return Vector2(t[0] * TILE + TILE * 0.5, t[1] * TILE + TILE * 0.5)

func wp_px(i: int) -> Vector2:
	return tile_px(WP[i])

func map_px_size() -> Vector2:
	return Vector2(MAP_W * TILE, MAP_H * TILE)

## Which side a team is on for a given round. Mada attacks rounds 1-5, then swap.
func side_of(team: int, round_num: int) -> int:
	var attacker := Team.MADA if round_num <= SWAP_AFTER_ROUND else Team.TRUV
	return Side.ATTACK if team == attacker else Side.DEFEND

func attacker_team(round_num: int) -> int:
	return Team.MADA if round_num <= SWAP_AFTER_ROUND else Team.TRUV

func ability_of(role: int) -> Dictionary:
	return ABILITIES[role]

## Shortest waypoint path (inclusive of both ends) or [] if unreachable.
func wp_path(from_i: int, to_i: int) -> Array:
	if from_i == to_i:
		return [from_i]
	var prev := {from_i: -1}
	var queue := [from_i]
	var head := 0
	while head < queue.size():
		var cur = queue[head]
		head += 1
		if cur == to_i:
			break
		for nb in _adj[cur]:
			if not prev.has(nb):
				prev[nb] = cur
				queue.append(nb)
	if not prev.has(to_i):
		return []
	var out := []
	var node = to_i
	while node != -1:
		out.push_front(node)
		node = prev[node]
	return out

func nearest_wp(pos: Vector2) -> int:
	var best := 0
	var best_d := INF
	for i in WP.size():
		var d := pos.distance_squared_to(wp_px(i))
		if d < best_d:
			best_d = d
			best = i
	return best

## Distinct silhouette per class (issue #1) so role reads at a glance without a
## letter. Deliberately axis-aligned — the separate facing nub carries direction,
## so the shapes stay comparable no matter which way someone is looking.
func role_polygon(role: int, r: float) -> PackedVector2Array:
	match role:
		Role.SORCERER:                  # diamond
			return PackedVector2Array([Vector2(0, -r * 1.2), Vector2(r * 0.86, 0),
				Vector2(0, r * 1.2), Vector2(-r * 0.86, 0)])
		Role.ARCHER:                    # arrowhead
			return PackedVector2Array([Vector2(0, -r * 1.3), Vector2(r * 0.98, r * 0.82),
				Vector2(0, r * 0.42), Vector2(-r * 0.98, r * 0.82)])
		Role.KNIGHT:                    # blocky square
			var s := r * 0.94
			return PackedVector2Array([Vector2(-s, -s), Vector2(s, -s),
				Vector2(s, s), Vector2(-s, s)])
		_:                              # Druid: round
			var pts := PackedVector2Array()
			for i in 18:
				pts.append(Vector2.from_angle(TAU * i / 18.0) * r)
			return pts

## Small interior mark, drawn on top of the silhouette to widen the gap between
## the diamond and the square at small sizes.
func draw_role_mark(ci: CanvasItem, role: int, at: Vector2, r: float, col: Color) -> void:
	match role:
		Role.SORCERER:
			ci.draw_circle(at, r * 0.28, col)
		Role.KNIGHT:
			ci.draw_line(at + Vector2(-r * 0.55, 0), at + Vector2(r * 0.55, 0), col, r * 0.26)
		Role.DRUID:
			ci.draw_arc(at, r * 0.45, 0, TAU, 14, col, r * 0.16)
		_:
			pass

func phase_name(p: int) -> String:
	return PHASE_NAMES[p] if p >= 0 and p < PHASE_NAMES.size() else "?%d" % p

func fmt_time(t: float) -> String:
	var s := int(ceil(max(0.0, t)))
	return "%d:%02d" % [s / 60, s % 60]
