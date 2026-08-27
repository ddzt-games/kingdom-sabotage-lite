extends Node
## Autoload "Dbg" — the game's black box.
##
## Three things in one place:
##   * a categorised event log, written to user://ksl-<pid>.log and mirrored into
##     an on-screen ring buffer,
##   * live gauges: fps, ping, snapshot receive rates, and cast round-trip time,
##   * a keystroke that stamps the log the instant something *feels* wrong.
##
## Keys:  F3 toggle overlay   ·   F4 stamp a MARK   ·   F5 dump full state
##
## Host and client each write their own file and every line is wall-clock
## stamped, so `sort -m host.log client.log` gives you one merged timeline —
## that is how you tell "the host never saw it" from "the client saw it late".
##
## Set KSL_LOG=1 in the environment to also echo every line to stdout.

const RING := 14                  # events kept for the overlay
const FLUSH_DT := 0.5
const RTT_KEEP := 30              # cast round-trip samples averaged

var enabled := true
var overlay_on := false
var muted := {}                   # category -> true, to silence noisy categories

## Whoever owns the match state pushes context here so every log line carries
## the round and phase it happened in. Without this you get events with no idea
## what the game was doing at the time.
var ctx := {"round": 0, "phase": "-", "rt": 0.0}

## Runtime A/B switches for the expensive rendering features. Flip one, watch
## the frame time on the overlay, and you have your answer in two seconds
## instead of an afternoon of theorising.
var flags := {"fog": true, "shadows": true}

var _f: FileAccess = null
var _path := ""
var _ring := []
var _flush_t := 0.0
var _marks := {}                  # key -> msec, for mark()/since()
var _counters := {}               # key -> hits this second
var _rates := {}                  # key -> hits/sec, last full second
var _rate_t := 0.0
var _series := {}                 # key -> {last, max, vals}
var _sect := {}                   # key -> usec at begin()
var _accum := {}                  # key -> usec summed across this frame
var _accum_seen := {}             # every accum key ever reported
var _echo := false
var _force_perf := false
var _n_marks := 0

# --- watchdog ----------------------------------------------------------------
# A second thread that watches the main thread's heartbeat. When the main
# thread freezes, the watchdog captures WHERE it froze — the one thing a
# same-thread profiler can never tell you, because it is frozen too.
const FREEZE_US := 80_000          # heartbeat gap that counts as a freeze
var _wd: Thread = null
var _wd_mx := Mutex.new()
var _wd_run := true
var _hb_usec := 0
var _hb_where := "boot"
var _wd_events := []               # filled by watchdog, drained on main thread
var _freeze_counts := {}           # where -> freezes seen this session
var _steps_this := 0               # physics steps since last render frame
var _steps_last := 0
var _renderer_str := "?"

# --- session summary ---------------------------------------------------------
const HIST_EDGES := [8.5, 17.0, 33.0, 80.0, 250.0]
const HIST_LABELS := ["<8ms", "<17ms", "<33ms", "<80ms", "<250ms", ">250ms"]
var _frames := 0
var _worst_ms := 0.0
var _hist := {}

var _layer: CanvasLayer = null
var _panel: Control = null

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_echo = OS.get_environment("KSL_LOG") == "1"
	# KSL_PERF=1 profiles headless runs too, so the bot sim can be used as a
	# repeatable CPU benchmark instead of relying on someone playing by hand.
	_force_perf = OS.get_environment("KSL_PERF") == "1"
	_open_log()
	_build_overlay()
	ev("sys", "boot", {"pid": OS.get_process_id(), "headless": _headless()})

	# Frame-phase markers: the child runs first each frame, Dbg runs last.
	process_priority = 100000
	var marker := Node.new()
	marker.name = "FrameMarker"
	marker.set_script(preload("res://scripts/dbg_marker.gd"))
	marker.process_priority = -100000
	marker.set("process_physics_priority", -100000)   # set(): no-op pre-4.2
	add_child(marker)

	if not _headless() or _force_perf:
		_wd = Thread.new()
		_wd.start(_watchdog)
	# Deferred: the window and renderer are not fully up during autoload _ready.
	_log_env.call_deferred()

