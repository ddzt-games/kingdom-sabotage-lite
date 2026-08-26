extends Node
## Boots each screen with a windowed renderer and saves PNGs for eyeballing.

var shots := []
var i := 0
var t := 0.0

func _ready() -> void:
	shots = [
		{"scene": "res://scenes/MainMenu.tscn", "wait": 1.0, "out": "user://01_menu.png"},
		{"scene": "res://scenes/Lobby.tscn", "wait": 1.0, "out": "user://02_lobby.png"},
		{"scene": "res://scenes/Match.tscn", "wait": 6.0, "out": "user://03_match.png"},
		{"scene": "", "wait": 12.0, "out": "user://04_match_live.png"},
	]
	Net.host_game(38230)
	# Peer 1 plays as a human Sorcerer so the player HUD is exercised.
	var roster := [{"id": 1, "name": "You", "team": 0, "role": 0, "is_bot": false}]
	var bot_id := -1
	for team in 2:
		for role in G.ROLE_NAMES.size():
			if team == 0 and role == 0:
				continue
			roster.append({"id": bot_id, "name": "%s-%s" % [G.TEAM_NAMES[team],
				G.ROLE_LETTERS[role]], "team": team, "role": role, "is_bot": true})
			bot_id -= 1
	Net.roster = roster
	Net.match_running = true
	_load(0)

func _load(n: int) -> void:
	i = n
	t = 0.0
	if i >= shots.size():
		get_tree().quit(0)
		return
	if shots[i]["scene"] != "":
		get_tree().change_scene_to_file(shots[i]["scene"])

func _process(delta: float) -> void:
	if i >= shots.size():
		return
	t += delta
	if t < shots[i]["wait"]:
		return
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(ProjectSettings.globalize_path("user://").path_join(
		String(shots[i]["out"]).get_file()))
	print("saved %s" % shots[i]["out"])
	_load(i + 1)
