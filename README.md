# Serverblight (TF2 SourceMod plugin)

A rare stalker event inspired by the SERVERBLIGHT Source Filmmaker series. It works on any
map with a nav mesh. After a lead-up of
paranoid chat and distant sounds, a rolling mass of fused mercenaries rises at the walkable
spot farthest from every human. It screams and stomps like the Horsemann, and it hunts RED and
BLU alike. Every kill spreads it: a lesser copy in the victim's class rises where they fell.
Its kills read **SERVERBLIGHT** in the killfeed.

## Screenshots
| | |
|---|---|
| ![The mass rolling past a robot engineer](docs/screenshot-1.png) | ![The mass clinging to the wall above a staircase](docs/screenshot-2.png) |
| The mass of fused bodies, death-posed and writhing | Coming down from above on 2fort |
| ![The mass rolling out of a corridor](docs/screenshot-4.png) | ![The mass near the intelligence room](docs/screenshot-5.png) |
| A copy (the victim's own robot model) leading the mass | Rounding a corner by the intelligence |

![The mass rolling through a base](docs/screenshot-3.png)

## How it works
- **Body:** every Serverblight is a `tf_zombie` (the spell-skeleton NextBot) on the Halloween team,
  so its attack code chases both teams. It has none of the Horsemann's presentation: no
  emerge, boss bar, BOO stun or axe.
  - The **main body** is an invisible skeleton carrying a hidden hub. Nine death-posed bodies
    (mixed classes, sizes and team/undead skins) are packed into the hub: feet sunk into the core,
    bodies sprawling outward in every direction. They play `dieviolent`,
    `primary_death_headshot/backstab/burning` or the laugh taunt from random frames. Some are
    frozen mid-fall and the rest writhe in a loop, with occasional spasms. Every server tick the
    hub turns by the distance walked, so the mass rolls along the ground like a ball, and it keeps
    churning when it stands still.
  - **Copies** are the victim's own body: their class model, or the custom model they wore
    (tf2cc classes, robot models). They walk and swing with that model's own animations and have
    their own health, damage and lifetime.
- **Sounds:** the skeleton's laughs and bone sounds are blocked. Instead it plays chorused
  low-pitched class critical-death screams and Halloween screams, plus the Horsemann's footfalls
  (`player/footsteps/giant1-2.wav`) every 80 units walked, at 95 dB rather than the Horsemann's
  map-wide 150. No skeleton gibs: the `BreakModel` message a `tf_zombie` sends when it is removed
  is blocked.
- **Spawning:** at map start it reads `maps/<map>.nav`, from the BSP folder or the VPKs, through
  Valve's filesystem. It keeps every area's centre and joins the connections into connected pieces.
  The main body appears at the area farthest from every living human that no living player can
  see. It only considers areas in a mesh piece some player is standing on, so it never starts on
  an island it can't leave. Areas inside `func_respawnroom` volumes are never used. Without a nav
  file, it falls back to positions where players have stood plus pickups, flags and control points.
- **Spawn rooms are off limits:** a body that walks into a respawn room is put back where it last
  stood outside one.
- **Stuck handling:**
  - When the skeleton's own stuck check fires (it would normally kill itself), the body is moved
    to a hidden spot instead.
  - Any body that makes no real progress for 15 s while someone is alive is moved too.
- **Leaving:** after its lifetime (600 s main, 180 s copies) a body vanishes once nobody can see
  it. At most 45 s later it is removed anyway.
- **Killing it:** ordinary hits do 20%. Melee does 150%; fire and crits do full damage. Excessive
  firepower (900+ raw damage on one body inside 3 s) makes everything do full damage. It shrieks
  when one of those lands. Main body 2500 HP; copies 450.
- **Rarity:** a roll every 60 s (0.006 with one human: about once per 2.8 hours of solo play),
  scaled by human count (x0.2 at 2, x0.05 at 3, x0.015 at 4, x0.005 at 5+), with a 2-hour cooldown
  and none in a map's first hour. Paranoia never plays outside an event. Bots are allowed by
  default (`allow_bots`), and maps without a nav mesh get no random events.
- **The event:** it runs from the lead-up (or the appearance) until every body is gone. When the
  main body leaves, the copies go with it. If the main body is destroyed, or it kills the only
  human on the server, everything despawns 3 s later and the event ends. With `zero_bot_quota 1`,
  `tf_bot_quota` is set to 0 for the event and restored afterwards.
- **Spectatable:** an `info_observer_point` chase camera rides behind and above the main body, so
  spectators can cycle to it.
- **Death barriers:** `trigger_hurt` volumes are off limits, like spawn rooms.
- **Discord:** it relays the lead-up, paranoia beats, kills, copies and destruction through REST in
  Pawn, with mentions disabled. The spawn and despawn notices start with the server name and map
  on their own line. The webhook is read at map start from the install's SourceCord config
  (`Discord` -> `webhook_url`) and is never logged or stored.
- **Killfeed:** TF2's death notice only prints names of real client slots. While any body exists,
  a fake client named SERVERBLIGHT is kept, with its join and leave lines muted. `player_death`
  for its kills is re-credited to that client, and the skeleton kill type is cleared so the client
  doesn't rename it "Skeleton". The icon is `sm_serverblight_killicon`. If the server is full,
  kills read as the skeleton.
- **Paranoia:** before it appears and while it hunts, these beats play:
  - lines from the series as player chat, from dicksalot ("where yall at", "why cant i
    disconnect"), GUILLIESUIT ("I'm having so much fun!"), scubamaster96 ("we go together") and
    others, plus "DON'T LET IT TAKE YOU ALIVE";
  - fake joins and leaves;
  - distant pitched-down help-me calls, screams and footfalls from unseen spots;
  - real players' earlier public chat replayed.

  Half the chat/join/leave beats use real names: present players "say" things or "leave" while
  still here, and players who joined or left in the last hour rejoin or speak as `*DEAD*`.
  Victims are remembered and speak with their own chat. While it hunts, the beats come every
  20-35 s when it is far from everyone, speeding up to every ~4 s when a body is next to a human.
  Lines are editable in `configs/serverblight_lines.txt`.
- **Hallucinations:** a paranoia chat line can bring a fake player with it. It wears the speaker's own
  class (or custom model) when that player is real, or a stranger's otherwise, in the line's team
  colour. It stands idle or walks (its run animation, following the floor) somewhere a living human
  can see it, and calls out class "help me" lines at normal or lower pitch. Walk up to it and it
  vanishes, or sometimes turns hostile: a clone with its identity, or during a lead-up the
  Serverblight itself.
- **Sounds of its chat:** every fake chat line comes with a wet flesh impact (HL2 base content),
  and after each kill the body that did it says a pitched-down class "thanks" line.
- **Contortion:** copies' heads balloon and shrink, and the mass's bodies bulge in and out. True
  per-bone elongation would need a custom model, so it isn't attempted.
- **No easy way out:** while any body is out, humans can't use `kill`/`explode` or change team or
  class (`block_suicide`, `block_teamchange`, `block_classchange`). They have to defeat it, jump
  into a death trigger, or outlast it. Players who haven't joined a team yet can still join one.
- **Winning beats it:** a team winning the round instantly defeats it. Every body despawns and the
  event ends (`end_on_round_win`).
- **It grows with the objectives:** as a team nears victory (flag captures out of
  `tf_flag_caps_per_round`, or its share of the capture points), it raises extra clones of random
  players, up to `objective_clones` (4) at full progress. That happens when it appears and on every
  flag or point capture.
- **Escaping:** if every human dies to a death trigger (`trigger_hurt`, `point_hurt`, a fatal fall)
  within 10 s, they've escaped it the only way out, and the event ends.
- **Mostly-spawn-room maps:** if the spawn-room volumes would exclude most of a map's nav mesh
  (hangout maps), spawn rooms are ignored on that map, while death barriers still apply.
- **tf2cc:** if the tf2cc custom-classes plugin is loaded (its `tf2cc` library) and its models
  exist, the Mercenary and Civilian join the mass, with at least one guaranteed, and about a third
  of its screams come from their voice sets. Copies of tf2cc players wear the victim's own custom
  model. tf2cc already puts these files in the downloads table.

## Commands (admin flag `f`, slay)
| Command | |
|---|---|
| `sm_serverblight_spawn [now\|leadup\|copy]` / `sm_sbspawn` | spawn at a random one of the farthest unseen spots (never near the admin), after the full lead-up, or a lesser copy |
| `sm_serverblight_kill` / `sm_sbkill` | remove every body and stop a lead-up |
| `sm_serverblight_status` | bodies, health, timers, nav/spawn data, cooldown |
| `sm_serverblightfuckoff` / `sm_iamtestingshitfuckoff` | totally disable it; persists across restarts and map changes via `data/serverblight_disabled.txt` |
| `sm_serverblightfuckon` | re-enable it and clear the persistent kill switch |
| `sm_serverblight_reloadlines` (config flag) | reload the lines file |

## Cvars
All are `sm_serverblight_*` in `cfg/sourcemod/serverblight.cfg`, each with a description.

| Group | Cvars |
|---|---|
| Event | `enabled`, `maps` (empty = any), `random`, `check_interval`, `chance`, `chance_by_humans`, `cooldown`, `min_humans`, `allow_bots`, `require_nav`, `zero_bot_quota`, `end_on_death`, `end_on_lone_kill`, `end_delay` |
| Discord | `discord`, `discord_config`, `discord_beats`, `discord_copies`, `discord_name` |
| Paranoia | `leadup`, `leadup_steps`, `leadup_time`, `hunt_beats`, `hunt_beat_min/max`, `beat_near_dist`, `beat_near_min`, `chat`, `echo`, `fakejoin`, `lure_sounds`, `center_text`, `real_names`, `impersonate_present`, `recent_window`, `assimilate` |
| Main body | `health`, `damage`, `scale`, `head_scale`, `lifetime`, `max_linger` |
| Mass | `amalgam`, `amalgam_fused`, `amalgam_radius`, `amalgam_roll`, `amalgam_tumble`, `amalgam_frozen`, `amalgam_twitch`, `undead_skins` |
| Copies | `copies`, `copy_max`, `copy_chain`, `copy_health`, `copy_damage`, `copy_lifetime`, `copy_scale`, `copy_delay` |
| Sound | `screams`, `scream_min/max`, `scream_pitch_min/max`, `scream_layers`, `scream_level`, `mute_skeleton`, `footsteps`, `footstep_stride`, `footstep_level` |
| Hallucinations | `hallucinations`, `hallucination_chance`, `hallucination_max`, `hallucination_walk`, `hallucination_turn`, `hallucination_become_main`, `hallucination_calls` |
| Extra sounds and shape | `chat_flesh`, `chat_flesh_volume`, `kill_thanks`, `thanks_pitch_min/max`, `contort` |
| Endings | `end_on_round_win`, `objective_clones`, `end_on_escape`, `escape_window`, `block_suicide`, `block_teamchange`, `block_classchange` |
| Killing it | `resist`, `weak_melee`, `weak_fire`, `weak_crit`, `burst_damage`, `burst_window`, `weak_cue`, `death_scream` |
| Killfeed and bodies | `killfeed`, `killfeed_name`, `killicon`, `take_bodies`, `no_gibs` |
| Spawning | `spawn_hidden`, `spawn_pool`, `spawn_min_dist`, `spawn_level_window`, `avoid_spawnrooms`, `avoid_hurt`, `stuck_relocate`, `spectatable` |

Per-map overrides live in `configs/serverblight_maps.cfg`. For example, `spawn_level_window` keeps spawns
within a height band around the player spawns, which keeps it out of sealed-off levels far above or below. `avoid_spawnrooms "0"`
exempts a map from the spawn-room rule.
| tf2cc | `tf2cc`, `tf2cc_bodies`, `tf2cc_scream_share` |
| Debug | `debug` |

## Requirements and install
- Team Fortress 2 dedicated server with SourceMod 1.12+ (sdktools, sdkhooks).
- A nav mesh for the map (`maps/<map>.nav`). Bodies are NextBots and cannot move without one, and
  random events skip maps that have none.
- Optional: the [REST in Pawn](https://github.com/ErikMinekus/sm-ripext) extension for the Discord
  relay. The webhook is read from a KeyValues file (`sm_serverblight_discord_config`, default
  `configs/sourcecord.cfg`) with the layout `"anything" { "Discord" { "webhook_url" "https://..." } }`.
  Keep that file out of version control.
- Optional: the tf2cc custom-classes plugin, for Mercenary/Civilian bodies and screams.

Copy `serverblight.smx` to `addons/sourcemod/plugins/` and `configs/serverblight_lines.txt` to
`addons/sourcemod/configs/`. `cfg/sourcemod/serverblight.cfg` is written on first load.

## Credits
Inspired by SERVERBLIGHT, the Source Filmmaker horror series by Two Idiot Germans. The chat lines in
`configs/serverblight_lines.txt` reference the series. This is an unofficial fan project, not
affiliated with them or with Valve.

## Build
`spcomp scripting/serverblight.sp -o serverblight.smx` (SourceMod 1.12; needs `ripext.inc` from REST in Pawn on the include path).

## License
GPL-3.0, see `LICENSE`.
