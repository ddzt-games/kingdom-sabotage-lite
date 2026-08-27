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
	_build_fog()
	spectator_cam.position = G.map_px_size() * 0.5
	spectator_cam.zoom = Vector2.ONE * _fit_zoom()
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
		p.teleport(G.tile_px(tiles[players.size() % tiles.size()]))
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

## Zoom that fits the whole map on screen. Hardcoding this broke the moment the
## map grew, so derive it.
func _fit_zoom() -> float:
	var vp := get_viewport_rect().size
	var s := G.map_px_size()
	return minf(vp.x / s.x, vp.y / s.y)

func _follow_spectate_target(reset: bool) -> void:
	var cands := _spectate_candidates()
	if reset:
		_spectate_index = 0
	# One slot past the last teammate is a free look over the whole map.
	_spectate_index = _spectate_index % (cands.size() + 1)
	if _spectate_index >= cands.size():
		spectator_cam.zoom = Vector2.ONE * _fit_zoom()
		spectator_cam.position = G.map_px_size() * 0.5
		return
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
	# Timed unconditionally, including when fog is switched off, so the section
	# reads a real 0 instead of holding a stale number from before the toggle.
	Dbg.begin("fog")
	_update_fog()
	Dbg.end("fog")

# --- fog of war (issue #4) ---------------------------------------------------
#
# Eyesight, not LoL fog: a cone where you aim plus a bubble at your back, walls
# block, shared across the team. Client-side by design for the MVP — the host
# still broadcasts every position, we simply decline to draw what we should not
# see. See issue #4 for the upgrade path.

const FOG_TEX_SIZE := 192

var _fog_tex: ImageTexture = null
var _fog_lights := {}                  # slot_id -> PointLight2D
var _canvas_mod: CanvasModulate = null

## Can this one viewer see that point? Range, then cone-or-bubble, then walls —
## cheapest test first.
func sees(viewer, point: Vector2) -> bool:
	var to: Vector2 = point - viewer.global_position
	var d := to.length()
	if d > G.VISION_RANGE:
		return false
	if d > G.VISION_BUBBLE \
			and absf(to.angle_to(viewer.facing)) > deg_to_rad(G.VISION_HALF_ANGLE):
		return false
	return map.has_los(viewer.global_position, point)

## Team-shared: any living teammate's eyes count as yours.
func is_visible_to_team(point: Vector2, team: int) -> bool:
	if team < 0:
		return true
	for p in players.values():
		if p.team == team and p.alive and sees(p, point):
			return true
	return false

func _view_team() -> int:
	var me = players.get(multiplayer.get_unique_id())
	if me == null or me.is_bot:
		return -1                      # pure observer: no fog
	for p in players.values():
		if p.team == me.team and p.alive:
			return me.team
	return -1                          # whole team dead: nothing left to hide

func _build_fog() -> void:
	_fog_tex = _make_cone_texture()
	_canvas_mod = CanvasModulate.new()
	_canvas_mod.color = G.FOG_DARKNESS
	add_child(_canvas_mod)

## A cone pointing along +X with a soft edge, plus a bubble at the origin, baked
## once into a light texture. Rotating the light to `facing` does the rest.
func _make_cone_texture() -> ImageTexture:
	var n := FOG_TEX_SIZE
	var c := (n - 1) * 0.5
	var half := deg_to_rad(G.VISION_HALF_ANGLE)
	var soften := deg_to_rad(11.0)
	var bubble := G.VISION_BUBBLE / G.VISION_RANGE
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var d := Vector2(x - c, y - c) / c
			var r := d.length()
			var v := 0.0
			if r <= 1.0:
				var cone_t := clampf((half + soften - absf(d.angle())) / soften, 0.0, 1.0)
				var bub_t := clampf((bubble + 0.06 - r) / 0.06, 0.0, 1.0)
				v = maxf(cone_t, bub_t) * pow(clampf(1.0 - r, 0.0, 1.0), 0.55)
			img.set_pixel(x, y, Color(v, v, v, v))
	return ImageTexture.create_from_image(img)

