extends Node
## Live two-process networking test — client half. Verifies the replicated
## state a joining peer actually depends on: roster hand-off, position
## snapshots, match state, and the cast request round trip.

const PORT := 38221
const LIMIT := 60.0

var failures := []
var notes := []
var m: Node2D = null
var mm: Node = null
var stage := "connect"
var t := 0.0
var total := 0.0
var probe_id := 0
var probe_pos := Vector2.ZERO
var rt_mark := 0.0

func _ready() -> void:
	print("=== net: client ===")
	var err := Net.join_game("127.0.0.1", PORT)
	if err != "":
		_fail("join failed: %s" % err)
		_finish()

func _fail(msg: String) -> void:
	failures.append(msg)

func _go(next: String) -> void:
	stage = next
	t = 0.0

func _process(delta: float) -> void:
	t += delta
	total += delta
	if total > LIMIT:
		_fail("client timed out at stage '%s'" % stage)
		_finish()
		return

	if mm == null:
		m = get_tree().root.get_node_or_null("Match")
		if m == null:
			return
		mm = m.get_node_or_null("MatchManager")
		if mm != null:
			notes.append("received the roster and loaded the match (%d players)"
				% m.players.size())
			if m.players.size() != G.TEAM_SIZE * 2:
				_fail("expected 8 players in the roster, got %d" % m.players.size())
			_go("wait_live")
		return

	match stage:
		"wait_live":
			var me = m.local_player()
			if me == null:
				if t > 5.0:
					_fail("no local player — the roster never assigned this peer")
					_finish()
				return
			if mm.phase == G.Phase.LIVE:
				notes.append("local player is %s (%s), phase reached LIVE on round %d"
					% [me.pname, G.ROLE_NAMES[me.role], mm.round_num])
				# Pick a host-simulated bot to watch for position replication.
				for p in m.players.values():
					if p.is_bot:
						probe_id = p.slot_id
						probe_pos = p.global_position
						break
				rt_mark = mm.round_time
				_go("watch")
		"watch":
			if t < 2.0:
				return
			var probe = m.players.get(probe_id)
			if probe == null:
				_fail("probe bot vanished")
				_finish()
				return
			if probe.global_position.distance_to(probe_pos) < 20.0:
				_fail("bot positions are not replicating (moved %.1fpx in 2s)"
					% probe.global_position.distance_to(probe_pos))
			else:
				notes.append("position snapshots arriving (bot moved %.0fpx in 2s)"
					% probe.global_position.distance_to(probe_pos))
			if mm.round_time >= rt_mark:
				_fail("match state not replicating (round timer stuck at %.1f)" % rt_mark)
			else:
				notes.append("match state replicating (timer %.0fs -> %.0fs)"
					% [rt_mark, mm.round_time])
			_go("cast")
		"cast":
			var me = m.local_player()
			if me == null or not me.alive:
				_fail("local player died before the cast test")
				_finish()
				return
			if t < 0.1:
				return
			if m.projectiles.get_child_count() == 0 and t < 1.0:
				mm.request_cast(0.0)
				return
			if m.projectiles.get_child_count() > 0:
				notes.append("cast request round-tripped: host spawned a projectile")
			else:
				_fail("cast request produced no projectile after 1s")
			_finish()

func _finish() -> void:
	print("")
	for n in notes:
		print("  ok  [client] " + n)
	if failures.is_empty():
		print("\nCLIENT PASS\n")
		get_tree().quit(0)
	else:
		for f in failures:
			printerr("  FAIL  [client] " + f)
		get_tree().quit(1)
