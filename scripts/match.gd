extends Node2D
## Match scene root. Builds the world from the roster Net handed over, owns the
## node registry MatchManager talks to, and drives local input + cameras.

const PlayerScript := preload("res://scripts/player.gd")
const RoyalScript := preload("res://scripts/royal.gd")

@onready var map: Node2D = $Map
@onready var royals_root: Node2D = $Royals
@onready var projectiles: Node2D = $Projectiles
@onready var players_root: Node2D = $Players
@onready var mm: Node = $MatchManager
@onready var spectator_cam: Camera2D = $SpectatorCamera
@onready var hud: CanvasLayer = $HUD

var players := {}          # slot_id -> Player
var royals := []           # [King, Queen]
var _spectate_index := 0
var _cam: Camera2D = null

func _ready() -> void:
	_build_royals()
	_build_players()
	spectator_cam.position = G.map_px_size() * 0.5
	spectator_cam.zoom = Vector2(0.42, 0.42)
	_attach_camera()
	hud.bind(self, mm)
	mm.announce_ready()

func _build_royals() -> void:
	royals.clear()
	for i in 2:
		var r := Node2D.new()
		r.set_script(RoyalScript)
		r.index = i
		r.name = G.ROYAL_NAMES[i]
		r.position = G.tile_px(G.ROYAL_TILES[i])
		royals_root.add_child(r)
		royals.append(r)

func _build_players() -> void:
	for entry in Net.roster:
		var p = PlayerScript.new()
		p.setup(entry)
		players_root.add_child(p)
		var side := G.side_of(p.team, 1)
		var tiles: Array = G.ATTACK_SPAWN_TILES if side == G.Side.ATTACK else G.DEFEND_SPAWN_TILES
		p.global_position = G.tile_px(tiles[players.size() % tiles.size()])
		p.net_pos = p.global_position
		players[p.slot_id] = p

func local_player():
	var id := multiplayer.get_unique_id()
	var p = players.get(id)
	return p if (p != null and not p.is_bot) else null

# --- cameras -----------------------------------------------------------------

func _attach_camera() -> void:
	var me = local_player()
	if me != null and me.alive:
		if _cam == null or _cam.get_parent() != me:
			_free_cam()
			_cam = Camera2D.new()
			_cam.zoom = Vector2(1.0, 1.0)
			_cam.position_smoothing_enabled = true
			_cam.position_smoothing_speed = 12.0
			# Never show the void past the map edge.
			var size := G.map_px_size()
			_cam.limit_left = 0
			_cam.limit_top = 0
			_cam.limit_right = int(size.x)
			_cam.limit_bottom = int(size.y)
			me.add_child(_cam)
		_cam.make_current()
	else:
		_free_cam()
		spectator_cam.make_current()
		_follow_spectate_target(true)

func _free_cam() -> void:
	if _cam != null and is_instance_valid(_cam):
		_cam.queue_free()
	_cam = null

## Spectate a living teammate; falls back to a free look over the whole map.
func _spectate_candidates() -> Array:
	var me = players.get(multiplayer.get_unique_id())
	var team: int = me.team if me != null else 0
	var out := []
	for p in players.values():
		if p.alive and p.team == team:
			out.append(p)
	return out

func _follow_spectate_target(reset: bool) -> void:
	var cands := _spectate_candidates()
	if cands.is_empty():
		spectator_cam.zoom = Vector2(0.42, 0.42)
		spectator_cam.position = G.map_px_size() * 0.5
		return
	if reset:
		_spectate_index = 0
	_spectate_index = _spectate_index % cands.size()
	spectator_cam.zoom = Vector2(0.9, 0.9)
	# Same edge clamp as the player camera, done by hand so the free-look
	# fallback above can stay fully zoomed out.
	var half := get_viewport_rect().size * 0.5 / spectator_cam.zoom
	var size := G.map_px_size()
	var target: Vector2 = cands[_spectate_index].global_position
	spectator_cam.position = Vector2(
		clampf(target.x, half.x, max(half.x, size.x - half.x)),
		clampf(target.y, half.y, max(half.y, size.y - half.y)))

func _process(_delta: float) -> void:
	if _cam == null:
		_follow_spectate_target(false)

# --- callbacks from MatchManager ---------------------------------------------

func on_round_start() -> void:
	_attach_camera()
	hud.on_round_start()

func on_death(p) -> void:
	if p == local_player():
		_attach_camera()

func on_slot_changed() -> void:
	_attach_camera()

func spawn_impact(at_pos: Vector2, kind: String) -> void:
	var fx := Node2D.new()
	fx.set_script(preload("res://scripts/impact_fx.gd"))
	fx.kind = kind
	fx.position = at_pos
	projectiles.add_child(fx)

# --- local input -------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	var me = local_player()
	if me == null:
		if event.is_action_pressed("spec_next"):
			_spectate_index += 1
			_follow_spectate_target(false)
		return
	if not me.alive:
		if event.is_action_pressed("spec_next"):
			_spectate_index += 1
			_follow_spectate_target(false)
		return
	if mm.phase != G.Phase.LIVE:
		return
	if event.is_action_pressed("ability"):
		var aim: Vector2 = me.get_global_mouse_position() - me.global_position
		if aim.length() < 1.0:
			aim = me.facing
		if me.cd <= 0.0:
			mm.request_cast(aim.angle())
	elif event.is_action_pressed("interact"):
		me.set_channel(true)
	elif event.is_action_released("interact"):
		me.set_channel(false)
