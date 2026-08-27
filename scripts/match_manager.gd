extends Node
## Host-authoritative match logic: round state machine, timers, poison/rescue
## channels, damage, win checks, bots and network snapshots.
##
## Clients run none of this — they receive state and render it.

const BotBrain := preload("res://scripts/bot_brain.gd")
const Projectile := preload("res://scripts/projectile.gd")

## Positions are 16 bytes per player, so 30Hz costs a few KB/s and buys a
## visibly shorter interpolation gap. State is bulkier and mostly cosmetic
## (hp bars, channel rings tick locally), so it stays cheaper.
const SNAP_DT := 1.0 / 30.0
const STATE_DT := 1.0 / 15.0
const START_TIMEOUT := 8.0

var m: Node2D

# --- replicated match state --------------------------------------------------
var phase: int = G.Phase.NONE
var round_num := 1
var wins := [0, 0]
var round_time := G.ROUND_TIME
var phase_t := 0.0
var poison_active := false
var poison_royal := -1
var poison_timer := 0.0
var winner_team := -2                  # -2 = undecided, -1 = draw
var last_round_winner := -1
var last_round_reason := ""
var feed := []                         # last 3 kill-feed lines
var channels := {}                     # royal idx -> {id, kind, t, total}

# --- host-only ---------------------------------------------------------------
var _started := false
var _wait_t := 0.0
var _ready_peers := {}
var _pending_joins := []
var _next_proj := 1
var _projectiles := {}
var _snap_acc := 0.0
var _state_acc := 0.0
var _cpos_acc := 0.0

# --- client-side prediction ---------------------------------------------------
# Ghost projectile ids count down from -1 so they can never collide with the
# host's, which count up from 1.
var _predict_next := -1
var _predict_pending := false
var _predict_pid := 0

func _ready() -> void:
	m = get_parent()

func announce_ready() -> void:
	if multiplayer.is_server():
		_ready_peers[1] = true
	else:
		rpc_id(1, "c_ready")

@rpc("any_peer", "call_remote", "reliable")
func c_ready() -> void:
	if multiplayer.is_server():
		_ready_peers[multiplayer.get_remote_sender_id()] = true

# =============================================================================
# main loop
# =============================================================================

func _physics_process(delta: float) -> void:
	# Every Dbg line downstream of here is stamped with this, so no event is ever
	# orphaned from the round and phase it happened in.
	Dbg.ctx["round"] = round_num
	Dbg.ctx["phase"] = G.phase_name(phase)
	Dbg.ctx["rt"] = poison_timer if poison_active else round_time
	Dbg.begin("mm-tick")
	if multiplayer.is_server():
		_server_tick(delta)
	else:
		_client_tick(delta)
	Dbg.end("mm-tick")

func _server_tick(delta: float) -> void:
	if not _started:
		_wait_t += delta
		if _all_peers_ready() or _wait_t > START_TIMEOUT:
			_started = true
			round_num = 1
			wins = [0, 0]
			winner_team = -2
			_start_round()
		return

	match phase:
		G.Phase.FREEZE:
			phase_t -= delta
			if phase_t <= 0.0:
				_set_phase(G.Phase.LIVE)
		G.Phase.LIVE:
			_tick_bots(delta)
			_tick_channels(delta)       # rescue resolves before the poison tick
			_tick_timers(delta)
			_check_win()
		G.Phase.ROUND_END:
			phase_t -= delta
			if phase_t <= 0.0:
				_next_round()
		G.Phase.MATCH_END:
			pass

	_snap_acc += delta
	if _snap_acc >= SNAP_DT:
		_snap_acc = 0.0
		Dbg.hit("tx_pos")
		rpc("s_positions", _pack_positions())
	_state_acc += delta
	if _state_acc >= STATE_DT:
		_state_acc = 0.0
		Dbg.hit("tx_state")
		rpc("s_state", _pack_state())

