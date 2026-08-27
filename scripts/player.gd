extends CharacterBody2D
## One combatant. The owning peer simulates its own movement and streams
## position to the host; the host simulates bots and owns all HP/damage.

var slot_id := 0
var pname := "P"
var team := 0
var role := 0
var is_bot := false

var hp := G.MAX_HP
var alive := true
var facing := Vector2.RIGHT
var cd := 0.0
var frozen := true

# Channelling (poison / rescue). Progress itself is host-side; this is display.
var channel_kind := ""
var channel_t := 0.0
var channel_total := 1.0
var channel_input := false

var net_pos := Vector2.ZERO   # newest snapshot
var net_prev := Vector2.ZERO  # where we were when it arrived
var _net_t := 0.0             # seconds since that snapshot
var _net_span := 1.0 / 30.0   # seconds the previous snapshot gap actually took
var bot = null                # BotBrain, host only
var bot_dir := Vector2.ZERO   # host-side desired movement for bots
var last_pos := Vector2.ZERO
var moved_recently := false

var _flash := 0.0
var _swing := 0.0
var _heal_fx := 0.0

func setup(d: Dictionary) -> void:
	slot_id = int(d["id"])
	pname = String(d["name"])
	team = int(d["team"])
	role = int(d["role"])
	is_bot = bool(d["is_bot"])
	name = "S" + str(slot_id).replace("-", "n")

func _ready() -> void:
	collision_layer = G.L_PLAYER
	collision_mask = G.L_WALL
	var shape := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = G.PLAYER_RADIUS
	shape.shape = circle
	add_child(shape)
	teleport(global_position)
	z_index = 5

func is_local() -> bool:
	return not is_bot and slot_id == multiplayer.get_unique_id()

func team_color() -> Color:
	return G.TEAM_COLORS[team]

func _physics_process(delta: float) -> void:
	# Wrapper only, so the early returns inside _tick() cannot skip the timer.
	var t0 := Time.get_ticks_usec()
	_tick(delta)
	Dbg.add_us("player-phys", Time.get_ticks_usec() - t0)

func _tick(delta: float) -> void:
	if cd > 0.0:
		cd = max(0.0, cd - delta)
	_flash = max(0.0, _flash - delta * 4.0)
	_swing = max(0.0, _swing - delta * 6.0)
	_heal_fx = max(0.0, _heal_fx - delta * 2.0)
	if channel_kind != "":
		channel_t = min(channel_total, channel_t + delta)

	if not alive:
		velocity = Vector2.ZERO
		queue_redraw()
		return

	if is_local():
		_local_move(delta)
	elif is_bot and multiplayer.is_server():
		velocity = bot_dir * G.MOVE_SPEED
		move_and_slide()
	else:
		_interpolate(delta)

	if multiplayer.is_server():
		moved_recently = global_position.distance_to(last_pos) > 1.5
		last_pos = global_position

	queue_redraw()

## Hard reset of both the simulated and the interpolated position. Round starts
## and spawns must not be smoothed across — that draws everyone sliding to their
## spawn point through the walls.
func teleport(pos: Vector2) -> void:
	global_position = pos
	net_pos = pos
	net_prev = pos
	last_pos = pos
	_net_t = 0.0

## A snapshot arrived for somebody else. Blend from wherever we are now toward
## it rather than restarting from the old snapshot, so a late packet stretches
## the motion instead of snapping it backwards.
func push_net_pos(pos: Vector2, ang: float) -> void:
	net_prev = global_position
	net_pos = pos
	facing = Vector2.from_angle(ang)
	# Blend across the gap we actually measured, not the one we hoped for.
	_net_span = clampf(_net_t, 0.02, 0.25)
	_net_t = 0.0

## Constant-velocity interpolation across the measured snapshot gap. The old
## `lerp(net_pos, delta * 18)` was an exponential chase: it never arrived, so
## remote players permanently trailed where the host said they were and you
## swung at ghosts. This one lands on the target exactly as the next snapshot
## is due.
##
## Deliberately no extrapolation past the last snapshot: the host runs this same
## path for remote humans, so anything we invent here becomes an authoritative
## position that nobody actually reported.
func _interpolate(delta: float) -> void:
	_net_t += delta
	if _net_t > 0.5:
		# Way past due — the connection hiccuped. Snap; smoothing a gap this
		# large just draws a long confident lie.
		global_position = net_pos
		return
	global_position = net_prev.lerp(net_pos, clampf(_net_t / _net_span, 0.0, 1.0))

