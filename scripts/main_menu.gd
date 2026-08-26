extends Control
## Nickname, Host, Join (direct IP), Quit. No matchmaking — spec §6.

var _nick: LineEdit
var _addr: LineEdit
var _port: LineEdit
var _status: Label

func _ready() -> void:
	Net.status.connect(_on_status)
	multiplayer.connected_to_server.connect(_on_joined)
	_build()
	if Net.kick_reason != "":
		_status.text = Net.kick_reason
		Net.kick_reason = ""

func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.09, 0.08, 0.10)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_CENTER)
	box.offset_left = -190
	box.offset_right = 190
	box.offset_top = -190
	box.offset_bottom = 190
	box.add_theme_constant_override("separation", 10)
	add_child(box)

	var title := Label.new()
	title.text = "KINGDOM SABOTAGE"
	title.add_theme_font_size_override("font_size", 32)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)

	var sub := Label.new()
	sub.text = "Mada vs Truv  ·  4v4  ·  first to 6"
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", Color(1, 1, 1, 0.55))
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(sub)

	box.add_child(_spacer(14))
	box.add_child(_caption("Nickname"))
	_nick = LineEdit.new()
	_nick.text = "Player"
	_nick.max_length = 16
	box.add_child(_nick)

	box.add_child(_spacer(10))
	var host_btn := Button.new()
	host_btn.text = "Host Match"
	host_btn.custom_minimum_size = Vector2(0, 40)
	host_btn.pressed.connect(_on_host)
	box.add_child(host_btn)

	box.add_child(_spacer(10))
	box.add_child(_caption("Host address"))
	var row := HBoxContainer.new()
	_addr = LineEdit.new()
	_addr.text = "127.0.0.1"
	_addr.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_addr)
	_port = LineEdit.new()
	_port.text = str(Net.DEFAULT_PORT)
	_port.custom_minimum_size = Vector2(70, 0)
	row.add_child(_port)
	box.add_child(row)

	var join_btn := Button.new()
	join_btn.text = "Join Match"
	join_btn.custom_minimum_size = Vector2(0, 36)
	join_btn.pressed.connect(_on_join)
	box.add_child(join_btn)

	box.add_child(_spacer(16))
	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 13)
	_status.add_theme_color_override("font_color", Color(1, 0.75, 0.5))
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 40)
	box.add_child(_status)

	var quit_btn := Button.new()
	quit_btn.text = "Quit"
	quit_btn.pressed.connect(func(): get_tree().quit())
	box.add_child(quit_btn)

func _caption(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", Color(1, 1, 1, 0.6))
	return l

func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c

func _on_status(msg: String) -> void:
	if is_instance_valid(_status):
		_status.text = msg

func _on_host() -> void:
	Net.nickname = _nick.text.strip_edges()
	if Net.nickname == "":
		Net.nickname = "Player"
	var err := Net.host_game(int(_port.text))
	if err != "":
		_status.text = err
		return
	get_tree().change_scene_to_file("res://scenes/Lobby.tscn")

func _on_join() -> void:
	Net.nickname = _nick.text.strip_edges()
	if Net.nickname == "":
		Net.nickname = "Player"
	var err := Net.join_game(_addr.text.strip_edges(), int(_port.text))
	if err != "":
		_status.text = err
		return
	_status.text = "Connecting to %s…" % _addr.text.strip_edges()

func _on_joined() -> void:
	get_tree().change_scene_to_file("res://scenes/Lobby.tscn")
