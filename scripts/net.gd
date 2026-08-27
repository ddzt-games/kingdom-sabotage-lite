extends Node
## Autoload "Net" — ENet listen-server, lobby state, roster hand-off to Match.
## The host (peer 1) is authoritative for everything in here; clients only ask.

const DEFAULT_PORT := 27015
const MAX_CLIENTS := 7   # + the host = 8 peers

signal lobby_changed
signal status(msg: String)

var nickname := "Player"
var is_host := false
var connected := false
var lobby := {}          # peer_id -> {name, team, role}
var roster := []         # frozen at match start: [{id, name, team, role, is_bot}]
var match_running := false
var kick_reason := ""

func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_ok)
	multiplayer.connection_failed.connect(_on_connected_fail)
	multiplayer.server_disconnected.connect(_on_server_disconnected)

# --- session lifecycle -------------------------------------------------------

func host_game(port: int = DEFAULT_PORT) -> String:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		return "Could not open port %d (error %d)" % [port, err]
	multiplayer.multiplayer_peer = peer
	is_host = true
	connected = true
	match_running = false
	Dbg.ev("net", "hosting", {"port": port, "as": nickname})
	lobby = {1: _blank_entry(nickname)}
	_rebalance()
	lobby_changed.emit()
	return ""

func join_game(address: String, port: int = DEFAULT_PORT) -> String:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port)
	if err != OK:
		return "Could not reach %s:%d (error %d)" % [address, port, err]
	multiplayer.multiplayer_peer = peer
	is_host = false
	connected = false
	lobby = {}
	Dbg.ev("net", "joining", {"addr": address, "port": port, "as": nickname})
	return ""

func leave() -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	is_host = false
	connected = false
	match_running = false
	lobby.clear()
	roster.clear()

func _blank_entry(who: String) -> Dictionary:
	return {"name": who, "team": G.Team.MADA, "role": -1}

# --- signal handlers ---------------------------------------------------------

func _on_peer_connected(id: int) -> void:
	Dbg.ev("net", "peer-connected", {"id": id, "mid_match": match_running})
	if not multiplayer.is_server():
		return
	# Their name arrives with c_hello; seed a placeholder so the slot exists.
	lobby[id] = _blank_entry("Player %d" % id)
	_rebalance()
	_push_lobby()
	if match_running:
		# Spec: mid-match joiners spectate, then take a bot slot next round.
		rpc_id(id, "s_enter_match", roster)
		var mm := _match_manager()
		if mm != null:
			mm.queue_join(id, lobby[id]["name"])

func _on_peer_disconnected(id: int) -> void:
	Dbg.ev("net", "peer-disconnected", {"id": id})
	if not multiplayer.is_server():
		return
	lobby.erase(id)
	_push_lobby()
	var mm := _match_manager()
	if mm != null:
		mm.peer_left(id)

func _on_connected_ok() -> void:
	connected = true
	Dbg.ev("net", "connected", {"id": multiplayer.get_unique_id()})
	rpc_id(1, "c_hello", nickname)
	status.emit("Connected.")

func _on_connected_fail() -> void:
	connected = false
	multiplayer.multiplayer_peer = null
	Dbg.ev("net", "connect-failed")
	status.emit("Connection failed.")

func _on_server_disconnected() -> void:
	Dbg.ev("net", "host-gone")
	kick_reason = "Host disconnected"
	leave()
	get_tree().change_scene_to_file("res://scenes/MainMenu.tscn")

func _match_manager() -> Node:
	return get_tree().root.get_node_or_null("Match/MatchManager")

# --- lobby (host authoritative) ----------------------------------------------

@rpc("any_peer", "call_remote", "reliable")
func c_hello(who: String) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not lobby.has(id):
		lobby[id] = _blank_entry(who)
	else:
		lobby[id]["name"] = who.substr(0, 16)
	_rebalance()
	_push_lobby()

@rpc("any_peer", "call_remote", "reliable")
func c_set_team(team: int) -> void:
	if not multiplayer.is_server() or match_running:
		return
	var id := multiplayer.get_remote_sender_id()
	_set_team(id, team)

@rpc("any_peer", "call_remote", "reliable")
func c_set_role(role: int) -> void:
	if not multiplayer.is_server() or match_running:
		return
	var id := multiplayer.get_remote_sender_id()
	_set_role(id, role)

