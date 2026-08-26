extends Node
## Live two-process networking test — host half. Runs at real time because
## ENet delivery is real-time; speeding the clock would starve the sockets.

const PORT := 38221
const LIMIT := 60.0

var failures := []
var notes := []
var m: Node2D = null
var mm: Node = null
var t := 0.0
var started := false
var client_id := -1
var saw_human := false

func _ready() -> void:
	print("=== net: host ===")
	var err := Net.host_game(PORT)
	if err != "":
		_fail("host failed: %s" % err)
		_finish()

func _process(delta: float) -> void:
	t += delta
	if t > LIMIT:
		_fail("host timed out at stage: %s" % ("lobby" if not started else ("waiting for client slot" if not saw_human else "waiting for disconnect")))
		_finish()
		return

	if not started:
		for id in Net.lobby:
			if id != 1:
				client_id = id
		if client_id > 0 and t > 3.0:
			notes.append("client %d joined the lobby as '%s'"
				% [client_id, Net.lobby[client_id]["name"]])
			started = true
			Net.start_match()
		return

	if mm == null:
		m = get_tree().root.get_node_or_null("Match")
		if m == null:
			return
		mm = m.get_node_or_null("MatchManager")
		return

	# 1) while connected the client must own a real, non-bot slot
	# 2) when it drops, spec §6 says the body instantly becomes a bot and the
	#    match carries on
	var cp = m.players.get(client_id)
	if cp == null:
		_fail("client %d has no player in the match" % client_id)
		_finish()
		return

	if not saw_human:
		if cp.is_bot:
			_fail("client %d was a bot from the start" % client_id)
			_finish()
			return
		saw_human = true
		notes.append("client owns a live slot: %s (%s, team %s)"
			% [cp.pname, G.ROLE_NAMES[cp.role], G.TEAM_NAMES[cp.team]])
		notes.append("match running with %d players on round %d"
			% [m.players.size(), mm.round_num])
		return

	if cp.is_bot:
		notes.append("client disconnect converted the slot to '%s'" % cp.pname)
		if m.players.size() != G.TEAM_SIZE * 2:
			_fail("roster shrank to %d after the disconnect" % m.players.size())
		if mm.phase == G.Phase.NONE:
			_fail("match stalled after the disconnect")
		else:
			notes.append("match continued after the disconnect (round %d, phase %d)"
				% [mm.round_num, mm.phase])
		_finish()

func _fail(msg: String) -> void:
	failures.append(msg)

func _finish() -> void:
	print("")
	for n in notes:
		print("  ok  [host] " + n)
	if failures.is_empty():
		print("\nHOST PASS\n")
		get_tree().quit(0)
	else:
		for f in failures:
			printerr("  FAIL  [host] " + f)
		get_tree().quit(1)
