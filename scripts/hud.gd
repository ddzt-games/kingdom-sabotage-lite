extends CanvasLayer
## All match UI, built in code: score, timers, HP, ability cooldown, kill feed,
## round banner and the match-end panel.

var m: Node2D
var mm: Node

var _score: Label
var _timer: Label
var _round: Label
var _side: Label
var _feed: Label
var _hint: Label
var _banner: Label
var _banner_sub: Label
var _banner_box: Panel
var _ability: Control
var _hpbar: Control
var _end_box: Panel
var _end_title: Label
var _end_score: Label
var _end_btn: Button
var _end_note: Label

var _banner_t := 0.0

func bind(match_root: Node2D, manager: Node) -> void:
	m = match_root
	mm = manager
	_build()

# --- construction ------------------------------------------------------------

func _mk_label(text: String, size: int, col: Color, align: int) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	l.add_theme_constant_override("shadow_offset_x", 1)
	l.add_theme_constant_override("shadow_offset_y", 1)
	l.horizontal_alignment = align
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

## Anchor a control and give it an explicit box; Labels with zero height clip.
func _place(c: Control, preset: int, l: float, t: float, r: float, b: float) -> void:
	c.set_anchors_preset(preset)
	c.offset_left = l
	c.offset_top = t
	c.offset_right = r
	c.offset_bottom = b

func _build() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# --- top bar
	var top := Panel.new()
	_place(top, Control.PRESET_TOP_WIDE, 380, 0, -380, 78)
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top)

	_score = _mk_label("0 — 0", 24, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER)
	_place(_score, Control.PRESET_TOP_WIDE, 0, 4, 0, 34)
	top.add_child(_score)

	_timer = _mk_label("1:30", 30, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER)
	_place(_timer, Control.PRESET_TOP_WIDE, 0, 30, 0, 70)
	top.add_child(_timer)

	_round = _mk_label("Round 1", 13, Color(1, 1, 1, 0.75), HORIZONTAL_ALIGNMENT_LEFT)
	_place(_round, Control.PRESET_TOP_LEFT, 10, 52, 150, 74)
	top.add_child(_round)

	_side = _mk_label("", 13, Color(1, 1, 1, 0.75), HORIZONTAL_ALIGNMENT_RIGHT)
	_place(_side, Control.PRESET_TOP_RIGHT, -230, 52, -10, 74)
	top.add_child(_side)

	# --- kill feed (top right)
	_feed = _mk_label("", 13, Color(1, 1, 1, 0.85), HORIZONTAL_ALIGNMENT_RIGHT)
	_place(_feed, Control.PRESET_TOP_RIGHT, -430, 90, -14, 180)
	_feed.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	root.add_child(_feed)

	# --- bottom-left HP + ability
	_hpbar = Control.new()
	_place(_hpbar, Control.PRESET_BOTTOM_LEFT, 20, -84, 260, -52)
	_hpbar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hpbar.draw.connect(_draw_hp)
	root.add_child(_hpbar)

	_ability = Control.new()
	_place(_ability, Control.PRESET_BOTTOM_LEFT, 20, -44, 300, -20)
	_ability.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ability.draw.connect(_draw_ability)
	root.add_child(_ability)

	_hint = _mk_label("", 15, Color(1, 0.95, 0.7), HORIZONTAL_ALIGNMENT_CENTER)
	_place(_hint, Control.PRESET_BOTTOM_WIDE, 0, -132, 0, -104)
	root.add_child(_hint)

	# --- round banner
	_banner_box = Panel.new()
	_place(_banner_box, Control.PRESET_CENTER_TOP, -320, 130, 320, 240)
	_banner_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_banner_box.visible = false
	root.add_child(_banner_box)

	_banner = _mk_label("", 32, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER)
	_place(_banner, Control.PRESET_TOP_WIDE, 0, 14, 0, 60)
	_banner_box.add_child(_banner)

	_banner_sub = _mk_label("", 16, Color(1, 1, 1, 0.85), HORIZONTAL_ALIGNMENT_CENTER)
	_place(_banner_sub, Control.PRESET_TOP_WIDE, 8, 64, -8, 100)
	_banner_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_banner_box.add_child(_banner_sub)

	# --- match end
	_end_box = Panel.new()
	_place(_end_box, Control.PRESET_CENTER, -260, -140, 260, 140)
	_end_box.visible = false
	root.add_child(_end_box)

	_end_title = _mk_label("", 30, Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER)
	_place(_end_title, Control.PRESET_TOP_WIDE, 8, 40, -8, 92)
	_end_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_end_box.add_child(_end_title)

	_end_score = _mk_label("", 20, Color(1, 1, 1, 0.85), HORIZONTAL_ALIGNMENT_CENTER)
	_place(_end_score, Control.PRESET_TOP_WIDE, 8, 130, -8, 164)
	_end_box.add_child(_end_score)

	_end_btn = Button.new()
	_end_btn.text = "Back to Lobby"
	_place(_end_btn, Control.PRESET_CENTER_BOTTOM, -110, -84, 110, -44)
	_end_btn.pressed.connect(func(): Net.return_to_lobby())
	_end_box.add_child(_end_btn)

	_end_note = _mk_label("", 13, Color(1, 1, 1, 0.6), HORIZONTAL_ALIGNMENT_CENTER)
	_place(_end_note, Control.PRESET_CENTER_BOTTOM, -180, -36, 180, -12)
	_end_box.add_child(_end_note)