func _local_move(delta: float) -> void:
	var dir := Vector2.ZERO
	if not frozen:
		dir = Input.get_vector("move_left", "move_right", "move_up", "move_down")
	if dir != Vector2.ZERO and channel_input:
		# Spec: moving cancels the channel.
		set_channel(false)
	velocity = dir * G.MOVE_SPEED
	move_and_slide()
	var aim := get_global_mouse_position() - global_position
	if aim.length() > 4.0:
		facing = aim.normalized()
	elif dir != Vector2.ZERO:
		facing = dir.normalized()

func set_channel(on: bool) -> void:
	if channel_input == on:
		return
	channel_input = on
	if is_local():
		Dbg.ev("chan", "input", {"on": on})
	var mm := get_tree().root.get_node_or_null("Match/MatchManager")
	if mm == null:
		return
	if multiplayer.is_server():
		mm.set_channel_input(slot_id, on)
	else:
		mm.rpc_id(1, "c_channel", on)

func apply_damage_visual() -> void:
	_flash = 1.0

func play_swing() -> void:
	_swing = 1.0

func play_heal() -> void:
	_heal_fx = 1.0

func _draw() -> void:
	var t0 := Time.get_ticks_usec()
	_paint()
	Dbg.add_us("player-draw", Time.get_ticks_usec() - t0)

func _paint() -> void:
	var font := ThemeDB.fallback_font

	if not alive:
		draw_circle(Vector2.ZERO, G.PLAYER_RADIUS, Color(0.25, 0.25, 0.28, 0.45))
		draw_line(Vector2(-8, -8), Vector2(8, 8), Color(0, 0, 0, 0.5), 2.0)
		draw_line(Vector2(-8, 8), Vector2(8, -8), Color(0, 0, 0, 0.5), 2.0)
		return

	if _heal_fx > 0.0:
		draw_arc(Vector2.ZERO, G.PLAYER_RADIUS + 8.0, 0, TAU, 24,
			Color(0.4, 1.0, 0.5, _heal_fx * 0.9), 3.0)

	var body := team_color()
	if _flash > 0.0:
		body = body.lerp(Color.WHITE, _flash * 0.8)
	# Shape carries the class, colour carries the team (issue #1).
	var shape := G.role_polygon(role, G.PLAYER_RADIUS)
	draw_colored_polygon(shape, body)
	var outline := shape.duplicate()
	outline.append(shape[0])
	draw_polyline(outline, Color(0, 0, 0, 0.8), 2.0)
	G.draw_role_mark(self, role, Vector2.ZERO, G.PLAYER_RADIUS, Color(0, 0, 0, 0.45))

	# Facing nub.
	draw_line(facing * (G.PLAYER_RADIUS - 2.0), facing * (G.PLAYER_RADIUS + 8.0),
		Color(0.95, 0.95, 0.95, 0.9), 3.0)

	if _swing > 0.0:
		var a := facing.angle()
		var half := deg_to_rad(G.ABILITIES[G.Role.KNIGHT]["arc_deg"])
		draw_arc(Vector2.ZERO, G.ABILITIES[G.Role.KNIGHT]["max_range"],
			a - half, a + half, 16, Color(1, 1, 0.8, _swing), 4.0)

	# HP bar.
	var w := 30.0
	var frac := clampf(hp / G.MAX_HP, 0.0, 1.0)
	var top := Vector2(-w * 0.5, -G.PLAYER_RADIUS - 12.0)
	draw_rect(Rect2(top, Vector2(w, 4)), Color(0, 0, 0, 0.6))
	draw_rect(Rect2(top, Vector2(w * frac, 4)),
		Color(0.35, 0.85, 0.35) if frac > 0.35 else Color(0.9, 0.4, 0.25))

	if is_local():
		draw_arc(Vector2.ZERO, G.PLAYER_RADIUS + 4.0, 0, TAU, 24,
			Color(1, 1, 1, 0.55), 1.5)

	draw_string(font, Vector2(-28, -G.PLAYER_RADIUS - 16.0), pname,
		HORIZONTAL_ALIGNMENT_CENTER, 56, 10, Color(1, 1, 1, 0.8))

	if channel_kind != "":
		var pct := clampf(channel_t / max(0.01, channel_total), 0.0, 1.0)
		var col := Color(0.6, 0.9, 0.4) if channel_kind == "poison" else Color(0.4, 0.8, 1.0)
		draw_arc(Vector2.ZERO, G.PLAYER_RADIUS + 12.0, -PI * 0.5,
			-PI * 0.5 + TAU * pct, 32, col, 4.0)