func _client_tick(delta: float) -> void:
	var me = m.local_player()
	if me == null or not me.alive:
		return
	_cpos_acc += delta
	if _cpos_acc >= SNAP_DT:
		_cpos_acc = 0.0
		Dbg.hit("tx_pos")
		rpc_id(1, "c_pos", me.global_position.x, me.global_position.y,
			me.facing.angle())

func _all_peers_ready() -> bool:
	for id in multiplayer.get_peers():
		if not _ready_peers.has(id):
			return false
	return true

# =============================================================================
# round flow
# =============================================================================

func _set_phase(p: int) -> void:
	Dbg.ev("round", "phase", {"from": G.phase_name(phase), "to": G.phase_name(p)})
	phase = p
	for pl in m.players.values():
		pl.frozen = (phase != G.Phase.LIVE)

func _start_round() -> void:
	_apply_pending_joins()
	channels.clear()
	poison_active = false
	poison_royal = -1
	poison_timer = 0.0
	round_time = G.ROUND_TIME
	_clear_projectiles()

	var spawn_index := [0, 0]
	var positions := {}
	for p in m.players.values():
		var side := G.side_of(p.team, round_num)
		var tiles: Array = G.ATTACK_SPAWN_TILES if side == G.Side.ATTACK else G.DEFEND_SPAWN_TILES
		var i: int = spawn_index[side]
		spawn_index[side] = i + 1
		positions[p.slot_id] = G.tile_px(tiles[i % tiles.size()]) \
			+ Vector2((i / tiles.size()) * 26, 0)

	Dbg.ev("round", "start", {"n": round_num, "wins": wins,
		"att": G.TEAM_NAMES[G.attacker_team(round_num)], "players": m.players.size()})
	_apply_round_start(round_num, wins, positions)
	_assign_bots()
	rpc("s_round_start", round_num, wins, positions)

func _apply_round_start(rn: int, w: Array, positions: Dictionary) -> void:
	round_num = rn
	wins = w.duplicate()
	phase = G.Phase.FREEZE
	phase_t = G.FREEZE_TIME
	round_time = G.ROUND_TIME
	poison_active = false
	poison_royal = -1
	poison_timer = 0.0
	channels.clear()
	_predict_pending = false
	_predict_pid = 0
	for r in m.royals:
		r.alive = true
		r.poisoned = false
	for p in m.players.values():
		p.hp = G.MAX_HP
		p.alive = true
		p.cd = 0.0
		p.channel_kind = ""
		p.channel_input = false
		p.frozen = true
		p.bot_dir = Vector2.ZERO
		if positions.has(p.slot_id):
			p.teleport(positions[p.slot_id])
	m.on_round_start()

func _end_round(team: int, reason: String) -> void:
	if phase != G.Phase.LIVE:
		Dbg.ev("round", "end-ignored", {"team": team, "reason": reason,
			"phase": G.phase_name(phase)})
		return
	# The full picture at the deciding instant — this is the line you read when a
	# round ends and you have no idea why.
	Dbg.ev("round", "end", {"winner": G.TEAM_NAMES[team], "reason": reason,
		"alive0": _alive_count(0), "alive1": _alive_count(1),
		"poison": poison_active, "ptimer": poison_timer, "rt": round_time})
	wins[team] += 1
	last_round_winner = team
	last_round_reason = reason
	phase = G.Phase.ROUND_END
	phase_t = G.ROUND_END_TIME
	channels.clear()
	for p in m.players.values():
		p.channel_kind = ""
		p.channel_input = false
		p.frozen = true
	_push_feed("%s win round %d — %s" % [G.TEAM_NAMES[team], round_num, reason])
	rpc("s_round_end", team, reason, wins)

func _next_round() -> void:
	if wins[0] >= G.WINS_NEEDED or wins[1] >= G.WINS_NEEDED or round_num >= G.MAX_ROUNDS:
		_end_match()
	else:
		round_num += 1
		_start_round()

func _end_match() -> void:
	if wins[0] > wins[1]:
		winner_team = 0
	elif wins[1] > wins[0]:
		winner_team = 1
	else:
		winner_team = -1
	phase = G.Phase.MATCH_END
	Net.match_running = false
	Dbg.ev("round", "match-end", {"winner": winner_team, "wins": wins,
		"rounds": round_num})
	rpc("s_match_end", winner_team, wins)