# --- per-frame ---------------------------------------------------------------

func on_round_start() -> void:
	_banner_t = G.FREEZE_TIME

func _process(delta: float) -> void:
	if mm == null:
		return
	Dbg.begin("hud")
	_tick(delta)
	Dbg.end("hud")

func _tick(delta: float) -> void:
	_banner_t = max(0.0, _banner_t - delta)
	_update_top()
	_update_banner()
	_update_hint()
	_feed.text = "\n".join(mm.feed)
	_hpbar.queue_redraw()
	_ability.queue_redraw()
	_update_end()

func _my_team() -> int:
	var me = m.players.get(multiplayer.get_unique_id())
	return me.team if me != null else 0

func _update_top() -> void:
	var mada: int = mm.wins[0]
	var truv: int = mm.wins[1]
	_score.text = "Mada %d   —   %d Truv" % [mada, truv]
	_round.text = "Round %d / %d" % [mm.round_num, G.MAX_ROUNDS]

	if mm.poison_active:
		_timer.text = G.fmt_time(mm.poison_timer)
		_timer.add_theme_color_override("font_color", Color(0.45, 0.95, 0.35))
	else:
		_timer.text = G.fmt_time(mm.round_time)
		_timer.add_theme_color_override("font_color", Color.WHITE)

	var side := G.side_of(_my_team(), mm.round_num)
	var side_txt := "ATTACK — poison a royal" if side == G.Side.ATTACK \
		else "DEFEND — protect the royals"
	_side.text = side_txt
	_side.add_theme_color_override("font_color", G.TEAM_COLORS[_my_team()])

func _update_banner() -> void:
	if mm.phase == G.Phase.FREEZE and _banner_t > 0.0:
		_banner_box.visible = true
		var side := G.side_of(_my_team(), mm.round_num)
		_banner.text = "ROUND %d" % mm.round_num
		_banner_sub.text = "You are %s   ·   %s" % [
			"ATTACKING" if side == G.Side.ATTACK else "DEFENDING",
			"Mada %d — %d Truv" % [mm.wins[0], mm.wins[1]]]
		if mm.round_num == G.SWAP_AFTER_ROUND + 1:
			_banner_sub.text += "   ·   SIDES SWAPPED"
	elif mm.phase == G.Phase.ROUND_END:
		_banner_box.visible = true
		var w: int = mm.last_round_winner
		if w >= 0:
			_banner.text = "%s WIN" % G.TEAM_NAMES[w].to_upper()
		else:
			_banner.text = "ROUND OVER"
		_banner_sub.text = "%s   ·   Mada %d — %d Truv" % [
			mm.last_round_reason, mm.wins[0], mm.wins[1]]
	else:
		_banner_box.visible = false