func _headless() -> bool:
	return DisplayServer.get_name() == "headless"

const KEEP_LOGS := 12

## One log per process means the test suite alone leaves five behind per run, so
## sweep the old ones on the way in.
func _prune_logs() -> void:
	var dir := DirAccess.open("user://")
	if dir == null:
		return
	var found := []
	for f in dir.get_files():
		if f.begins_with("ksl-") and f.ends_with(".log"):
			# By mtime, not by name — the pid in the name says nothing about age.
			found.append([FileAccess.get_modified_time("user://" + f), f])
	found.sort_custom(func(a, b): return a[0] < b[0])
	while found.size() > KEEP_LOGS:
		dir.remove(found.pop_front()[1])

func _open_log() -> void:
	_prune_logs()
	_path = "user://ksl-%d.log" % OS.get_process_id()
	_f = FileAccess.open(_path, FileAccess.WRITE)
	if _f == null:
		return
	if not _headless():
		print("[dbg] log -> ", ProjectSettings.globalize_path(_path))

func log_path() -> String:
	return ProjectSettings.globalize_path(_path)

# =============================================================================
# watchdog: who froze the main thread
# =============================================================================

## Heartbeat. Cheap enough to call hundreds of times a frame; every call moves
## the "last seen alive at" stamp and labels where the main thread currently is.
func _beat(where: String) -> void:
	_wd_mx.lock()
	_hb_usec = Time.get_ticks_usec()
	_hb_where = where
	_wd_mx.unlock()

## Called by the marker child, first thing every render frame.
func _frame_begin() -> void:
	_steps_last = _steps_this
	_steps_this = 0
	_beat("scripts")

## Called by the marker child at the top of every physics step.
func _phys_begin() -> void:
	_steps_this += 1
	_beat("physics")

## Runs on its own thread. Never touches the log or the tree directly — it only
## records {ms, where} events under the mutex; the main thread drains them.
func _watchdog() -> void:
	var frozen_at := -1
	var frozen_where := ""
	while true:
		OS.delay_msec(5)
		_wd_mx.lock()
		var run := _wd_run
		var hb := _hb_usec
		var where := _hb_where
		_wd_mx.unlock()
		if not run:
			return
		if frozen_at < 0:
			if hb > 0 and Time.get_ticks_usec() - hb > FREEZE_US:
				frozen_at = hb
				frozen_where = where
		elif hb > frozen_at:
			# Main thread moved again; its new stamp bounds the freeze exactly.
			_wd_mx.lock()
			_wd_events.append({"ms": float(hb - frozen_at) / 1000.0,
				"where": frozen_where})
			_wd_mx.unlock()
			frozen_at = -1

func _drain_freezes() -> void:
	_wd_mx.lock()
	var evs: Array = _wd_events
	_wd_events = []
	_wd_mx.unlock()
	for s in evs:
		_freeze_counts[s["where"]] = int(_freeze_counts.get(s["where"], 0)) + 1
		ev("perf", "FREEZE", {"ms": s["ms"], "where": s["where"],
			"phys_steps": _steps_last,
			"mouse/s": rate("in_mouse"), "keys/s": rate("in_key"),
			"ram_mb": int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576),
			"orphans": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
			"renderer": _renderer_str})
	if not evs.is_empty() and _f != null:
		_f.flush()   # a freeze is exactly when a crash is most likely; keep it

