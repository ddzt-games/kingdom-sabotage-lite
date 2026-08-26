# Kingdom Sabotage Lite — One-Day MVP Spec

**Pitch:** CS2 objectives (two sites, plant/defuse) with LoL-style click/WASD abilities, medieval skin. Attackers poison the King or Queen; defenders rescue them. 4v4, first to 6 rounds.

**Engine:** Godot 4.x, 2D top-down (fixed camera, no rotation — the doc's "3rd person, no camera rotation" in its cheapest form). Multiplayer via Godot high-level API, `ENetMultiplayerPeer`, listen-server (one player hosts, shares IP; LAN/Tailscale/port-forward for internet). Desktop builds for testers. (If browser builds ever needed, swap the peer for `WebSocketMultiplayerPeer` — no other code changes.)

**Everything below is the whole scope. If it's not written here, it's cut.**

---

## 1. Match structure

| Rule | Value |
|---|---|
| Teams | Mada (attackers) vs Truv (defenders), 4v4 |
| Match | First to **6 round wins** of max 10 rounds |
| Draw | 5–5 after 10 rounds = draw |
| Side swap | After round 5, teams swap attacker/defender |
| Round timer | 1:30 |
| Poison cast (plant) | 3s channel |
| Poison effect delay | 25s after cast (replaces round timer, CS bomb rules) |
| Rescue (defuse) | 5s channel |
| Round start freeze | 3s (players locked, banner shows sides) |
| Round end pause | 5s (banner + score) |

### Round win conditions
- **Attackers win:** all defenders dead OR poison effect completes (a royal dies).
- **Defenders win:** all attackers dead with **no poison active** OR poison rescued OR round timer hits 0 with no poison cast.
- **Once poison is cast:** killing all attackers does NOT end the round — defenders must rescue within 25s or lose. (This is the core CS tension; it stays.)
- Both teams fully dead simultaneously: if poison active → defenders must still rescue; else → defenders win (attackers failed).

### Per-round reset
All players respawn at full HP, cooldowns reset, royals restored, poison cleared. No economy, no buy menu, no loadouts.

---

## 2. Poison / rescue mechanics

- King (Site A) and Queen (Site B) are stationary NPCs at their sites.
- **Cast:** any attacker within ~80px of a royal holds **E**. Channel 3s. Releasing E or moving cancels. Taking damage does NOT cancel. Only attackers can cast while no poison is already active.
- **Effect timer:** on cast, round timer is replaced by a 25s poison countdown (visible to everyone, royal highlighted).
- **Rescue:** any defender within ~80px of the poisoned royal holds **E**. Channel 5s, same cancel rules. Success = poison removed, round timer resumes from where it stopped (if time remained).
- Poison completes → royal dies → attackers win instantly.
- Either royal (King OR Queen) is enough. Poisoned royal cannot be re-poisoned; other royal can still be targeted after a rescue.

---

## 3. Roles & abilities (4 roles, 1 ability each, no duplicates per team)

All roles: 100 HP, move speed 220, WASD movement. Ability on keybind (E is reserved for poison/rescue; abilities use **Q** or left-click — use **Q** for all).

| Role | Team flavor | Ability (Q) | Numbers | Cooldown |
|---|---|---|---|---|
| Sorcerer | damage | **Fireball** — projectile, explodes on wall/enemy contact | speed 350, dmg 34, fades at 500px | 2s |
| Archer | poke | **Arrow** — fast long projectile | speed 550, dmg 18, fades at 700px | 0.8s |
| Knight | brawler | **Melee swing** — arc in facing direction | range 60px, dmg 45 | 1s |
| Druid | support | **Heal** — heals self + allies in 150px radius | +30 HP | 8s |

- No basic attack separate from ability. Ability IS the attack (except Druid — support only).
- Facing = last movement direction (or mouse cursor aim; mouse aim if cheap, else movement dir — decide during implementation, movement-dir is acceptable fallback).
- Duplicate roles forbidden per team. Lobby enforces; bots pick remaining roles.

---

## 4. Map — de_dust2-lite (top-down, one TileMap, ~64x48 tiles)

Dust2 anatomy, simplified to 3 lanes + mid, mirrored around CT spawn:

```
        [SITE A: KING]----[A ramp]---\
             |    \                  [CT SPAWN]----[CT mid]----[MID TOP]
        [Long A]  [A short/cat]            |                        |
             |        |               [ROTATE]                 [MID]
             |        |                                         |
        [Long doors]  \                                        [MID DOORS]
             |         \                                       |
             |          +----------------[MID LOW]------------+
             |                                            [B tunnels entry]
        [T LONG]                                              |
              \                                              [TUNNELS]
               \                                                  |
                +----------[ATTACKER SPAWN (T)]------------------+
```

- **Site A (King)** reachable via Long A or A-short (via mid).
- **Site B (Queen)** reachable via tunnels or mid-to-B connector.
- **Defender spawn** between both sites (fast rotates, CT-style).
- Walls = TileMap collision. Chokepoints narrower than lanes. No doors, no destructibles, no verticality, no items.
- Royale sites marked visually (throne tiles / colored floor).

## 5. Player experience

1. **Main menu:** nickname, Host Match, Join (IP field), Quit.
2. **Lobby:** player list, team pick (attack/defend), role pick, bots fill empty slots to 4v4, host presses Start.
3. **Round loop:** freeze 3s → live → round ends → banner 5s → next round → half-time side swap → match end screen (winner + score, back to lobby).
4. **Death:** spectator (camera follows a teammate or free camera over map) until round ends. No respawn mid-round.
5. **HUD:** HP bar, ability icon + cooldown radial, round timer (swaps to poison countdown when cast), score (Mada X — Truv Y), round number, side indicator, minimal kill feed (text line, last 3 events).

---

## 6. Networking architecture

- **Listen-server:** host player runs the authoritative `MatchManager`. Max 8 peers.
- Host authority: match state machine, round timers, poison/rescue channels, damage application, death/win checks, bot AI. Clients send inputs/positions; host broadcasts state.
- Player movement: each peer owns its player (`MultiplayerSynchronizer` on position, or unreliable RPC at 20Hz).
- Abilities: client requests cast via RPC; host validates cooldown, spawns projectile, resolves hits server-side.
- **Disconnects:** human leaves mid-round → their body instantly becomes a bot (slot refill). Host leaves → match ends with "Host disconnected" screen (host migration is cut).
- Server browser / matchmaking: cut. Direct IP only.

### Bots (host-simulated, deliberately dumb)
- **Attacker bots:** pick a random lane to a random royal, walk waypoints, stop and cast poison if uncontested; use ability on nearest enemy in line of sight.
- **Defender bots:** assigned 2 per royal pre-round, hold position near their royal, use ability on enemy in line of sight; if poison cast on other royal, rotate (walk there, attempt rescue).
- Waypoints hand-placed per lane. No pathfinding solver needed (straight-line + waypoint following, walls are lanes anyway).

### Node/scene layout
```
Main (Match scene)
├── TileMap (map + collision)
├── RoyalKing / RoyalQueen (Area2D poison zones)
├── MatchManager (host authority: state machine, timers, score, bots)
├── Players (spawned per peer: Player.tscn)
│     └── Player: CharacterBody2D, Health, AbilityHandler, HUD anchor
└── Projectiles (host-spawned: Fireball.tscn / Arrow.tscn)
UI: MainMenu.tscn → Lobby.tscn → Match.tscn HUD → RoundBanner → MatchEnd.tscn
```

---

## 7. Art & audio (placeholder budget: ~1 hour max)

- Players: colored circles (team color) with role letter/icon. King: gold + crown shape. Queen: purple + crown.
- Map: flat colored tiles — floor grey-brown, walls dark, sites tinted (A red-ish, B blue-ish), spawns marked.
- Font: Godot default. No shaders, no animations beyond tween on banner.
- Audio: cut entirely. If 30 min spare at end: 3 free SFX (hit, poison cast, round win).

---

## 8. One-day build plan (10 blocks)

| Block | Hours | Deliverable | Done when |
|---|---|---|---|
| 1. Skeleton | 0–1 | Godot project, Player controller (WASD, collide), camera, grey-box map | A circle walks around a blocked map |
| 2. Combat | 1–2 | 4 abilities, projectiles, damage, death, HUD bars/cooldowns | Two local players (split instances) can fight and die |
| 3. Map final | 2–3 | dust2-lite TileMap, royals, spawn points, chokepoints | Layout playtest feels like CS lanes |
| 4. Multiplayer | 3–5 | ENet host/join, lobby scene, sync positions + abilities, host damage authority | 2 machines see each other move + fight |
| 5. Match state machine | 5–6.5 | Rounds, timers, all win conditions, side swap, score, banners | Full match playable humans-only |
| 6. Poison/rescue | 6.5–7.5 | Channels, poison timer, rescue, royal death, HUD states | Plant/defuse loop works over network |
| 7. Bots | 7.5–9 | Slot filler AI, lane waypoints, cast/rescue behavior | 1 human + 7 bots plays a full match |
| 8. Polish + playtest | 9–10 | Kill feed, banners, balance tweaks, buffer | 8 humans (or fewer + bots) finish a match |

Failure policy: if Block 4 (multiplayer) isn't working by mid-block-5, ship the day as LAN-only. If bots blow their budget, ship humans-only with a "need 8 players" rule. Combat and the round/poison loop are the product; everything else negotiable.

---

## 9. Explicitly cut (post-MVP backlog)

Economy/buy menu, 4 abilities per role, snare/paralyze effects, dash, shields, 3rd-person camera, 3D, matchmaking/rooms, host migration, respawns mid-round, voice/text chat, leaderboard, animations, particles, audio (mostly), Android/web export, role duplicates UI polish, reconnect.

## 10. Edge cases (decided up front)

- Poison cast and last attacker dies in the same frame → poison persists; defenders must rescue.
- Round timer would hit 0 during poison → poison timer governs; round only ends by rescue or effect.
- Rescue completes at the same moment effect would trigger → rescue wins (host resolves in favor of defender; check order: rescue first).
- Human joins mid-match → waits in lobby as spectator until next round, fills a bot slot next round.
- All humans on a team leave → that team is all bots; match continues.
- Druid heal at full HP still triggers cooldown (no refund; simpler).
- Knight melee hitting multiple enemies in arc: allowed, single swing hits all in arc.