func request_team(team: int) -> void:
	if multiplayer.is_server():
		_set_team(1, team)
	else:
		rpc_id(1, "c_set_team", team)

func request_role(role: int) -> void:
	if multiplayer.is_server():
		_set_role(1, role)
	else:
		rpc_id(1, "c_set_role", role)

func _set_team(id: int, team: int) -> void:
	if not lobby.has(id) or team < 0 or team > 1:
		return
	if _team_count(team) >= G.TEAM_SIZE and lobby[id]["team"] != team:
		return
	lobby[id]["team"] = team
	if _role_taken(team, lobby[id]["role"], id):
		lobby[id]["role"] = -1
	_rebalance()
	_push_lobby()

func _set_role(id: int, role: int) -> void:
	if not lobby.has(id) or role < 0 or role >= G.ROLE_NAMES.size():
		return
	if _role_taken(lobby[id]["team"], role, id):
		return   # spec: no duplicate roles per team
	lobby[id]["role"] = role
	_push_lobby()

func _team_count(team: int) -> int:
	var n := 0
	for e in lobby.values():
		if e["team"] == team:
			n += 1
	return n

func _role_taken(team: int, role: int, except_id: int) -> bool:
	if role < 0:
		return false
	for id in lobby:
		if id != except_id and lobby[id]["team"] == team and lobby[id]["role"] == role:
			return true
	return false

## Give anyone with no role (or a role that just got stolen) a free one.
func _rebalance() -> void:
	for id in lobby:
		if lobby[id]["role"] < 0:
			for r in G.ROLE_NAMES.size():
				if not _role_taken(lobby[id]["team"], r, id):
					lobby[id]["role"] = r
					break

func _push_lobby() -> void:
	rpc("s_lobby", lobby)
	lobby_changed.emit()

@rpc("authority", "call_remote", "reliable")
func s_lobby(data: Dictionary) -> void:
	lobby = data
	lobby_changed.emit()

# --- match start -------------------------------------------------------------

## Builds the final 4v4 roster: humans keep their picks, bots fill the rest
## with the roles nobody took. Bot ids are negative so they never clash.
func build_roster() -> Array:
	var out := []
	var next_bot := -1
	for team in 2:
		var taken := {}
		var members := []
		for id in lobby:
			if lobby[id]["team"] == team:
				members.append(id)
		members.sort()
		for id in members:
			if out.size() >= (team + 1) * G.TEAM_SIZE:
				break
			var role: int = lobby[id]["role"]
			if role < 0 or taken.has(role):
				role = -1
				for r in G.ROLE_NAMES.size():
					if not taken.has(r):
						role = r
						break
			taken[role] = true
			out.append({"id": id, "name": lobby[id]["name"], "team": team,
				"role": role, "is_bot": false})
		for r in G.ROLE_NAMES.size():
			if taken.has(r):
				continue
			taken[r] = true
			out.append({"id": next_bot, "name": "%s Bot" % G.ROLE_NAMES[r],
				"team": team, "role": r, "is_bot": true})
			next_bot -= 1
	return out

func start_match() -> void:
	if not multiplayer.is_server():
		return
	roster = build_roster()
	match_running = true
	Dbg.ev("net", "match-start", {"roster": roster.size(),
		"humans": lobby.size()})
	rpc("s_start_match", roster)
	s_start_match(roster)

@rpc("authority", "call_remote", "reliable")
func s_start_match(data: Array) -> void:
	roster = data
	match_running = true
	get_tree().change_scene_to_file("res://scenes/Match.tscn")

## Mid-match joiner: load the match as a spectator; MatchManager slots them in
## at the next round start.
@rpc("authority", "call_remote", "reliable")
func s_enter_match(data: Array) -> void:
	roster = data
	match_running = true
	get_tree().change_scene_to_file("res://scenes/Match.tscn")

func return_to_lobby() -> void:
	if not multiplayer.is_server():
		return
	match_running = false
	rpc("s_return_to_lobby")
	s_return_to_lobby()

@rpc("authority", "call_remote", "reliable")
func s_return_to_lobby() -> void:
	match_running = false
	get_tree().change_scene_to_file("res://scenes/Lobby.tscn")