## One line with everything I keep having to ask about: which renderer actually
## ran, native or translated, vsync, window vs screen size, refresh rate.
func _log_env() -> void:
	if _headless():
		ev("sys", "env", {"headless": true})
		return
	var method := "?"
	if RenderingServer.has_method("get_current_rendering_method"):
		method = str(RenderingServer.call("get_current_rendering_method"))
	var driver := "?"
	if RenderingServer.has_method("get_current_rendering_driver_name"):
		driver = str(RenderingServer.call("get_current_rendering_driver_name"))
	_renderer_str = "%s/%s" % [method, driver]
	ev("sys", "env", {
		"renderer": _renderer_str,
		"adapter": RenderingServer.get_video_adapter_name(),
		"vsync": DisplayServer.window_get_vsync_mode(0),
		"hz": DisplayServer.screen_get_refresh_rate(),
		"win": str(DisplayServer.window_get_size(0)),
		"screen": str(DisplayServer.screen_get_size()),
		"accum_input": Input.use_accumulated_input,
		"max_fps": Engine.max_fps,
		"cpu": OS.get_processor_name(),
		# Rosetta check: a universal binary can silently run as x86_64.
		"arch": "arm64" if OS.has_feature("arm64") \
			else ("x86_64" if OS.has_feature("x86_64") else "?"),
	}.merged(_power_info()))
	if _f != null:
		_f.flush()

## Battery vs AC and macOS Low Power Mode. Found the hard way: LPM throttles
## CPU/GPU clocks at the OS's whim and produced 100ms-1.7s freezes attributed
## to where=engine that no renderer switch could fix. Boot-time only — the
## pmset calls block for a few ms, too slow for the per-second sampler.
func _power_info() -> Dictionary:
	if OS.get_name() != "macOS":
		return {}
	var out := []
	OS.execute("pmset", ["-g", "batt"], out)
	var batt := "".join(out)
	out = []
	OS.execute("pmset", ["-g"], out)
	var lpm := "?"
	for l in "".join(out).split("\n"):
		if l.contains("lowpowermode"):
			lpm = l.strip_edges().split(" ")[-1]
	return {
		"power": "battery" if batt.contains("Battery Power") else "AC",
		"lowpowermode": lpm,
	}

# =============================================================================
# events
# =============================================================================

## Who am I, so host and client lines are never confused for each other.
func tag() -> String:
	var peer = multiplayer.multiplayer_peer if multiplayer != null else null
	# Godot installs an OfflineMultiplayerPeer by default, and it answers
	# is_server() with true — which would label a menu session as the host.
	if peer == null or peer is OfflineMultiplayerPeer:
		return "--"
	if multiplayer.is_server():
		return "H1"
	return "C%d" % multiplayer.get_unique_id()

## The one call site everything else goes through.
## `cat` is a short category ("net", "round", "cast", "dmg", "chan", "bot").
func ev(cat: String, what: String, data: Dictionary = {}) -> void:
	if not enabled or muted.has(cat):
		return
	# The overlay already shows who and when in its header, so it gets the short
	# form. The file keeps the stamp and tag — that is what makes two logs
	# mergeable into one timeline.
	var body := "r%d %-9s %-5s %s%s" % [int(ctx["round"]), String(ctx["phase"]),
		cat, what, _fmt_data(data)]
	var line := "%s %s %s" % [_stamp(), tag(), body]
	_ring.append(body)
	while _ring.size() > RING:
		_ring.pop_front()
	if _f != null:
		_f.store_line(line)
	if _echo:
		print(line)

func _stamp() -> String:
	var now := Time.get_unix_time_from_system()
	var secs := int(now) % 86400
	return "%02d:%02d:%06.3f" % [secs / 3600, (secs / 60) % 60,
		float(secs % 60) + (now - floor(now))]

func _fmt_data(d: Dictionary) -> String:
	if d.is_empty():
		return ""
	var parts := []
	for k in d:
		var v = d[k]
		if v is float:
			parts.append("%s=%.2f" % [k, v])
		elif v is Vector2:
			parts.append("%s=(%.0f,%.0f)" % [k, v.x, v.y])
		else:
			parts.append("%s=%s" % [k, v])
	return "  " + " ".join(parts)

# =============================================================================
# gauges
# =============================================================================

## Stopwatch. mark() at the input, since() when the result lands.
func mark(key: String) -> void:
	_marks[key] = Time.get_ticks_msec()

## Milliseconds since the matching mark(), or -1 if there wasn't one.
## Consumes the mark so a stale one can never report a bogus number.
func since(key: String) -> float:
	if not _marks.has(key):
		return -1.0
	var dt := float(Time.get_ticks_msec() - _marks[key])
	_marks.erase(key)
	return dt

