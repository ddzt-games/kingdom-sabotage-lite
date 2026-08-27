extends Control
## Team + role pick. Host presses Start; empty slots become bots.

var _lists := []       # [VBoxContainer, VBoxContainer]
var _role_btns := []
var _start: Button
var _info: Label

func _ready() -> void:
	Net.lobby_changed.connect(_refresh)
	_build()
	_refresh()

func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.09, 0.08, 0.10)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 60
	root.offset_right = -60
	root.offset_top = 30
	root.offset_bottom = -30
	root.add_theme_constant_override("separation", 12)
	add_child(root)

	var title := Label.new()
	title.text = "LOBBY"
	title.add_theme_font_size_override("font_size", 28)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	root.add_child(title)

	_info = Label.new()
	_info.add_theme_font_size_override("font_size", 13)
	_info.add_theme_color_override("font_color", Color(1, 1, 1, 0.6))
	_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	root.add_child(_info)

	# --- two team columns
	var cols := HBoxContainer.new()
	cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cols.add_theme_constant_override("separation", 20)
	root.add_child(cols)
	for t in 2:
		var col := VBoxContainer.new()
		col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cols.add_child(col)

		var head := Label.new()
		head.text = "%s  (%s first half)" % [G.TEAM_NAMES[t],
			"ATTACK" if t == G.Team.MADA else "DEFEND"]
		head.add_theme_font_size_override("font_size", 19)
		head.add_theme_color_override("font_color", G.TEAM_COLORS[t])
		head.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col.add_child(head)

		var list := VBoxContainer.new()
		list.size_flags_vertical = Control.SIZE_EXPAND_FILL
		col.add_child(list)
		_lists.append(list)

		var pick := Button.new()
		pick.text = "Join %s" % G.TEAM_NAMES[t]
		pick.pressed.connect(_on_pick_team.bind(t))
		col.add_child(pick)

	# --- role row
	var role_label := Label.new()
	role_label.text = "Role  (one of each per team)"
	role_label.add_theme_font_size_override("font_size", 13)
	role_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.6))
	role_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	root.add_child(role_label)

	var roles := HBoxContainer.new()
	roles.alignment = BoxContainer.ALIGNMENT_CENTER
	roles.add_theme_constant_override("separation", 8)
	root.add_child(roles)
	for r in G.ROLE_NAMES.size():
		var b := Button.new()
		var ab: Dictionary = G.ABILITIES[r]
		b.text = "      %s — %s" % [G.ROLE_NAMES[r], ab["name"]]
		b.custom_minimum_size = Vector2(200, 38)
		b.pressed.connect(_on_pick_role.bind(r))
		var icon := _role_icon(r, 13.0, 20.0)
		icon.position = Vector2(10, 9)
		icon.size = Vector2(20, 20)
		b.add_child(icon)
		roles.add_child(b)
		_role_btns.append(b)

	# --- footer
	var footer := HBoxContainer.new()
	footer.alignment = BoxContainer.ALIGNMENT_CENTER
	footer.add_theme_constant_override("separation", 12)
	root.add_child(footer)

	var back := Button.new()
	back.text = "Leave"
	back.pressed.connect(func():
		Net.leave()
		get_tree().change_scene_to_file("res://scenes/MainMenu.tscn"))
	footer.add_child(back)

	_start = Button.new()
	_start.text = "Start Match"
	_start.custom_minimum_size = Vector2(220, 44)
	_start.pressed.connect(func(): Net.start_match())
	footer.add_child(_start)

## Draws the class silhouette (issue #1) so the shape is learned in the lobby,
## before it has to be read mid-fight.
func _role_icon(role: int, r: float, box: float, team: int = -1) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(box, box)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var col: Color = Color(0.85, 0.85, 0.88) if team < 0 else G.TEAM_COLORS[team]
	c.draw.connect(func():
		var mid := Vector2(box, box) * 0.5
		var pts := PackedVector2Array()
		for v in G.role_polygon(role, r):
			pts.append(v + mid)
		c.draw_colored_polygon(pts, col)
		G.draw_role_mark(c, role, mid, r, Color(0, 0, 0, 0.5)))
	return c

func _on_pick_team(t: int) -> void:
	Net.request_team(t)

func _on_pick_role(r: int) -> void:
	Net.request_role(r)

func _refresh() -> void:
	if _lists.size() < 2:
		return
	var me := multiplayer.get_unique_id()
	var roster: Array = Net.build_roster() if multiplayer.is_server() else []

	for t in 2:
		for child in _lists[t].get_children():
			child.queue_free()

	# Show the real roster on the host (humans + the bots that will fill in);
	# clients only know the human lobby.
	var rows := []
	if roster.is_empty():
		for id in Net.lobby:
			var e: Dictionary = Net.lobby[id]
			rows.append({"id": id, "name": e["name"], "team": e["team"],
				"role": e["role"], "is_bot": false})
	else:
		rows = roster

	for row in rows:
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 8)
		if row["role"] >= 0:
			line.add_child(_role_icon(row["role"], 10.0, 22.0, row["team"]))
		var l := Label.new()
		var role_txt: String = G.ROLE_NAMES[row["role"]] if row["role"] >= 0 else "—"
		var tag := "  (bot)" if row["is_bot"] else ""
		if row["id"] == me and not row["is_bot"]:
			tag = "  ← you"
		l.text = "%s — %s%s" % [row["name"], role_txt, tag]
		l.add_theme_font_size_override("font_size", 15)
		if row["is_bot"]:
			l.add_theme_color_override("font_color", Color(1, 1, 1, 0.45))
		line.add_child(l)
		_lists[row["team"]].add_child(line)

	var mine: Dictionary = Net.lobby.get(me, {})
	var my_team: int = mine.get("team", 0)
	var my_role: int = mine.get("role", -1)
	for r in _role_btns.size():
		var taken := false
		for id in Net.lobby:
			if id != me and Net.lobby[id]["team"] == my_team and Net.lobby[id]["role"] == r:
				taken = true
		_role_btns[r].disabled = taken
		_role_btns[r].modulate = Color(1, 1, 0.6) if r == my_role else Color.WHITE

	var humans := Net.lobby.size()
	_info.text = "%d human%s connected — empty slots are filled by bots" % [
		humans, "" if humans == 1 else "s"]
	_start.visible = multiplayer.is_server()