func _tick_timers(delta: float) -> void:
	if poison_active:
		poison_timer -= delta
		if poison_timer <= 0.0:
			var r = m.royals[poison_royal]
			r.alive = false
			r.poisoned = false
			_push_feed("The %s has fallen to the poison!" % r.royal_name())
			_end_round(G.attacker_team(round_num), "%s poisoned" % r.royal_name())
	else:
		round_time -= delta
		if round_time <= 0.0:
			round_time = 0.0
			var att := G.attacker_team(round_num)
			_end_round(1 - att, "time expired")

## Order matters (spec §10): a rescue that lands on the same tick the poison
## would fire wins, because channels tick before _tick_timers.
##
## While poison is live, wiping the attackers does NOT end the round — that is
## the core CS tension the spec protects. Wiping the defenders still does,
## since nobody is left who could rescue.
func _check_win() -> void:
	if phase != G.Phase.LIVE:
		return
	var att := G.attacker_team(round_num)
	var def := 1 - att
	# Attackers checked first so a simultaneous wipe with no poison goes to the
	# defenders, per spec §10.
	if not poison_active and _alive_count(att) == 0:
		_end_round(def, "attackers eliminated")
	elif _alive_count(def) == 0:
		_end_round(att, "defenders eliminated")

func _alive_count(team: int) -> int:
	var n := 0
	for p in m.players.values():
		if p.team == team and p.alive:
			n += 1
	return n

# =============================================================================
# poison / rescue channels
# =============================================================================

func set_channel_input(id: int, on: bool) -> void:
	if not multiplayer.is_server():
		return
	var p = m.players.get(id)
	if p != null:
		p.channel_input = on

@rpc("any_peer", "call_remote", "reliable")
func c_channel(on: bool) -> void:
	if multiplayer.is_server():
		set_channel_input(multiplayer.get_remote_sender_id(), on)

func _tick_channels(delta: float) -> void:
	for r in range(m.royals.size()):
		var royal = m.royals[r]
		if channels.has(r):
			var ch: Dictionary = channels[r]
			var p = m.players.get(ch["id"])
			var why := _channel_break_reason(p, r)
			if why != "":
				_stop_channel(r, why)
				continue
			ch["t"] += delta
			p.channel_t = ch["t"]
			if ch["t"] >= ch["total"]:
				_complete_channel(r, ch)
		else:
			for p in m.players.values():
				if _can_start_channel(p, r):
					_start_channel(r, p)
					break

func _channel_kind_for(p, r: int) -> String:
	if p == null or not p.alive or not p.channel_input:
		return ""
	var royal = m.royals[r]
	if not royal.alive:
		return ""
	if p.global_position.distance_to(royal.global_position) > G.INTERACT_RADIUS:
		return ""
	var side := G.side_of(p.team, round_num)
	if side == G.Side.ATTACK:
		# Only one poison at a time, and never re-poison the same royal.
		return "" if poison_active else "poison"
	else:
		return "rescue" if (poison_active and poison_royal == r) else ""

func _can_start_channel(p, r: int) -> bool:
	return phase == G.Phase.LIVE and _channel_kind_for(p, r) != ""

## "" while the channel may continue, otherwise why it just died. Channels
## cancelling for invisible reasons is the single most confusing thing in the
## game, so the reason is carried all the way into the log rather than thrown
## away behind a bool.
func _channel_break_reason(p, r: int) -> String:
	if p == null:
		return "no-player"
	if not p.alive:
		return "died"
	if p.moved_recently:
		return "moved"
	var kind := _channel_kind_for(p, r)
	if kind == channels[r]["kind"]:
		return ""
	if kind == "":
		# Narrow it down — "released E" and "walked out of range" feel identical
		# to the player and are completely different bugs.
		if not p.channel_input:
			return "released"
		var royal = m.royals[r]
		if not royal.alive:
			return "royal-dead"
		if p.global_position.distance_to(royal.global_position) > G.INTERACT_RADIUS:
			return "out-of-range"
		return "no-longer-allowed"
	return "kind-changed"

