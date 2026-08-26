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

var net_pos := Vector2.ZERO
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
	net_pos = global_position
	last_pos = global_position
	z_index = 5

func is_local() -> bool:
	return not is_bot and slot_id == multiplayer.get_unique_id()

func team_color() -> Color:
	return G.TEAM_COLORS[team]

func _physics_process(delta: float) -> void:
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
		global_position = global_position.lerp(net_pos, min(1.0, delta * 18.0))

	if multiplayer.is_server():
		moved_recently = global_position.distance_to(last_pos) > 1.5
		last_pos = global_position

	queue_redraw()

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
	var font := ThemeDB.fallback_font
	var fsize := 12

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
	draw_circle(Vector2.ZERO, G.PLAYER_RADIUS, body)
	draw_arc(Vector2.ZERO, G.PLAYER_RADIUS, 0, TAU, 24, Color(0, 0, 0, 0.75), 2.0)

	# Facing nub.
	draw_line(facing * (G.PLAYER_RADIUS - 2.0), facing * (G.PLAYER_RADIUS + 8.0),
		Color(0.95, 0.95, 0.95, 0.9), 3.0)

	if _swing > 0.0:
		var a := facing.angle()
		var half := deg_to_rad(G.ABILITIES[G.Role.KNIGHT]["arc_deg"])
		draw_arc(Vector2.ZERO, G.ABILITIES[G.Role.KNIGHT]["max_range"],
			a - half, a + half, 16, Color(1, 1, 0.8, _swing), 4.0)

	var letter: String = G.ROLE_LETTERS[role]
	draw_string(font, Vector2(-4, 5), letter, HORIZONTAL_ALIGNMENT_LEFT, -1,
		fsize + 2, Color(0, 0, 0, 0.85))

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