func clear_fog_lights() -> void:
	for id in _fog_lights:
		var lt = _fog_lights[id]
		if is_instance_valid(lt):
			lt.queue_free()
	_fog_lights.clear()

func _update_fog() -> void:
	if _fog_tex == null:
		return
	# F6: everything fog costs, off in one keypress, so its share of the frame
	# time is a measurement rather than an argument.
	if not Dbg.flags["fog"]:
		_canvas_mod.color = Color.WHITE
		for p in players.values():
			p.visible = true
		for fx in projectiles.get_children():
			fx.visible = true
		if not _fog_lights.is_empty():
			clear_fog_lights()
		return
	var team := _view_team()
	_canvas_mod.color = Color.WHITE if team < 0 else G.FOG_DARKNESS

	# Gameplay half: an enemy you cannot see is not drawn. Corpses follow the
	# same rule, so a body is information you have to go and look at.
	Dbg.begin("fog-vis")
	for p in players.values():
		p.visible = (p.team == team) or is_visible_to_team(p.global_position, team)
	# A projectile you can trace back to an unseen caster is a leak.
	for fx in projectiles.get_children():
		fx.visible = is_visible_to_team(fx.global_position, team)
	Dbg.end("fog-vis")

	# Cosmetic half: one cone light per living teammate.
	Dbg.begin("fog-light")
	for p in players.values():
		var want: bool = team >= 0 and p.team == team and p.alive
		var lt = _fog_lights.get(p.slot_id)
		if want and lt == null:
			lt = PointLight2D.new()
			lt.texture = _fog_tex
			lt.texture_scale = G.VISION_RANGE / ((FOG_TEX_SIZE - 1) * 0.5)
			lt.color = Color(1.0, 0.96, 0.88)
			lt.energy = 0.50
			lt.shadow_enabled = true
			lt.shadow_filter = Light2D.SHADOW_FILTER_PCF5
			add_child(lt)
			_fog_lights[p.slot_id] = lt
		elif not want and lt != null:
			lt.queue_free()
			_fog_lights.erase(p.slot_id)
			lt = null
		if lt != null:
			lt.global_position = p.global_position
			lt.rotation = p.facing.angle()
			# F7: 2D shadows are the expensive half of a light. Separating the
			# two switches tells you which one to attack.
			lt.shadow_enabled = Dbg.flags["shadows"]
	Dbg.end("fog-light")

# --- callbacks from MatchManager ---------------------------------------------

func on_round_start() -> void:
	clear_fog_lights()
	_attach_camera()
	hud.on_round_start()

func on_death(p) -> void:
	if p == local_player():
		_attach_camera()

func on_slot_changed() -> void:
	clear_fog_lights()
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
		# A press eaten here never reaches the host, so the host log would show
		# nothing at all. Record it on the client instead.
		if event.is_action_pressed("ability") or event.is_action_pressed("interact"):
			Dbg.ev("input", "swallowed", {"why": "phase",
				"phase": G.phase_name(mm.phase)})
		return
	if event.is_action_pressed("ability"):
		var aim: Vector2 = me.get_global_mouse_position() - me.global_position
		if aim.length() < 1.0:
			aim = me.facing
		if me.cd <= 0.0:
			# Issue #3: drop the channel locally too, so the ring clears now
			# rather than after the round trip. Re-press E to start again.
			me.set_channel(false)
			mm.request_cast(aim.angle())
		else:
			Dbg.ev("input", "swallowed", {"why": "cooldown", "left": me.cd})
	elif event.is_action_pressed("interact"):
		Dbg.ev("input", "interact", {"down": true})
		me.set_channel(true)
	elif event.is_action_released("interact"):
		Dbg.ev("input", "interact", {"down": false})
		me.set_channel(false)