func _start_channel(r: int, p) -> void:
	var kind := _channel_kind_for(p, r)
	var total := G.POISON_CAST_TIME if kind == "poison" else G.RESCUE_TIME
	channels[r] = {"id": p.slot_id, "kind": kind, "t": 0.0, "total": total}
	p.channel_kind = kind
	p.channel_t = 0.0
	p.channel_total = total
	Dbg.ev("chan", "start", {"kind": kind, "who": p.pname, "id": p.slot_id,
		"royal": G.ROYAL_NAMES[r], "total": total})
	rpc("s_channel", r, p.slot_id, kind, total)

func _stop_channel(r: int, why: String = "-") -> void:
	if not channels.has(r):
		return
	var ch: Dictionary = channels[r]
	var p = m.players.get(ch["id"])
	if p != null:
		p.channel_kind = ""
	Dbg.ev("chan", "stop", {"kind": ch["kind"], "id": ch["id"],
		"royal": G.ROYAL_NAMES[r], "at": ch["t"], "of": ch["total"], "why": why})
	channels.erase(r)
	rpc("s_channel", r, 0, "", 0.0)

func _complete_channel(r: int, ch: Dictionary) -> void:
	var royal = m.royals[r]
	var p = m.players.get(ch["id"])
	var who: String = p.pname if p != null else "Someone"
	if ch["kind"] == "poison":
		poison_active = true
		poison_royal = r
		poison_timer = G.POISON_DELAY
		royal.poisoned = true
		_push_feed("%s poisoned the %s!" % [who, royal.royal_name()])
	else:
		poison_active = false
		poison_royal = -1
		poison_timer = 0.0
		royal.poisoned = false
		_push_feed("%s rescued the %s!" % [who, royal.royal_name()])
	Dbg.ev("chan", "complete", {"kind": ch["kind"], "who": who, "id": ch["id"],
		"royal": G.ROYAL_NAMES[r]})
	_stop_channel(r, "completed")

# =============================================================================
# abilities & damage
# =============================================================================

## Local input entry point. The stopwatch starts here and stops in _apply_cast,
## so "cast->visible" on the overlay is exactly the delay the player feels
## between pressing Q and seeing anything happen.
func request_cast(angle: float) -> void:
	Dbg.mark("cast")
	Dbg.mark("cast_ack")
	Dbg.ev("cast", "press", {"angle": rad_to_deg(angle)})
	if multiplayer.is_server():
		_try_cast(1, angle)
	else:
		rpc_id(1, "c_cast", angle)
		_predict_cast(angle)

## Play the cast on the caster's screen NOW instead of one round trip from now.
##
## The host stays authoritative for everything that matters: a predicted
## projectile is non-authoritative, so it cannot damage anyone, and if the host
## rejects the cast the ghost simply flies on and expires by range on its own.
## The only thing we get wrong on a rejection is a cooldown that started early,
## which errs toward being stricter than the host.
func _predict_cast(angle: float) -> void:
	_predict_pending = false
	_predict_pid = 0
	var me = m.local_player()
	if me == null or not me.alive or me.cd > 0.0 or phase != G.Phase.LIVE:
		Dbg.ev("cast", "no-predict", {"reason": "local-gate"})
		return
	var ab: Dictionary = G.ABILITIES[me.role]
	if ab["kind"] == "projectile":
		_predict_pid = _predict_next
		_predict_next -= 1
	_predict_pending = true
	_apply_cast(me.slot_id, angle, _predict_pid)