func _update_hint() -> void:
	var me = m.local_player()
	if me == null:
		_hint.text = "Spectating — SPACE to switch view"
		return
	if not me.alive:
		_hint.text = "You are dead — SPACE to switch view"
		return
	if mm.phase == G.Phase.FREEZE:
		_hint.text = "Get ready…"
		return
	_hint.text = ""
	if mm.phase != G.Phase.LIVE:
		return
	var side := G.side_of(me.team, mm.round_num)
	for i in m.royals.size():
		var r = m.royals[i]
		if not r.alive:
			continue
		if me.global_position.distance_to(r.global_position) > G.INTERACT_RADIUS:
			continue
		if side == G.Side.ATTACK and not mm.poison_active:
			_hint.text = "Hold E to poison the %s (3s)" % r.royal_name()
		elif side == G.Side.DEFEND and mm.poison_active and mm.poison_royal == i:
			_hint.text = "Hold E to rescue the %s (5s)" % r.royal_name()

func _update_end() -> void:
	if mm.phase != G.Phase.MATCH_END:
		_end_box.visible = false
		return
	_end_box.visible = true
	if mm.winner_team == -1:
		_end_title.text = "DRAW"
	elif mm.winner_team >= 0:
		_end_title.text = "%s WIN THE MATCH" % G.TEAM_NAMES[mm.winner_team].to_upper()
	_end_score.text = "Mada %d  —  %d Truv" % [mm.wins[0], mm.wins[1]]
	_end_btn.visible = multiplayer.is_server()
	_end_note.text = "" if multiplayer.is_server() else "Waiting for the host…"

# --- custom drawing ----------------------------------------------------------

func _draw_hp() -> void:
	var me = m.players.get(multiplayer.get_unique_id())
	if me == null:
		return
	var w := 220.0
	var h := 22.0
	var frac := clampf(me.hp / G.MAX_HP, 0.0, 1.0)
	_hpbar.draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), Color(0, 0, 0, 0.6))
	_hpbar.draw_rect(Rect2(Vector2(2, 2), Vector2((w - 4) * frac, h - 4)),
		Color(0.35, 0.85, 0.35) if frac > 0.35 else Color(0.9, 0.35, 0.25))
	_hpbar.draw_rect(Rect2(Vector2.ZERO, Vector2(w, h)), Color(1, 1, 1, 0.25), false, 1.0)
	_hpbar.draw_string(ThemeDB.fallback_font, Vector2(8, 16),
		"%d / %d" % [int(ceil(me.hp)), int(G.MAX_HP)],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(1, 1, 1, 0.9))

func _draw_ability() -> void:
	var me = m.players.get(multiplayer.get_unique_id())
	if me == null:
		return
	var ab: Dictionary = G.ABILITIES[me.role]
	var c := Vector2(22, 0)
	var r := 20.0
	var ready: bool = me.cd <= 0.0
	_ability.draw_circle(c, r, Color(0.12, 0.12, 0.15, 0.9))
	_ability.draw_arc(c, r, 0, TAU, 28,
		Color(1, 0.9, 0.5) if ready else Color(1, 1, 1, 0.25), 2.0)
	if not ready:
		var pct: float = me.cd / float(ab["cd"])
		_ability.draw_arc(c, r - 5.0, -PI * 0.5, -PI * 0.5 + TAU * (1.0 - pct),
			28, Color(0.5, 0.8, 1.0, 0.9), 5.0)
	# Same silhouette the player wears, so the mapping is learned once (issue #1).
	var shape := G.role_polygon(me.role, 11.0)
	var pts := PackedVector2Array()
	for v in shape:
		pts.append(v + c)
	var tint := Color(1, 1, 1, 1.0 if ready else 0.45)
	_ability.draw_colored_polygon(pts, G.TEAM_COLORS[me.team] * tint)
	G.draw_role_mark(_ability, me.role, c, 11.0, Color(0, 0, 0, 0.5))
	_ability.draw_string(ThemeDB.fallback_font, Vector2(50, -4),
		"%s  \u2014  %s  [Q]" % [G.ROLE_NAMES[me.role], ab["name"]],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1, 1, 1, 0.9))
	_ability.draw_string(ThemeDB.fallback_font, Vector2(50, 14),
		"%.1fs cooldown" % float(ab["cd"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
		Color(1, 1, 1, 0.55))
