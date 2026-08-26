extends Node
## Deterministic test of the objective rules that a live bot match rarely
## reaches: poison timeout, "attacker wipe does not end a poisoned round", and
## rescue restoring the round timer.
##
## Combat is switched off (bot brains detached, everyone parked) so the only
## thing moving the match forward is the poison/rescue logic under test.

const SPEEDUP := 16
const STAGE_LIMIT := 40.0

var failures := []
var notes := []
var m: Node2D = null
var mm: Node = null
var stage := "boot"
var t := 0.0
var atk_team := -1
var caster = null
var rescuer = null
var rt_at_poison := 0.0

func _ready() -> void:
	Engine.max_fps = 0
	Engine.physics_ticks_per_second = 60 * SPEEDUP
	Engine.time_scale = float(SPEEDUP)
	Engine.max_physics_steps_per_frame = 64
	print("=== objective rules: poison timeout / wipe / rescue ===")
	var err := Net.host_game(38219)
	if err != "":
		_fail("could not host: %s" % err)
		_finish()
		return
	var roster := []
	var bot_id := -1
	for team in 2:
		for role in G.ROLE_NAMES.size():
			roster.append({"id": bot_id, "name": "%s-%s" % [G.TEAM_NAMES[team],
				G.ROLE_LETTERS[role]], "team": team, "role": role, "is_bot": true})
			bot_id -= 1
	Net.roster = roster
	Net.match_running = true
	stage = "wait_live"
	get_tree().change_scene_to_file("res://scenes/Match.tscn")

func _fail(msg: String) -> void:
	failures.append(msg)

func _side_players(side: int) -> Array:
	var out := []
	for p in m.players.values():
		if G.side_of(p.team, mm.round_num) == side:
			out.append(p)
	return out

## Detach every bot brain and park everyone on their spawn so nothing shoots.
func _pacify() -> void:
	var idx := [0, 0]
	for p in m.players.values():
		p.bot = null
		p.bot_dir = Vector2.ZERO
		var side := G.side_of(p.team, mm.round_num)
		var tiles: Array = G.ATTACK_SPAWN_TILES if side == G.Side.ATTACK \
			else G.DEFEND_SPAWN_TILES
		var i: int = idx[side]
		idx[side] = i + 1
		p.global_position = G.tile_px(tiles[i % tiles.size()])
		p.last_pos = p.global_position
		mm.set_channel_input(p.slot_id, false)

func _park_on(p, pos: Vector2) -> void:
	p.global_position = pos
	p.net_pos = pos
	p.last_pos = pos

func _process(delta: float) -> void:
	if mm == null:
		m = get_tree().root.get_node_or_null("Match")
		if m == null:
			return
		mm = m.get_node_or_null("MatchManager")
		return
	if not is_instance_valid(mm):
		return
	t += delta
	if t > STAGE_LIMIT:
		_fail("stage '%s' timed out" % stage)
		_finish()
		return
	# Bot brains are rebuilt on every round start; keep them off.
	for p in m.players.values():
		if p.bot != null:
			p.bot = null
			p.bot_dir = Vector2.ZERO

	match stage:
		"wait_live":
			if mm.phase == G.Phase.LIVE:
				atk_team = G.attacker_team(mm.round_num)
				_pacify()
				caster = _side_players(G.Side.ATTACK)[0]
				_park_on(caster, m.royals[1].global_position + Vector2(20, 0))
				mm.set_channel_input(caster.slot_id, true)
				_go("await_poison")
		"await_poison":
			if mm.poison_active:
				if mm.poison_royal != 1:
					_fail("poisoned royal %d, expected the Queen (1)" % mm.poison_royal)
				notes.append("poison cast completed in %.1fs (spec: %.0fs channel)"
					% [t, G.POISON_CAST_TIME])
				# Spec §2/§10: wiping the attackers must NOT end a poisoned round.
				for p in _side_players(G.Side.ATTACK):
					p.alive = false
				_go("await_no_end")
			elif t > G.POISON_CAST_TIME + 2.0:
				_fail("poison never completed after %.1fs of channelling" % t)
				_finish()
		"await_no_end":
			if mm.phase != G.Phase.LIVE:
				_fail("round ended after an attacker wipe while poison was active")
				_finish()
			elif t > 3.0:
				notes.append("attacker wipe with poison active did not end the round")
				_go("await_timeout")
		"await_timeout":
			if mm.phase == G.Phase.ROUND_END:
				if not String(mm.last_round_reason).ends_with("poisoned"):
					_fail("round ended as '%s', expected a poison kill"
						% mm.last_round_reason)
				if mm.last_round_winner != atk_team:
					_fail("poison completed but %s won"
						% G.TEAM_NAMES[mm.last_round_winner])
				if m.royals[1].alive:
					_fail("poison completed but the Queen is still alive")
				notes.append("poison timeout killed the Queen and gave the round to %s"
					% G.TEAM_NAMES[atk_team])
				_go("wait_live2")
			elif t > G.POISON_DELAY + 4.0:
				_fail("poison timer never fired (%.1fs elapsed)" % t)
				_finish()
		"wait_live2":
			if mm.phase == G.Phase.LIVE:
				_pacify()
				caster = _side_players(G.Side.ATTACK)[0]
				_park_on(caster, m.royals[0].global_position + Vector2(20, 0))
				mm.set_channel_input(caster.slot_id, true)
				_go("await_poison2")
		"await_poison2":
			if mm.poison_active:
				rt_at_poison = mm.round_time
				rescuer = _side_players(G.Side.DEFEND)[0]
				_park_on(rescuer, m.royals[0].global_position + Vector2(-20, 0))
				mm.set_channel_input(rescuer.slot_id, true)
				_go("await_rescue")
			elif t > G.POISON_CAST_TIME + 2.0:
				_fail("second poison never completed")
				_finish()
		"await_rescue":
			if not mm.poison_active:
				if not m.royals[0].alive:
					_fail("rescue succeeded but the King died anyway")
				if mm.phase != G.Phase.LIVE:
					_fail("rescue ended the round; it should continue")
				notes.append("rescue cleared the poison in %.1fs (spec: %.0fs channel)"
					% [t, G.RESCUE_TIME])
				_go("await_resume")
			elif t > G.RESCUE_TIME + 2.0:
				_fail("rescue never completed after %.1fs" % t)
				_finish()
		"await_resume":
			if t > 1.0:
				if mm.round_time >= rt_at_poison:
					_fail("round timer did not resume after the rescue (%.1f -> %.1f)"
						% [rt_at_poison, mm.round_time])
				else:
					notes.append("round timer resumed from where it stopped (%.0fs -> %.0fs)"
						% [rt_at_poison, mm.round_time])
				_finish()

func _go(next: String) -> void:
	stage = next
	t = 0.0

func _finish() -> void:
	print("")
	for n in notes:
		print("  ok  " + n)
	if failures.is_empty():
		print("\nPASS — objective rules hold\n")
		get_tree().quit(0)
	else:
		for f in failures:
			printerr("  FAIL  " + f)
		print("\n%d FAILURE(S)\n" % failures.size())
		get_tree().quit(1)