## Hand the host's projectile id to the ghost we already spawned so the host's
## later s_proj_kill can find it. True means "already played, don't play twice".
func _adopt_prediction(pid: int) -> bool:
	if not _predict_pending:
		return false
	_predict_pending = false
	var ghost_pid := _predict_pid
	_predict_pid = 0
	if ghost_pid == 0:
		return true                       # melee / heal: nothing to re-key
	var ghost = _projectiles.get(ghost_pid)
	_projectiles.erase(ghost_pid)
	if ghost == null or not is_instance_valid(ghost):
		# The ghost already died — a point-blank shot into a wall dies in about
		# one frame, well before the host answers. Still suppress: we have
		# already drawn this shot and its impact, and wall hits are deterministic
		# on every peer, so the host's copy died in the same place. Spawning the
		# confirmed one here would just double-flash in the player's face.
		Dbg.ev("cast", "ghost-gone", {"pid": pid})
		return true
	if pid == 0:
		ghost.queue_free()
		return true
	ghost.proj_id = pid
	_projectiles[pid] = ghost
	return true

@rpc("any_peer", "call_remote", "reliable")
func c_cast(angle: float) -> void:
	if multiplayer.is_server():
		_try_cast(multiplayer.get_remote_sender_id(), angle)

func bot_cast(p, angle: float) -> void:
	_try_cast(p.slot_id, angle)

func _try_cast(id: int, angle: float) -> void:
	# Every rejection path is logged. A cast that silently does nothing is the
	# worst possible feedback, and there are four ways to get one.
	if phase != G.Phase.LIVE:
		Dbg.ev("cast", "reject", {"id": id, "why": "phase",
			"phase": G.phase_name(phase)})
		return
	var p = m.players.get(id)
	if p == null:
		Dbg.ev("cast", "reject", {"id": id, "why": "no-player"})
		return
	if not p.alive:
		Dbg.ev("cast", "reject", {"id": id, "why": "dead"})
		return
	if p.cd > 0.0:
		Dbg.ev("cast", "reject", {"id": id, "why": "cooldown", "left": p.cd})
		return
	var ab: Dictionary = G.ABILITIES[p.role]
	var dir := Vector2.from_angle(angle)
	p.facing = dir
	# Issue #3: casting gives up the channel. Only ever drop the channel this
	# player actually owns, and do it before the ability resolves.
	for r in channels.keys():
		if channels[r]["id"] == p.slot_id:
			_stop_channel(r, "cast")
	p.channel_input = false
	var pid := 0
	if ab["kind"] == "projectile":
		pid = _next_proj
		_next_proj += 1
	rpc("s_cast", id, angle, pid)
	_apply_cast(id, angle, pid)

	match ab["kind"]:
		"melee":
			var half := deg_to_rad(float(ab["arc_deg"]))
			for e in m.players.values():
				if e.team == p.team or not e.alive:
					continue
				var to_e: Vector2 = e.global_position - p.global_position
				if to_e.length() > float(ab["max_range"]) + G.PLAYER_RADIUS:
					continue
				if absf(to_e.angle_to(dir)) > half:
					continue
				_damage(e, float(ab["damage"]), p)
		"heal":
			for a in m.players.values():
				if a.team != p.team or not a.alive:
					continue
				if a.global_position.distance_to(p.global_position) <= float(ab["max_range"]):
					a.hp = min(G.MAX_HP, a.hp + float(ab["heal"]))

func _damage(target, amount: float, source) -> void:
	if not target.alive:
		return
	target.hp -= amount
	Dbg.ev("dmg", "hit", {"src": source.pname if source != null else "world",
		"dst": target.pname, "amt": amount, "hp": max(0.0, target.hp),
		"dist": source.global_position.distance_to(target.global_position) \
			if source != null else 0.0})
	if target.is_bot and target.bot != null and source != null:
		target.bot.alert(source.global_position)
	rpc("s_hit", target.slot_id)
	if target.hp <= 0.0:
		target.hp = 0.0
		target.alive = false
		target.channel_kind = ""
		target.channel_input = false
		var killer: String = source.pname if source != null else "the world"
		Dbg.ev("dmg", "death", {"who": target.pname, "id": target.slot_id,
			"by": killer, "team": target.team,
			"left0": _alive_count(0), "left1": _alive_count(1)})
		_push_feed("%s [%s] killed %s" % [killer,
			G.ROLE_LETTERS[source.role] if source != null else "?", target.pname])
		rpc("s_death", target.slot_id)
		m.on_death(target)