## Section profiler. Wrap anything you suspect:
##     Dbg.begin("fog"); ...work...; Dbg.end("fog")
## and it shows up on the overlay as last/avg/max milliseconds per frame. This
## is how you settle CPU-vs-GPU: if every section is ~0ms and the frame is still
## 40ms, the CPU is idle and you are GPU bound.
func begin(key: String) -> void:
	_sect[key] = Time.get_ticks_usec()
	_beat(key)                 # a freeze inside this section names the section

func end(key: String) -> void:
	if not _sect.has(key):
		return
	gauge(key, (Time.get_ticks_usec() - int(_sect[key])) / 1000.0)
	_sect.erase(key)
	_beat("scripts")

## Sum microseconds across many small calls in one frame — eight players each
## timing their own _physics_process, say — and report the total as one section.
func add_us(key: String, usec: int) -> void:
	_accum[key] = int(_accum.get(key, 0)) + usec
	_accum_seen[key] = true

## Every key that has ever reported gets a value every frame, including 0. A
## section that stops running (map-draw, once the map stops redrawing) would
## otherwise keep its last value forever and quietly inflate the total.
func _flush_accum() -> void:
	for k in _accum_seen:
		gauge(k, float(int(_accum.get(k, 0))) / 1000.0)
	_accum.clear()

## A running last/avg/max in milliseconds. "visible" (press -> ability on your
## screen) is the number that decides whether the game feels tight; "confirm"
## (press -> host agreed) is the number that tells you why.
func gauge(key: String, ms: float) -> void:
	if ms < 0.0:
		return
	if not _series.has(key):
		_series[key] = {"last": -1.0, "max": 0.0, "vals": []}
	var s: Dictionary = _series[key]
	s["last"] = ms
	s["max"] = max(float(s["max"]), ms)
	var vals: Array = s["vals"]
	vals.append(ms)
	while vals.size() > RTT_KEEP:
		vals.pop_front()

func gauge_text(key: String) -> String:
	if not _series.has(key):
		return "%-8s —" % key
	var s: Dictionary = _series[key]
	var vals: Array = s["vals"]
	var avg := 0.0
	for v in vals:
		avg += v
	avg = avg / vals.size() if not vals.is_empty() else -1.0
	return "%-8s last %s  avg %s  max %s" % [key, _ms(float(s["last"])),
		_ms(avg), _ms(float(s["max"]))]

func reset_gauges() -> void:
	_series.clear()

## Call once per occurrence; overlay shows it as a per-second rate.
func hit(key: String) -> void:
	_counters[key] = int(_counters.get(key, 0)) + 1

func rate(key: String) -> int:
	return int(_rates.get(key, 0))

## Average round-trip to the host in ms, straight from ENet. -1 if not networked.
func ping_ms() -> float:
	var peer = multiplayer.multiplayer_peer if multiplayer != null else null
	if peer == null or not (peer is ENetMultiplayerPeer):
		return -1.0
	if peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return -1.0
	var ids := multiplayer.get_peers()
	if not multiplayer.is_server():
		ids = [1] if ids.has(1) else []
	var total := 0.0
	var n := 0
	for id in ids:
		var pp = peer.get_peer(id)
		if pp != null:
			total += pp.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME)
			n += 1
	return total / n if n > 0 else -1.0

# =============================================================================
# overlay
# =============================================================================

func _build_overlay() -> void:
	if _headless():
		return
	_layer = CanvasLayer.new()
	_layer.layer = 128
	add_child(_layer)
	_panel = Control.new()
	_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_panel.offset_right = 470
	_panel.offset_bottom = 430
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.visible = false
	_panel.draw.connect(_draw_overlay)
	_layer.add_child(_panel)

