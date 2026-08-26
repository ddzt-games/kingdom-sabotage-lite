# Kingdom Sabotage Lite

CS2 objectives with LoL-style abilities, medieval skin. Mada (attackers) poison the
King or Queen; Truv (defenders) rescue them. 4v4, first to 6 rounds.

Godot 4, 2D top-down, listen-server multiplayer over ENet. Implements
[`GAME_SPEC.md`](GAME_SPEC.md).

## Running

```sh
./play.sh
```

That's it. The script finds Godot on its own (it looks in `/Applications`, then
`~/Applications`, then your `PATH`). Godot 4.7 is installed at
`/Applications/Godot.app`.

Then, in the window: type a nickname → **Host Match** → pick a team and role →
**Start Match**. Empty slots fill with bots, so one person gets a full 4v4
immediately.

### Playing with other people

```sh
./play.sh 2      # two windows on this machine, to try host + join yourself
```

One person hosts; everyone else picks **Join Match** and types the host's IP.
Default port is `27015` — fine over LAN or Tailscale; for internet play the host
needs that port forwarded.

Find your IP to share with:

```sh
ipconfig getifaddr en0
```

### Other ways to launch

- Open the Godot editor, *Import* this folder, press **F5**.
- `GODOT=/path/to/godot ./play.sh` if you keep Godot somewhere unusual.

## Controls

| Key | Action |
|---|---|
| `WASD` | Move |
| Mouse | Aim |
| `Q` | Ability (Fireball / Arrow / Swing / Heal, depending on role) |
| `E` (hold) | Poison a royal (attackers, 3s) or rescue one (defenders, 5s) |
| `Space` | Cycle spectator target while dead |

Moving cancels a channel. Taking damage does not.

## Tests

```sh
./run_tests.sh                 # uses `godot` from PATH
GODOT=/path/to/godot ./run_tests.sh
```

Three headless suites:

- **`tests/Sim.tscn`** — static map checks (every royal, spawn, waypoint and hold
  post sits on walkable floor; both royals reachable from the attacker spawn;
  every bot waypoint edge is a clear straight line), then a full 8-bot match at
  16× speed asserting round/score consistency, the draw rule, and that bots
  actually cast and rescue.
- **`tests/PoisonCase.tscn`** — the objective rules a bot match rarely reaches:
  poison timeout kills the royal, wiping the attackers does *not* end a poisoned
  round, and a rescue resumes the round timer where it stopped.
- **`tests/NetHost.tscn` + `tests/NetClient.tscn`** — two real processes over
  ENet: roster hand-off, position snapshots, match-state replication, the cast
  request round trip, and a disconnected human being replaced by a bot mid-round.

The sim fast-forwards by raising `physics_ticks_per_second` alongside
`time_scale`, so the per-tick delta stays at a normal 1/60s and nothing tunnels
through walls.

`tests/Shot.tscn` is a dev tool — runs windowed and dumps PNGs of each screen to
the user data directory.

## Layout

```
project.godot          autoloads G (rules/tuning/map data) and Net (session)
scripts/
  game.gd              all tuning numbers, map rects, bot waypoint graph
  net.gd               ENet listen-server, lobby, roster hand-off
  match.gd             match scene root: builds the world, cameras, local input
  match_manager.gd     host authority: state machine, channels, damage, bots
  map_view.gd          carves de_dust2-lite from rects, merges wall collision
  player.gd            movement, drawing; owning peer simulates, host owns HP
  bot_brain.gd         waypoint following, LOS combat, objective pressing
  projectile.gd        straight-line projectile; host resolves hits
  hud.gd               score, timers, HP, cooldown, kill feed, banners
  royal.gd  impact_fx.gd
scenes/                MainMenu / Lobby / Match (thin — UI is built in code)
```

### Where to tune

Everything numeric lives in `scripts/game.gd`: round/channel timings
(`ROUND_TIME`, `POISON_CAST_TIME`, `POISON_DELAY`, `RESCUE_TIME`), ability
numbers (`ABILITIES`), the map (`ROOMS`, carved out of a solid 64×48 grid), and
the bot waypoint graph (`WP`, `WP_EDGES`, `LANES`, `HOLD_POSTS`).

The map is a rect list rather than a hand-painted TileMap, so edits are a few
numbers and the test suite re-verifies connectivity and bot sightlines for you.

## Deviations from the spec

Three, all noted where they occur:

1. **Map is generated from rects, not a painted TileMap.** Same 64×48 grid and
   the same lanes/chokepoints; collision is greedy-merged into a handful of
   rectangles. Chosen so the layout is text-editable and machine-verifiable.
2. **Wiping the defenders ends a poisoned round immediately** (attackers win).
   §1's win table says "attackers win: all defenders dead OR poison completes",
   and with zero defenders alive nobody can rescue — so the alternative is 25s of
   dead air for the same result. Wiping the *attackers* still does not end a
   poisoned round; that tension is intact, and it's covered by a test.
3. **Fireball explodes for 34 in a 50px radius** rather than single-target. The
   spec says "explodes on wall/enemy contact" but only gives one damage number.

Cut as the spec directs: audio, economy, host migration, matchmaking.