func _spawn_projectile(p, angle: float, pid: int) -> void:
	var ab: Dictionary = G.ABILITIES[p.role]
	var proj = Projectile.new()
	proj.proj_id = pid
	proj.kind = String(ab["proj"])
	proj.dir = Vector2.from_angle(angle)
	proj.speed = float(ab["speed"])
	proj.damage = float(ab["damage"])
	proj.max_range = float(ab["max_range"])
	proj.splash = float(ab["splash"])
	proj.owner_id = p.slot_id
	proj.owner_team = p.team
	proj.authoritative = multiplayer.is_server()
	proj.expired.connect(_on_projectile_expired)
	m.projectiles.add_child(proj)
	proj.global_position = p.global_position + proj.dir * (G.PLAYER_RADIUS + 6.0)
	_projectiles[pid] = proj

func _on_projectile_expired(proj, at_pos: Vector2, hit) -> void:
	if multiplayer.is_server():
		var shooter = m.players.get(proj.owner_id)
		if hit != null:
			_damage(hit, proj.damage, shooter)
		if proj.splash > 0.0:
			for e in m.players.values():
				if e.team == proj.owner_team or not e.alive or e == hit:
					continue
				if e.global_position.distance_to(at_pos) <= proj.splash:
					_damage(e, proj.damage, shooter)
		rpc("s_proj_kill", proj.proj_id, at_pos)
	_kill_projectile(proj.proj_id, at_pos)

func _kill_projectile(pid: int, at_pos: Vector2) -> void:
	var proj = _projectiles.get(pid)
	if proj == null:
		return
	_projectiles.erase(pid)
	m.spawn_impact(at_pos, proj.kind)
	proj.queue_free()

func _clear_projectiles() -> void:
	for pid in _projectiles.keys():
		var proj = _projectiles[pid]
		if is_instance_valid(proj):
			proj.queue_free()
	_projectiles.clear()

# =============================================================================
# bots
# =============================================================================

func _assign_bots() -> void:
	var defender_slot := 0
	for p in m.players.values():
		if not p.is_bot:
			p.bot = null
			continue
		if p.bot == null:
			p.bot = BotBrain.new()
		var side := G.side_of(p.team, round_num)
		if side == G.Side.DEFEND:
			p.bot.setup_defender(p, self, defender_slot)
			defender_slot += 1
		else:
			p.bot.setup_attacker(p, self)

func _setup_single_bot(p) -> void:
	if p.bot == null:
		p.bot = BotBrain.new()
	if G.side_of(p.team, round_num) == G.Side.DEFEND:
		p.bot.setup_defender(p, self, randi() % 4)
	else:
		p.bot.setup_attacker(p, self)

func _tick_bots(delta: float) -> void:
	Dbg.begin("bots")
	_run_bots(delta)
	Dbg.end("bots")

func _run_bots(delta: float) -> void:
	for p in m.players.values():
		if p.is_bot and p.alive and p.bot != null:
			p.bot.tick(delta)
		elif p.is_bot:
			p.bot_dir = Vector2.ZERO

## A human who leaves is replaced in-place by a bot (spec §6).
func peer_left(id: int) -> void:
	if not multiplayer.is_server():
		return
	var p = m.players.get(id)
	if p == null:
		return
	p.is_bot = true
	p.pname = "%s Bot" % G.ROLE_NAMES[p.role]
	p.channel_input = false
	_setup_single_bot(p)
	Dbg.ev("net", "peer-left", {"id": id, "now": p.pname})
	_push_feed("%s disconnected — replaced by a bot" % p.pname)
	rpc("s_to_bot", id, p.pname)

func queue_join(id: int, who: String) -> void:
	if multiplayer.is_server():
		_pending_joins.append({"id": id, "name": who})