func _input(event: InputEvent) -> void:
	# Counted before the early-out: the whole point is to see the events we
	# ignore, because those are the ones that flood. The beat means a freeze
	# during input delivery — a 1000Hz mouse flooding the event queue — reports
	# itself as where=input instead of hiding inside the engine bucket.
	_beat("input")
	hit("in_all")
	if event is InputEventMouseMotion:
		hit("in_mouse")
	elif event is InputEventKey:
		hit("in_key")
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.keycode:
		KEY_F3:
			overlay_on = not overlay_on
			if _panel != null:
				_panel.visible = overlay_on
		KEY_F4:
			_n_marks += 1
			ev("sys", "MARK", {"n": _n_marks, "note": "felt wrong here"})
		KEY_F5:
			dump_state()
		KEY_F6:
			_toggle("fog")
		KEY_F7:
			_toggle("shadows")
		KEY_F8:
			# Freezes with where=engine and vsync on → next question is whether
			# it is the swap wait. This answers it in one keypress.
			var on := DisplayServer.window_get_vsync_mode(0) != DisplayServer.VSYNC_DISABLED
			DisplayServer.window_set_vsync_mode(
				DisplayServer.VSYNC_DISABLED if on else DisplayServer.VSYNC_ENABLED, 0)
			ev("sys", "toggle", {"flag": "vsync", "on": not on,
				"fps_before": Engine.get_frames_per_second()})

func _toggle(flag: String) -> void:
	flags[flag] = not flags[flag]
	ev("sys", "toggle", {"flag": flag, "on": flags[flag],
		"fps_before": Engine.get_frames_per_second()})

## Sections we break the frame down into. Order is display order.
const SECTIONS := ["mm-tick", "bots", "player-phys", "player-draw", "map-draw",
	"hud", "fog", "fog-vis", "fog-light"]
## Only the non-overlapping ones, for summing. "bots" sits inside "mm-tick" and
## the two "fog-*" sit inside "fog"; counting them again would inflate the total
## and turn an engine-bound frame into a fake script-bound verdict.
const TOTAL_SECTIONS := ["mm-tick", "player-phys", "player-draw", "map-draw",
	"hud", "fog"]
const STALL_S := 0.08             # a frame this long is a visible hitch

func _process(delta: float) -> void:
	# Roll up whatever the physics steps accumulated since the last frame first,
	# so a stall reported below carries that same frame's breakdown.
	_flush_accum()
	_drain_freezes()
	_frames += 1
	var dms := delta * 1000.0
	_worst_ms = maxf(_worst_ms, dms)
	_hist_add(dms)
	if delta > STALL_S:
		_report_stall(delta)
	_flush_t += delta
	if _flush_t >= FLUSH_DT:
		_flush_t = 0.0
		if _f != null:
			_f.flush()
	_rate_t += delta
	if _rate_t >= 1.0:
		_rate_t = 0.0
		_rates = _counters.duplicate()
		_counters.clear()
		_sample_perf()
	if overlay_on and _panel != null:
		_panel.queue_redraw()
	# Dbg runs last (process_priority 100000), so from here until the marker
	# child's next beat, the main thread belongs to the engine: draw list,
	# GPU submit, swap, vsync wait, OS compositor. A freeze stamped "engine"
	# is one our own code could not have caused.
	_beat("engine")

func _hist_add(ms: float) -> void:
	for i in HIST_EDGES.size():
		if ms < HIST_EDGES[i]:
			_hist[HIST_LABELS[i]] = int(_hist.get(HIST_LABELS[i], 0)) + 1
			return
	_hist[HIST_LABELS[-1]] = int(_hist.get(HIST_LABELS[-1], 0)) + 1

const PERF_EVERY := 5             # seconds between perf samples in the log
const FPS_ALERT := 50             # log loudly below this

var _perf_n := 0
var _fps_low := 0

