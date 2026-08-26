extends Node
## Autoload "G" — rules, tuning numbers, map data and the bot waypoint graph.
## Everything the spec pins down as a number lives here so balance is one file.

enum Team { MADA = 0, TRUV = 1 }
enum Role { SORCERER = 0, ARCHER = 1, KNIGHT = 2, DRUID = 3 }
enum Side { ATTACK = 0, DEFEND = 1 }
enum Phase { NONE = 0, FREEZE = 1, LIVE = 2, ROUND_END = 3, MATCH_END = 4 }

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
const MAP_W := 64
const MAP_H := 48

## de_dust2-lite. Everything starts solid; these rects are carved out.
## [x1, y1, x2, y2, kind] — inclusive tile bounds. Kind drives floor tinting.
const ROOMS := [
	# Site A (King) + Long lane down the west side
	[4, 4, 19, 12, "siteA"],
	[5, 13, 10, 22, "floor"],      # long upper
	[6, 23, 9, 26, "floor"],       # long doors (choke)
	[5, 27, 10, 37, "floor"],      # long lower
	[4, 38, 17, 45, "floor"],      # T long
	[16, 41, 21, 45, "floor"],     # T long <-> T spawn connector
	# A short / catwalk
	[19, 9, 24, 13, "floor"],      # A short mouth
	[20, 14, 24, 25, "floor"],     # cat
	# Defender spawn + A ramp + rotate
	[20, 5, 28, 9, "floor"],       # A ramp
	[28, 3, 41, 11, "spawn"],      # defender (CT) spawn
	[33, 12, 37, 28, "floor"],     # rotate
	# Mid
	[42, 5, 49, 9, "floor"],       # CT mid
	[47, 4, 56, 12, "floor"],      # mid top
	[50, 13, 55, 20, "floor"],     # mid
	[51, 21, 54, 25, "floor"],     # mid doors (choke)
	[18, 26, 55, 30, "floor"],     # mid low artery
	[28, 31, 33, 40, "floor"],     # T mid
	# Site B (Queen) + tunnels
	[46, 29, 60, 39, "siteB"],
	[50, 36, 54, 46, "floor"],     # tunnels up
	[44, 42, 49, 45, "floor"],     # tunnels (choke)
	[20, 41, 43, 46, "spawn"],     # attacker (T) spawn
]

const ROYAL_TILES := [[11, 8], [57, 36]]           # King, Queen
const ATTACK_SPAWN_TILES := [[26, 44], [30, 44], [34, 44], [38, 44]]
const DEFEND_SPAWN_TILES := [[31, 7], [34, 7], [37, 7], [40, 7]]

const COL_WALL := Color(0.10, 0.10, 0.13)
const COL_FLOOR := Color(0.33, 0.30, 0.26)
const COL_SITE_A := Color(0.44, 0.27, 0.25)
const COL_SITE_B := Color(0.24, 0.30, 0.44)
const COL_SPAWN := Color(0.38, 0.37, 0.33)

# --- bot waypoint graph ------------------------------------------------------
## Hand-placed nodes; every edge is a straight line that stays inside carved
## space, so bots need no pathfinding solver — just BFS over this graph.
const WP := [
	[26, 44], [32, 44], [40, 44],                 # 0-2   T spawn W/C/E
	[12, 43], [7, 40], [7, 32], [7, 25], [7, 17], # 3-7   long lane
	[8, 13], [11, 8], [16, 8],                    # 8-10  into site A / KING / site A east
	[24, 7], [34, 7], [45, 7],                    # 11-13 A ramp / CT spawn / CT mid
	[52, 8], [52, 16], [52, 24],                  # 14-16 mid top / mid / mid doors
	[52, 28], [48, 28], [35, 28], [22, 28],       # 17-20 mid low E..W
	[22, 24], [22, 15], [20, 11],                 # 21-23 cat / A short
	[35, 20],                                     # 24    rotate
	[31, 36], [31, 31],                           # 25-26 T mid
	[46, 44], [52, 42], [52, 37],                 # 27-29 tunnels
	[52, 31], [57, 36],                           # 30-31 site B north / QUEEN
]

const WP_EDGES := [
	[0, 1], [1, 2], [0, 3], [3, 4], [4, 5], [5, 6], [6, 7], [7, 8], [8, 9],
	[9, 10], [10, 11], [11, 12], [12, 13], [13, 14], [14, 15], [15, 16],
	[16, 17], [17, 18], [18, 19], [19, 20], [20, 21], [21, 22], [22, 23],
	[23, 9], [12, 24], [24, 19], [1, 25], [25, 26], [26, 19], [2, 27],
	[27, 28], [28, 29], [29, 31], [17, 30], [30, 31], [30, 29],
]

const WP_KING := 9
const WP_QUEEN := 31
## Lane variety: attackers route through one of these before reaching the royal.
const LANES := [
	[6, WP_KING],    # long
	[21, WP_KING],   # A short / cat
	[28, WP_QUEEN],  # tunnels
	[17, WP_QUEEN],  # mid low
]
## Defender hold posts, two per royal.
const HOLD_POSTS := [[[14, 9], [9, 11]], [[55, 33], [57, 39]]]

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

func fmt_time(t: float) -> String:
	var s := int(ceil(max(0.0, t)))
	return "%d:%02d" % [s / 60, s % 60]