## Mid-match joiners take over a bot slot at the next round start (spec §10).
func _apply_pending_joins() -> void:
	for j in _pending_joins:
		var target = null
		for p in m.players.values():
			if p.is_bot:
				if target == null or _human_count(p.team) < _human_count(target.team):
					target = p
		if target == null:
			continue
		var old: int = target.slot_id
		_take_slot(old, j["id"], String(j["name"]))
		rpc("s_slot_taken", old, j["id"], String(j["name"]))
	_pending_joins.clear()

func _human_count(team: int) -> int:
	var n := 0
	for p in m.players.values():
		if p.team == team and not p.is_bot:
			n += 1
	return n

func _take_slot(old_id: int, new_id: int, who: String) -> void:
	var p = m.players.get(old_id)
	if p == null:
		return
	m.players.erase(old_id)
	p.slot_id = new_id
	p.is_bot = false
	p.bot = null
	p.pname = who
	p.name = "S" + str(new_id).replace("-", "n")
	m.players[new_id] = p
	m.on_slot_changed()

# =============================================================================
# feed
# =============================================================================

func _push_feed(text: String) -> void:
	_apply_feed(text)
	rpc("s_feed", text)

func _apply_feed(text: String) -> void:
	feed.append(text)
	while feed.size() > 3:
		feed.pop_front()

# =============================================================================
# network payloads
# =============================================================================

func _pack_positions() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for p in m.players.values():
		out.append(float(p.slot_id))
		out.append(p.global_position.x)
		out.append(p.global_position.y)
		out.append(p.facing.angle())
	return out

func _pack_state() -> Dictionary:
	var hp := {}
	for p in m.players.values():
		hp[p.slot_id] = [p.hp, 1 if p.alive else 0]
	var ch := {}
	for r in channels:
		ch[r] = [channels[r]["id"], channels[r]["kind"], channels[r]["t"],
			channels[r]["total"]]
	return {
		"phase": phase, "round": round_num, "wins": wins, "rt": round_time,
		"pt": phase_t, "pa": poison_active, "pr": poison_royal, "ptm": poison_timer,
		"hp": hp, "ch": ch, "win": winner_team,
		"ra": [m.royals[0].alive, m.royals[1].alive],
	}

@rpc("authority", "call_remote", "unreliable")
func s_positions(data: PackedFloat32Array) -> void:
	Dbg.hit("rx_pos")
	var i := 0
	while i + 3 < data.size():
		var id := int(data[i])
		var p = m.players.get(id)
		if p != null and not p.is_local():
			p.push_net_pos(Vector2(data[i + 1], data[i + 2]), data[i + 3])
		i += 4

@rpc("authority", "call_remote", "unreliable")
func s_state(d: Dictionary) -> void:
	Dbg.hit("rx_state")
	if phase != d["phase"]:
		Dbg.ev("round", "phase", {"from": G.phase_name(phase),
			"to": G.phase_name(d["phase"]), "src": "host"})
	phase = d["phase"]
	round_num = d["round"]
	wins = d["wins"]
	round_time = d["rt"]
	phase_t = d["pt"]
	poison_active = d["pa"]
	poison_royal = d["pr"]
	poison_timer = d["ptm"]
	winner_team = d["win"]
	for r in range(m.royals.size()):
		m.royals[r].alive = d["ra"][r]
		m.royals[r].poisoned = poison_active and poison_royal == r
	for id in d["hp"]:
		var p = m.players.get(id)
		if p != null:
			p.hp = d["hp"][id][0]
			p.alive = d["hp"][id][1] == 1
			p.frozen = (phase != G.Phase.LIVE)
	channels.clear()
	for r in d["ch"]:
		var e: Array = d["ch"][r]
		channels[r] = {"id": e[0], "kind": e[1], "t": e[2], "total": e[3]}

@rpc("authority", "call_remote", "reliable")
func s_round_start(rn: int, w: Array, positions: Dictionary) -> void:
	_apply_round_start(rn, w, positions)