## Fired the frame after a hitch, with the whole frame broken down. delta is
## exact and comes straight from the engine, unlike a smoothed fps average that
## blurs a single 300ms stall into a plausible-looking number.
##
## `mouse` and `keys` are here on purpose: an input flood is invisible in every
## other metric, and "it stutters when I aim while walking" is exactly what an
## input flood looks like from the player's chair.
func _report_stall(delta: float) -> void:
	if _headless() and not _force_perf:
		return
	var d := {"delta_ms": delta * 1000.0, "sum_ms": _cpu_total()}
	for k in SECTIONS:
		if _series.has(k) and float(_series[k]["last"]) >= 0.05:
			d[k] = float(_series[k]["last"])
	d["mouse/s"] = rate("in_mouse")
	d["keys/s"] = rate("in_key")
	d["events/s"] = rate("in_all")
	d["nodes"] = int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	d["unaccounted_ms"] = delta * 1000.0 - _cpu_total()
	ev("perf", "STALL", d)

## A heartbeat in the log so a framerate problem leaves evidence behind without
## anyone having to be watching the overlay when it happens. Drops get their own
## line the moment they occur, because the once-every-5s sample would average a
## one-second stall into invisibility.
func _sample_perf() -> void:
	if _headless() and not _force_perf:
		return
	var fps := int(Engine.get_frames_per_second())
	var d := {
		"fps": fps,
		"frame_ms": _frame_ms(),
		"timed_ms": _cpu_total(),
		"mouse/s": rate("in_mouse"),
		"draws": int(Performance.get_monitor(
			Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		"ram_mb": int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576),
		"vram_mb": int(Performance.get_monitor(
			Performance.RENDER_VIDEO_MEM_USED) / 1048576),
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"fog": flags["fog"], "shadows": flags["shadows"],
	}
	if fps < FPS_ALERT:
		_fps_low += 1
		d["bound"] = "script" if _cpu_total() > _frame_ms() * 0.5 else "engine"
		ev("perf", "SLOW", d)
		return
	_perf_n += 1
	if _perf_n % PERF_EVERY == 0:
		ev("perf", "sample", d)

func _draw_overlay() -> void:
	var font := ThemeDB.fallback_font
	var lines := _overlay_lines()
	var h := 16.0
	var box := Vector2(470, 18 + lines.size() * h)
	_panel.draw_rect(Rect2(Vector2(6, 6), box), Color(0, 0, 0, 0.72))
	_panel.draw_rect(Rect2(Vector2(6, 6), box), Color(1, 1, 1, 0.15), false, 1.0)
	var y := 22.0
	for l in lines:
		var col := Color(0.75, 0.85, 1.0) if l.begins_with("──") else Color(1, 1, 1, 0.92)
		_panel.draw_string(font, Vector2(14, y), l, HORIZONTAL_ALIGNMENT_LEFT,
			450, 11, col)
		y += h

func _overlay_lines() -> Array:
	var out := []
	var ping := ping_ms()
	out.append("── F3 hide · F4 mark · F5 dump · F6 fog[%s] · F7 shadows[%s] · F8 vsync[%s]" % [
		"on" if flags["fog"] else "OFF", "on" if flags["shadows"] else "OFF",
		"on" if DisplayServer.window_get_vsync_mode(0) != DisplayServer.VSYNC_DISABLED
			else "OFF"])
	out.append("renderer %s   worst frame %.0fms" % [_renderer_str, _worst_ms])
	if not _freeze_counts.is_empty():
		var parts := []
		for w in _freeze_counts:
			parts.append("%s %d" % [w, _freeze_counts[w]])
		out.append("FREEZES: " + "  ".join(parts))
	out.append("%s  fps %d  frame %.1fms  ping %s" % [tag(),
		Engine.get_frames_per_second(),
		1000.0 / max(1.0, Engine.get_frames_per_second()),
		"n/a" if ping < 0.0 else "%.0fms" % ping])
	out.append("phase %s  round %d  clock %.1f" % [
		String(ctx["phase"]), int(ctx["round"]), float(ctx["rt"])])
	out.append("net in: pos %d/s  state %d/s   out: pos %d/s" % [
		rate("rx_pos"), rate("rx_state"), rate("tx_pos")])
	out.append(gauge_text("visible"))
	out.append(gauge_text("confirm"))
	out.append(_local_line())
	out.append("── frame  (own timers, ms)")
	for k in SECTIONS:
		if _series.has(k):
			out.append(gauge_text(k))
	out.append("input/s: mouse %d  keys %d  total %d" % [
		rate("in_mouse"), rate("in_key"), rate("in_all")])
	var unacc := _frame_ms() - _cpu_total()
	out.append("timed %.2fms + untimed %.2fms = %.1fms frame  ->  %s" % [
		_cpu_total(), unacc, _frame_ms(),
		"OUR SCRIPT" if _cpu_total() > _frame_ms() * 0.5 else "engine/render/vsync"])
	out.append("── resources")
	out.append("ram %s  video %s  draws %d  nodes %d  objects %d" % [
		_mb(Performance.get_monitor(Performance.MEMORY_STATIC)),
		_mb(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		int(Performance.get_monitor(Performance.OBJECT_COUNT))])
	out.append("── events")
	out.append_array(_ring)
	return out

func _ms(v: float) -> String:
	if v < 0.0:
		return "—"
	# Frame sections live in the sub-millisecond range; rounding them to 0ms
	# would hide exactly the thing we are trying to see.
	return "%.2fms" % v if v < 10.0 else "%.0fms" % v

func _mb(bytes: float) -> String:
	return "%.0fMB" % (bytes / 1048576.0)

func _frame_ms() -> float:
	return 1000.0 / max(1.0, Engine.get_frames_per_second())

## Sum of the sections we time ourselves. Deliberately NOT Performance's
## TIME_PROCESS: that monitor reports 0.0 in headless and its units could not be
## verified, so the first round of numbers it produced were not trustworthy.
## These come from Time.get_ticks_usec() and mean exactly what they say.
func _cpu_total() -> float:
	var t := 0.0
	for k in TOTAL_SECTIONS:
		if _series.has(k):
			t += maxf(0.0, float(_series[k]["last"]))
	return t

func _local_line() -> String:
	var m := get_tree().root.get_node_or_null("Match")
	if m == null:
		return "no match"
	var me = m.local_player()
	if me == null:
		return "spectating"
	return "me %s %s  hp %d  cd %.2f  chan %s %.1f/%.1f  pos (%.0f,%.0f)" % [
		me.pname, G.ROLE_NAMES[me.role], int(ceil(me.hp)), me.cd,
		"-" if me.channel_kind == "" else me.channel_kind,
		me.channel_t, me.channel_total, me.global_position.x, me.global_position.y]

## Everything about right now, in one log entry. Press F5 when confused.
func dump_state() -> void:
	var m := get_tree().root.get_node_or_null("Match")
	if m == null:
		ev("sys", "dump", {"scene": "no match"})
		return
	var mm = m.get_node_or_null("MatchManager")
	ev("sys", "dump-begin", {"ping": ping_ms(),
		"fps": Engine.get_frames_per_second()}.merged(_power_info()))
	if mm != null:
		ev("sys", "dump-match", {"phase": mm.phase, "round": mm.round_num,
			"wins": mm.wins, "rt": mm.round_time, "poison": mm.poison_active,
			"royal": mm.poison_royal, "ptimer": mm.poison_timer,
			"channels": mm.channels})
	for p in m.players.values():
		ev("sys", "dump-player", {"id": p.slot_id, "name": p.pname,
			"team": p.team, "role": G.ROLE_NAMES[p.role], "bot": p.is_bot,
			"hp": p.hp, "alive": p.alive, "cd": p.cd, "chan": p.channel_kind,
			"pos": p.global_position})
	ev("sys", "dump-end")

func _exit_tree() -> void:
	if _wd != null:
		_wd_mx.lock()
		_wd_run = false
		_wd_mx.unlock()
		_wd.wait_to_finish()
		_wd = null
	_drain_freezes()
	# The one line to read first in any session log: the whole story in numbers.
	ev("sys", "summary", {"frames": _frames, "worst_ms": _worst_ms,
		"hist": _hist, "freezes": _freeze_counts, "renderer": _renderer_str})
	if _f != null:
		_f.flush()
		_f.close()
		_f = null
