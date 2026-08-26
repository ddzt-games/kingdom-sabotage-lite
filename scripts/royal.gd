extends Node2D
## King (index 0) / Queen (index 1). Stationary objective NPCs.

var index := 0
var alive := true
var poisoned := false
var pulse := 0.0

func _process(delta: float) -> void:
	pulse = fmod(pulse + delta, 1.0)
	queue_redraw()

func royal_name() -> String:
	return G.ROYAL_NAMES[index]

func base_color() -> Color:
	return Color(0.92, 0.78, 0.25) if index == 0 else Color(0.72, 0.45, 0.92)

func _draw() -> void:
	var font := ThemeDB.fallback_font

	# Interaction ring so players can see the ~80px cast zone.
	var ring := Color(1, 1, 1, 0.12)
	if poisoned:
		ring = Color(0.45, 0.95, 0.35, 0.30 + 0.15 * sin(pulse * TAU))
	draw_arc(Vector2.ZERO, G.INTERACT_RADIUS, 0, TAU, 48, ring, 2.0)

	if not alive:
		draw_circle(Vector2.ZERO, 16.0, Color(0.2, 0.2, 0.2, 0.6))
		draw_line(Vector2(-12, -12), Vector2(12, 12), Color(0.8, 0.2, 0.2), 3.0)
		draw_line(Vector2(-12, 12), Vector2(12, -12), Color(0.8, 0.2, 0.2), 3.0)
		draw_string(font, Vector2(-30, 34), royal_name() + " slain",
			HORIZONTAL_ALIGNMENT_CENTER, 60, 11, Color(0.9, 0.4, 0.4))
		return

	var col := base_color()
	if poisoned:
		col = col.lerp(Color(0.35, 0.9, 0.3), 0.45 + 0.2 * sin(pulse * TAU))
	draw_circle(Vector2.ZERO, 18.0, col)
	draw_arc(Vector2.ZERO, 18.0, 0, TAU, 28, Color(0, 0, 0, 0.75), 2.0)

	# Crown.
	var crown := PackedVector2Array([
		Vector2(-14, -18), Vector2(-9, -27), Vector2(-4, -20),
		Vector2(0, -30), Vector2(4, -20), Vector2(9, -27), Vector2(14, -18),
	])
	draw_colored_polygon(crown, col.lightened(0.25))
	draw_polyline(crown, Color(0, 0, 0, 0.7), 1.5)

	draw_string(font, Vector2(-30, 34), royal_name(),
		HORIZONTAL_ALIGNMENT_CENTER, 60, 12, Color(1, 1, 1, 0.85))