@rpc("authority", "call_remote", "reliable")
func s_round_end(team: int, reason: String, w: Array) -> void:
	Dbg.ev("round", "end", {"winner": G.TEAM_NAMES[team], "reason": reason,
		"src": "host"})
	wins = w.duplicate()
	last_round_winner = team
	last_round_reason = reason
	phase = G.Phase.ROUND_END

@rpc("authority", "call_remote", "reliable")
func s_match_end(team: int, w: Array) -> void:
	winner_team = team
	wins = w.duplicate()
	phase = G.Phase.MATCH_END

@rpc("authority", "call_local", "reliable")
func s_cast(id: int, angle: float, pid: int) -> void:
	if multiplayer.is_server():
		return   # server already ran _apply_cast locally
	var p = m.players.get(id)
	if p != null and p.is_local():
		var ack := Dbg.since("cast_ack")
		Dbg.gauge("confirm", ack)
		Dbg.ev("cast", "confirmed", {"pid": pid, "ms": ack,
			"predicted": _predict_pending})
		if _adopt_prediction(pid):
			return       # already on screen; playing it again would double it
	_apply_cast(id, angle, pid)

func _apply_cast(id: int, angle: float, pid: int) -> void:
	var p = m.players.get(id)
	if p == null:
		return
	if p.is_local():
		# Stopwatch stops here: this is the first frame the local player sees
		# their own ability exist. since() consumes the mark, so the host's
		# later confirmation cannot record a second, inflated sample.
		var ms := Dbg.since("cast")
		if ms >= 0.0:
			Dbg.gauge("visible", ms)
			Dbg.ev("cast", "visible", {"role": G.ROLE_NAMES[p.role], "ms": ms})
	var ab: Dictionary = G.ABILITIES[p.role]
	p.facing = Vector2.from_angle(angle)
	p.cd = float(ab["cd"])
	match ab["kind"]:
		"projectile": _spawn_projectile(p, angle, pid)
		"melee": p.play_swing()
		"heal": p.play_heal()

@rpc("authority", "call_remote", "reliable")
func s_proj_kill(pid: int, at_pos: Vector2) -> void:
	_kill_projectile(pid, at_pos)

@rpc("authority", "call_remote", "reliable")
func s_hit(id: int) -> void:
	var p = m.players.get(id)
	if p != null:
		p.apply_damage_visual()

@rpc("authority", "call_remote", "reliable")
func s_death(id: int) -> void:
	var p = m.players.get(id)
	if p != null:
		p.alive = false
		p.hp = 0.0
		p.channel_kind = ""
		m.on_death(p)

@rpc("authority", "call_remote", "reliable")
func s_channel(r: int, id: int, kind: String, total: float) -> void:
	if kind == "":
		if channels.has(r):
			var prev = m.players.get(channels[r]["id"])
			if prev != null:
				prev.channel_kind = ""
			channels.erase(r)
		return
	channels[r] = {"id": id, "kind": kind, "t": 0.0, "total": total}
	var p = m.players.get(id)
	if p != null:
		p.channel_kind = kind
		p.channel_t = 0.0
		p.channel_total = total

@rpc("authority", "call_remote", "reliable")
func s_feed(text: String) -> void:
	_apply_feed(text)

@rpc("authority", "call_remote", "reliable")
func s_to_bot(id: int, who: String) -> void:
	var p = m.players.get(id)
	if p != null:
		p.is_bot = true
		p.pname = who

@rpc("authority", "call_remote", "reliable")
func s_slot_taken(old_id: int, new_id: int, who: String) -> void:
	_take_slot(old_id, new_id, who)

@rpc("any_peer", "call_remote", "unreliable")
func c_pos(x: float, y: float, ang: float) -> void:
	if not multiplayer.is_server():
		return
	Dbg.hit("rx_pos")
	var p = m.players.get(multiplayer.get_remote_sender_id())
	if p != null and p.alive:
		# Was a hard snap, which made every remote human teleport 20 times a
		# second on the host's screen. Same interpolation as everyone else now;
		# the host still trusts the client's position, it just draws it smoothly.
		p.push_net_pos(Vector2(x, y), ang)
