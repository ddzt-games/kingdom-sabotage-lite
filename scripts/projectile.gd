extends Area2D
## Straight-line projectile. Every peer simulates it identically; only the host
## resolves hits and tells everyone when it dies.

var proj_id := 0
var kind := "fireball"
var dir := Vector2.RIGHT
var speed := 350.0
var damage := 34.0
var max_range := 500.0
var splash := 0.0
var owner_id := 0
var owner_team := 0
var travelled := 0.0
var authoritative := false
var _done := false

signal expired(p, at_pos, hit_player)

func _finish(at_pos: Vector2, hit) -> void:
	if _done:
		return
	_done = true
	set_physics_process(false)
	expired.emit(self, at_pos, hit)

func _ready() -> void:
	collision_layer = 0
	collision_mask = G.L_WALL | G.L_PLAYER
	monitoring = true
	var shape := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = 7.0 if kind == "fireball" else 4.0
	shape.shape = circle
	add_child(shape)
	z_index = 6

func _physics_process(delta: float) -> void:
	if _done:
		return
	var step := speed * delta
	global_position += dir * step
	travelled += step
	queue_redraw()
	if travelled >= max_range:
		_finish(global_position, null)
		return
	# Walls kill the projectile on every peer (deterministic, no desync).
	for body in get_overlapping_bodies():
		if body is StaticBody2D:
			_finish(global_position, null)
			return
		if authoritative and body.has_method("is_local") and body.alive:
			if body.team != owner_team:
				_finish(global_position, body)
				return

func _draw() -> void:
	if kind == "fireball":
		draw_circle(Vector2.ZERO, 7.0, Color(1.0, 0.55, 0.15))
		draw_circle(Vector2.ZERO, 3.5, Color(1.0, 0.9, 0.6))
		draw_arc(Vector2.ZERO, 9.0, 0, TAU, 16, Color(1.0, 0.35, 0.1, 0.6), 2.0)
	else:
		var a := dir * 9.0
		draw_line(-a, a, Color(0.95, 0.95, 0.85), 3.0)
		draw_line(-a, -a * 0.4, Color(0.6, 0.45, 0.3), 3.0)
