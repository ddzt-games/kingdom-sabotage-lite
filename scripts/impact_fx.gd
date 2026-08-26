extends Node2D
## Tiny expanding ring where a projectile died. Purely cosmetic, self-freeing.

var kind := "fireball"
var t := 0.0
var life := 0.28

func _ready() -> void:
	z_index = 7

func _process(delta: float) -> void:
	t += delta
	if t >= life:
		queue_free()
		return
	queue_redraw()

func _draw() -> void:
	var k := t / life
	var col := Color(1.0, 0.55, 0.2, 1.0 - k) if kind == "fireball" \
		else Color(0.9, 0.9, 0.8, 1.0 - k)
	var r: float = (26.0 if kind == "fireball" else 10.0) * (0.35 + k)
	draw_arc(Vector2.ZERO, r, 0, TAU, 20, col, 3.0 * (1.0 - k) + 0.5)
