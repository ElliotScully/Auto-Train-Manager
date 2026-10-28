# Auto Train Manager — design contract

Target: **Factorio 2.1.23** (Space Age + elevated-rails installed). `info.json` `factorio_version = "2.1"`.
Internal mod name `auto-train-manager`, prefix every prototype/setting/GUI name with `atm-`.

Local resources:
- Game: `/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio` (binary `bin/x64/factorio`)
- API docs (authoritative, 2.1.23): `<game>/doc-html/runtime-api.json`, `<game>/doc-html/prototype-api.json`
- Base prototypes for reference: `<game>/data/base/prototypes/`
- User mods dir (do NOT write there while developing): `~/.var/app/com.valvesoftware.Steam/.factorio/mods`

## Agreed behaviour (fixed — do not change)
1. Player drags a selection tool (`atm-signal-planner`) over rails.
2. Mod plans a new signal layout and shows a **per-player preview** (rendering + small GUI with counts, Confirm, Cancel).
3. On Confirm: trains in the selection are paused (manual mode, speed 0), existing signals are ordered for deconstruction, new signals placed as ghosts, all in ONE undo item for that player. When every ghost is built and every removal is gone (or the job was undone/cancelled), paused trains go back to automatic.
4. Instant swap (destroy + create real entities, no train pausing, no undo) when the plan window's "Build instantly (cheat)" checkbox is ticked (admins only; remembered per player in `storage.atm_instant`), or in map editor / `player.cheat_mode`.
5. One-way track only. Two-way or undeterminable track is left untouched and highlighted.
6. Every existing signal and signal ghost in the selection is removed (only those belonging solely to skipped two-way/unknown track stay); one that already matches a placement exactly is left standing rather than rebuilt. New signals close the selection off at its edges. Signals outside the selection are never touched.
7. Block length L (tiles) = longest train on/scheduled to the selected network; fallback/override from settings.
8. Rules: chain in / rail out at intersections; mainline rail signals every L; exit blocks shorter than L are still signalled but warned; stations and stackers detected (rail signal at stacker lane exit).
9. Multiplayer-safe: state only in `storage`, no `game`/`player`-local state outside it, deterministic iteration (never iterate `pairs` over tables keyed by non-integer/entity data when order affects output — sort or use arrays).

## File layout and ownership

```
info.json, data.lua, settings.lua, locale/en/locale.cfg, control.lua   -- UI agent
scripts/preview.lua, scripts/train_length.lua, scripts/util.lua        -- UI agent
scripts/rail_graph.lua, scripts/direction.lua, scripts/clusters.lua,
scripts/planner.lua, scripts/remote.lua                                 -- planner agent
scripts/executor.lua                                                    -- executor agent
tests/                                                                  -- planner agent creates harness; others may add cases
```
Modules are plain `local M = {} ... return M`, required as `require("scripts.planner")`.

## Settings (settings.lua, all `runtime-global`)
- `atm-default-train-length` int, default 4, min 1, max 50 — carriages (loco+wagons) used when no train is detected.
- `atm-train-length-override` int, default 0, min 0, max 50 — if > 0, always use this many carriages.
- `atm-block-margin` double, default 2, min 0 — extra tiles added to L.
- `atm-drive-side` string "right"|"left", default "right" — drive side used to infer directions on unsignalled double track.

Carriage length constant: **7 tiles** per carriage (6 connection + 1 joint for vanilla rolling stock). `train_length.lua` uses `carriage.prototype.connection_distance + carriage.prototype.joint_distance` when available, else 7.

## Public module contracts

### scripts/train_length.lua (UI agent)
```lua
-- rails: array of LuaEntity rails (the selection); returns L in tiles (number) and info table
M.detect(surface, force, rails, stops) --> length_tiles, {source="detected"|"default"|"override", carriages=n}
```
Detected = max carriage count over trains that have any carriage on one of `rails` (use `carriage.get_rail? ` / train.front_end/back_end rails or `surface.find_entities_filtered` for rolling stock in the area) or are scheduled to any of `stops` (`stop.get_train_stop_trains()`). L = sum of carriage lengths + margin.

### scripts/planner.lua (planner agent)
```lua
M.plan(surface, force, area, opts) --> plan
-- opts = { train_length = <tiles number>, drive_side = "right"|"left" (optional, default: setting) }
plan = {
  surface_index = uint, force_name = string, area = BoundingBox,
  train_length = number,
  rails = { LuaEntity, ... },          -- processed (one-way, selected) rails
  stops = { LuaEntity, ... },          -- train stops attached to processed rails
  removals = { LuaEntity, ... },       -- existing rail-signal / rail-chain-signal entities AND their entity-ghosts to remove
  placements = {                       -- new signals to build (already diffed: identical existing signals appear in neither list)
    { kind = "rail"|"chain", position = MapPosition, direction = defines.direction, rail_layer = defines.rail_layer,
      role = "entry"|"internal"|"exit"|"stacker_exit"|"mainline"|"loop",  -- informational (preview/tests)
      joint = { position, direction } },  -- rail end the signal guards trains leaving through
  },
  kept_placements = { ... },             -- same shape: placements an existing signal already matches
  warnings = {
    { kind = "short_exit"|"short_stacker_lane"|"two_way"|"unknown_direction"|"place_failed",
      position = MapPosition, rails = { LuaEntity, ... } (optional) },
  },
  stats = { rails = n, clusters = n, kept = n },
}
```
`M.plan` does not modify the world. It must be deterministic.

`opts.train_length` is supplied by the caller (control.lua computes it via `train_length.detect` on the selected rails/stops). Planner exposes `M.collect(surface, force, area) --> rails, stops` so control can compute length before planning:
```lua
M.collect(surface, force, area) --> rails (array, sorted by position), stops (array)
```

### scripts/executor.lua (executor agent)
```lua
M.execute(player, plan, opts) --> job_id or nil   -- applies the plan (bots or instant mode); player may be nil (scripted: game.print, no undo), opts.instant forces instant mode
M.on_tick(event)   -- control.lua calls this every tick; executor only does work every 60 ticks
M.init()           -- create storage tables; called from on_init and on_configuration_changed
```
Storage owned by executor: `storage.atm_jobs`, `storage.atm_next_job_id`.

Bot mode details:
- Before touching signals: for every train with a carriage on a plan rail: remember `{train_id, was_manual}`; set `manual_mode = true`, `speed = 0`. Skip trains already manual (don't resume them later).
- All orders in a single tick: first action uses `undo_index = 0`, all following `undo_index = 1`, with `player = player`.
  - `entity.order_deconstruction(force, player, undo_index)` for each removal (for ghosts in removals just `destroy()` them).
  - Ground signal spots on water get cover tile ghosts before signal ghosts, using the surface/force override or the tile prototype's default cover tile, normally landfill. Reuse existing tile ghosts and track them with the job. New tile ghosts join the same undo item. Elevated signals need no landfill.
  - `surface.create_entity{name="entity-ghost", inner_name="rail-signal"|"rail-chain-signal", position, direction, rail_layer, force, player, undo_index}`. If create fails (nil), add a `place_failed` warning, print it to the player.
- A placement at the exact position+direction+layer of a removed real signal of the other kind uses `entity.order_upgrade{target, force, player, undo_index}` instead of deconstruct+ghost (a ghost over the old signal can be placed but not built until the old one is gone). Upgraded entities are tracked until invalid or `not to_be_upgraded()`.
- Job finished when every created ghost is invalid (built or removed) AND every removal entity is invalid or `not to_be_deconstructed()`. Then restore trains (`manual_mode = false` only for trains we paused, look up via `game.train_manager.get_train_by_id`). Print a completion message.
- Also finish (and restore trains) if 36000 ticks (10 min) pass — print a timeout notice.

Instant mode: fill water under ground signal spots, destroy removals, `create_entity{name=kind_entity, position, direction, rail_layer, force}`; no train pausing; job completes immediately.

### scripts/preview.lua (UI agent)
```lua
M.show(player, plan)   -- draws rendering objects visible only to `player` (players={player}) and opens GUI
M.clear(player)        -- destroys rendering + GUI
```
Colours: rail placement green circle, chain placement blue circle (radius 0.5) with a short direction line; removal red cross/circle; warnings orange text + a coloured line along each affected rail between its two end locations (two_way grey, unknown purple), capped for huge selections; GUI lists warning counts by kind. GUI `atm-preview-frame` in `player.gui.screen` showing counts + train length source; buttons `atm-confirm`, `atm-cancel`.

### control.lua (UI agent)
- Events: on_init/on_configuration_changed → `executor.init()`, `storage.atm_previews = storage.atm_previews or {}`.
- `on_player_selected_area` (item == "atm-signal-planner"): `rails, stops = planner.collect(...)`; if no rails → flying text; `L = train_length.detect(...)`; `plan = planner.plan(surface, force, area, {train_length = L})`; store in `storage.atm_previews[player.index] = {plan=plan, length_info=info}`; `preview.show`.
- `on_player_alt_selected_area`: clear preview.
- GUI click confirm → `executor.execute(player, plan)`, clear preview. Cancel → clear.
- Shortcut `atm-give-planner` + custom input `atm-give-planner` (ALT+S default) put the tool in cursor (`player.cursor_stack.set_stack` / `player.clear_cursor`).
- `on_tick` → `executor.on_tick`.
- `require("scripts.remote")` near the top — that file (owned by the planner agent) registers remote interface `auto-train-manager` for tests: `plan(surface_index, force_name, area, train_length)` returns the plan; `execute(player_index_or_nil, plan, opts)` calls executor.
- Validate stored plan entities before use (a plan may be stale): if any plan rail invalid on confirm, re-plan.

### data.lua (UI agent)
- `selection-tool` `atm-signal-planner`, icon `__base__/graphics/icons/rail-signal.png` (size 64), flags `{"only-in-cursor","not-stackable","spawnable"}`, stack_size 1.
  - `select`: mode `{"any-entity","same-force"}`, entity_type_filters = all rail types + rail-signal + rail-chain-signal + train-stop; border/cursor colour green.
  - `alt_select`: same filters, colour red ("clear preview").
- `shortcut` `atm-give-planner` (action `spawn-item`, item_to_spawn `atm-signal-planner`) with the same icon; `custom-input` `atm-give-planner`.

Rail entity types (for filters/find): `straight-rail`, `half-diagonal-rail`, `curved-rail-a`, `curved-rail-b`, `legacy-straight-rail`, `legacy-curved-rail`, `elevated-straight-rail`, `elevated-half-diagonal-rail`, `elevated-curved-rail-a`, `elevated-curved-rail-b`, `rail-ramp`. Ignore `dummy-*` names.

## Planning over several ticks
`planner.start(surface, force, area, opts)` returns a job; `planner.step(job)` runs one slice and returns true when done; `planner.result(job)` is the plan (nil when the selection has no rails); `planner.progress(job)` gives 0..1 and the stage name. `planner.plan` runs a job to the end at once (tests, remote interface). The job is plain data (signal index included: `rail_graph.signals_at(index, loc)`), kept in `storage.atm_plan_jobs[player_index]`, so it survives saves and is identical on every multiplayer client. control.lua runs one slice of every job per tick, shows a progress window (stage + bar + Cancel) and opens the preview when done; a failing step (rails removed meanwhile) drops the job with a message. A stale plan at Confirm is re-planned the same way and executed when ready. Train length is detected inside the job after collecting (unless opts.train_length is given). Stages: collect (32-tile strips), graph (400 rails/tick), direction, junctions (crossing search 400 rails/tick), spots (signal spot checks, 150 rails/tick, cached), zones (one growth or gap-merge pass per tick), placements, overlaps (15 grid cells/tick), blocks (one pruning round per tick), removals. On the 6,146-rail test save the whole network plans in about 2.4 s of work over 209 ticks; the longest slices are ~90 ms (direction, placements). Remote interface `auto-train-manager-ui` (`select_area(player_index, area)`, `confirm(player_index)`) does what the tool and the Confirm button do, for scripts and in-game tests.

## Planner algorithm (planner agent)

Use the 2.x rail API: `rail.get_rail_end(defines.rail_direction.front|back)` → `LuaRailEnd`; `rail_end.make_copy()`, `:move_forward(defines.rail_connection_direction.left|straight|right)`, `:flip_direction()`, `.location` (RailLocation {position, direction, rail_layer}), `.out_signal_location` (signal on the right of travel = the signal that guards a train travelling **out of this rail end**), `.in_signal_location` (left side = guards trains travelling the opposite way). `rail.get_connected_rail{rail_direction, rail_connection_direction}`, `rail.rail_length`. **Verify these semantics experimentally in the headless harness before relying on them.**

1. **Collect**: rails of the types above, force = player force, centre inside area. Sort by (x, y, name) for determinism. Stops: `train-stop` entities in area whose `connected_rail` is in the set.
2. **Graph**: a travel state = (rail, end) meaning "a train on this rail moving toward this end". Successors via the three connection directions. Neighbour outside the selection → boundary.
3. **Direction (direction.lua)**: work on **segments** = maximal unbranched chains of rails between joints where more than one rail meets (or dead ends / selection boundary). Each segment gets a direction set {forward, reverse}.
   - Direct evidence: existing rail/chain signal (or ghost) at an end's `out_signal_location` (match position + direction + rail_layer) → travel toward that end; at `in_signal_location` → travel away from that end. Train stop: travel toward `connected_rail_direction` on `connected_rail`. Automatic trains (`game.train_manager.get_trains{surface, force, is_manual=false}`): heading from `train.path.is_front`, else sign of `speed`, else locomotives facing only one way; evidence at `front_end` / `back_end` rails. Manual trains are ignored. Conflicting direct evidence → segment is `two_way`.
   - Propagation in breadth-first waves through joints: a segment travelling toward its exit joint makes rails after that joint travel away from it, and rails before its entry joint travel toward it. Decided segments are never changed (so a segment's own evidence always wins); a segment offered both directions in the same wave becomes `two_way`; `two_way` segments never propagate. So a genuinely two-way spot stays local.
   - Drive side (setting `atm-drive-side`, "right"/"left", `opts.drive_side` overrides): for segments still undecided, a straight or half-diagonal rail with a parallel rail on the same layer on exactly one side, 2.5–10 tiles away perpendicular and overlapping along the track, is double track; with right-hand traffic its partner is on the left of travel. A segment takes the rail-length majority, then propagation runs again into undecided segments only. Verified spacings: straight pairs 4/6/8 apart; the same pairs on diagonals end up 2.83/4.24/5.66 apart, half-diagonals 3.58/5.37/7.16.
   - Remaining `two_way` / undecided (`unknown_direction`) rails are excluded from processing and treated like outside-of-selection (boundary). One warning per connected group of excluded rails.
4. **Clusters (clusters.lua)**: a rail is a cluster rail if
   - it connects at some end to ≥2 rails, OR it is one of ≥2 rails connected at a single end of another rail (fork/merge partners), OR
   - it crosses another processed rail on the same rail_layer. Each rail is a polyline: straight between its end positions, or for curves 8 pieces of the quadratic Bezier whose control point is where the two end tangents meet (end location directions point out of the rail; within a few hundredths of a tile of the arc). Touching counts (curves often cross a straight exactly at its joint; the old chord test missed those); collinear overlap and rails sharing a joint position do not. No per-rail engine query exists for this (`get_rail_segment_overlaps` works on whole segments, which depend on existing signals).
   Union-find adjacent/overlapping cluster rails into clusters. Rails that are not cluster rails form simple, unbranched paths.
   - **Usable joints**: a signal guarding travel out of a rail end needs a joint no other rail passes over. A joint is covered when a rail on the same layer comes within 2 tiles of it at an angle (more than about 5° off the joint direction) without joining it there (joining = an end at the joint pointing along the same line). Covered: where a curve peels off a straight, and where a track crosses right at a joint. The engine builds signals on covered joints (`can_place_entity` says true) but never attaches them to the rails (`get_connected_rails()` is empty). The signal spot is the end's `out_signal_location`, or failing that its `alternative_out_signal_location`, or, where the track goes on as one rail (no fork or merge at the joint), that rail's `in_signal_location` / `alternative_in_signal_location` at the joint (they guard the same trains; on a curve leaving a crossing the out spots sit on the track just crossed and the in spot is the only clear one, as on the lake junction). An in spot that is also a spot of another joint (two lines crossing square) is left to that joint. The first one whose centre is at least 1.45 tiles from the centre line of every same-layer track that has no end at the joint (signals sit 1.5 from their own track; the engine accepts spots right on another track, which then read as guarding the wrong one), and that no other entity takes, unless a signal already stands there: nothing (nor the ghost of anything) whose collision mask shares a layer with the signal's lies in its collision box, other than rails, signals (removed, or the placement is dropped if they stay) and entities marked for deconstruction. `can_place_entity` cannot tell: its ghost checks pass over belts, inserters, poles and train stops (bots then never build the signal), and its other checks refuse water, which the executor covers with landfill. Elevated spots skip the check (ground entities do not block them). A cluster whose entry or exit joint is unusable takes in the rail beyond it until the joint is usable. Clusters that grow into each other become one zone.
   - **Zone grouping distance** (setting `atm-zone-gap`, default 8 tiles; test knob `tuning.zone_gap`): gaps shorter than this are merged into zones below (the text says L; it is this distance). Measured with `tests/deadlock.sh` (signal waiting in train-seconds per game hour, test save): grouping at L=44: 1,824; 30: 668; 22: 246; 14: 170; 8: 132; 0: 113; the save's own signals: 168; no stuck trains in any run (3 h at 0/8/14 too). At 0 the curve pieces inside one junction get exit/entry clumps and detached signals, so 8 is the default. Closer mainline spacing (22 and 12 tiles) and keeping every inner split made no difference (those knobs were removed).
   - **Zones**: only branching/crossing rails are cluster rails, so the unbranched curve pieces inside a junction split it into several clusters with tiny gaps (this produced clumps of exit+entry signals and most `short_exit` warnings). After paths are found (step 6), every exit→entry path shorter than L is absorbed into one cluster with both ends (chain through), repeated until nothing changes. Exception: a lane into a station-feeding cluster that is at least L/2 long stays a stacker lane.
   - **Blocks inside a zone**: each original cluster (after growing) stays its own block (`sub_of`); absorbed gap rails belong to the cluster they lead into, except a gap with a train stop or at least 12 tiles long, which becomes a block of its own (a station siding between a fork and a merge must not share a block with the line beside it). Where travel leaves one block of a zone into another, a **chain** signal (role `internal`) goes at the usable joint, so a train frees each fork, merge and crossing as soon as it is through, and several trains can use the junction at once. No split where any rail past the joint is in the same block (a split would cut it in two).
   - **Inner splits**: a candidate chain signal goes at every usable joint inside a zone; then, round by round, splits whose two sides are one engine block are dropped, and each plain block (no fork, merge, crossing or station) keeps a split at only one end: it joins the block ahead (the split sits right after the junction behind, which frees as soon as a train is through, and a train waiting further on, say for a station, never stands in it), unless the block ahead holds a crossing: then it joins the block behind and the split sits right before the crossing. Joining a station siding to the fork behind it locked two trains on the test save (a train waiting for the station stood in the fork's block). Usable joint (calibrated against the engine on the test save): no rail that does not join the joint passes within 0.98 tiles of it (attached at ≥1.0, detached at ≤0.96).
   - **Engine blocks**: the engine puts rails that cross or overlap (a curve peeling off a straight overlaps it for several tiles) in one block, whatever signals sit between them. After all placements are chosen, the planner models the engine's blocks: rails join across every joint without a placement, and rails in or next to a zone join when their centre lines come within 0.5 tiles of each other away from a joint they share (within 1.5 tiles of it). Rails share a joint only where their ends meet in line; ends at one spot at an angle are a crossing right on a joint (missing that left a split that split nothing). A pair is a crossing (for the rule above) when the centre lines pass through or touch each other with no shared joint; a curve peeling off a straight overlaps the next straight but stays on one side, so a fork or merge is not a crossing. Calibrated: with every candidate split built on the test save, the model matches the engine on all 200 for any cutoff from 0.2 to 0.8 (1.2 merged rails 1.0 apart and dropped 23 working splits). An internal split whose sides end up in one block separates nothing and is dropped.
5. **Entry/exit signals** (only at usable joints; mainline and loop signals skip unusable ones too): transition non-cluster → cluster = entry: **chain** at the non-cluster rail's exit end `out_signal_location`. Cluster → non-cluster = exit: **rail** signal at the cluster rail's exit end. Deduplicate by position+direction+layer.
   - Stacker/station feeding: if every exit path of a cluster reaches a train stop within 2·L (before any other cluster entry), that cluster's entries are **rail** signals (stacker lane exit, role `stacker_exit`). A merge followed by a long line ending at a terminus is an ordinary junction.
   - **Fewer changes**: among a joint's usable spots, one already holding a signal goes first. On plain track, an existing rail signal is kept wherever a signal may go (at least L after a junction exit, not within L before a stop, and with room before a junction entry), whatever the spacing; new mainline signals only fill gaps of the spacing and not within half of it before a kept one. Splits inside zones are not chosen by existing signals: keeping the split at the far end of a plain block can join a station siding to the fork behind it, which locked trains. On the hand-signalled test save, kept signals rose from 37 to 136 (changes 852 to 660), signal waiting unchanged within noise, no stuck trains.
6. **Paths**: from each exit (and from boundary entries) walk forward along non-cluster rails summing `rail_length` until the next cluster entry, a boundary, a dead end, or back to start (loop). With path length D:
   - Place mainline rail signals at rail ends where accumulated distance from the path start ≥ k·L and remaining distance to the path end ≥ L (only when path ends at a cluster entry; at boundaries/dead ends remaining check only applies before stops).
   - Do not place mainline signals within L before a train stop (platform).
   - If the path starts at a cluster exit and ends at a cluster entry with D < L → `short_stacker_lane` warning (only stacker lanes remain; other short gaps were merged into zones in step 4, so `short_exit` is now rare).
   - Pure loops with no cluster: start at the first rail in sorted order and place every L.
7. **Edges** (role `boundary`): where travel leaves the processed rails into other track, a chain signal at that joint (the track beyond is unknown; a chain never lets a train stop in it). Where track enters from outside the selection, a signal on the rail beyond (its out location): chain if the first processed rail is in a zone, else rail. Skipped track inside the selection gets no signals at its joints at all, in either direction: two-way traffic passes there, and a lone one-way signal would shut out one direction (trains never pass a signal from behind). This broke 4 of 18 schedule routes on the test save through a 4-tile single-track pinch. As skipped track keeps no signals at its ends, the block after the last signal before it runs into it and is shared by both directions: that last signal (the last mainline signal of the path, or the junction exit when the path has none) is a chain signal (role `entry`), so a train enters only when it can get through and never waits inside the shared track. A placement on a spot held by a signal that stays (outside the selection or on skipped track) is dropped; same kind counts as kept.
7b. **Two-way track** (role `two_way_entry` / `two_way_exit`, warning `two_way_block`): each connected stretch of two-way rails becomes one block. Where it meets one-way track, the two-way rail gets a pair at that joint: a chain signal at its entry spot (`in_signal_location`, so only trains into the stretch are guarded, even where the joint is also a fork on the one-way line) and a chain signal at its exit spot. Chain in: a train enters only when it can get through, so two never meet head-on and none waits inside. Chain out: the track either side of a short stretch often overlaps the other direction's track (a junction the cluster search misses, since the branching rail is the two-way one). Signals inside the stretch are removed; the last signal before a stretch stays a chain signal. The first mainline signal after a stretch is at least L out. A stretch is left alone (signals kept, none added, warning `two_way`) when any end meets track outside the selection or of unknown direction, meets one-way and two-way track at the same end, or cannot take both signals: a lone one-way signal would shut out one direction. On the test saves the 3-tile single-track pinch near the copper smelter is signalled; two two-way station sidings stay skipped (their ends are where a curve peels off the main line, so no signal attaches; moving the pair inward to the first usable joint would handle them). 1 h simulation: no stuck trains; signal waiting 115 s (hand-signalled save) and 472 s against 486 s with the save's own signals (latest autosave).
8. **Removals/diff**: removals = every rail-signal / rail-chain-signal entity in the selection whose connected rails include a processed rail, plus signal ghosts and unattached signals with a processed rail (or no rail at all) within 3 tiles. If an existing signal matches a placement exactly (kind, position, direction, layer) drop it from both lists and count it in `stats.kept`.

## Tests (planner agent creates harness)
`tests/run.sh` — headless run, no user data touched:
- temp dir with `config.ini` (`read-data=__PATH__executable__/../../data`, `write-data=<tmp>/write`), mods dir containing symlinks to this mod (as `auto-train-manager`) and `tests/atm-test` mod, plus `mod-list.json` enabling base, elevated-rails, quality, space-age, both mods.
- `factorio -c config.ini --mod-directory <mods> --create <tmp>/t.zip`, then `factorio -c config.ini --mod-directory <mods> --benchmark <tmp>/t.zip --benchmark-ticks 600 --disable-audio`.
- `tests/atm-test/control.lua` builds layouts on a new lab-tile surface (use `surface.create_entity` for rails/signals/trains), calls `remote.call("auto-train-manager", ...)` or requires nothing from the mod directly, asserts, and `print("ATM-TEST PASS <name>")` / `print("ATM-TEST FAIL <name>: <reason>")`, then `print("ATM-TEST DONE")`. `run.sh` greps the log/stdout and exits non-zero on any FAIL or missing DONE.
- Keep cases few and meaningful: straight one-way line (mainline spacing), a fork + merge junction (chain in / rail out), a crossing, a T junction whose curves cross the far straight (one zone, 4 chain in / 4 rail out, at least 4 internal chain signals, no clumps), a station with a 2-lane stacker, a station siding inside a junction zone (own block), a two-way track (skipped), edge signals inside the selection replaced (and one just outside left alone), an elevated line, a two-way spur off a one-way line (only the spur skipped), unsignalled right-hand double track (straight + diagonal), direction from an automatic train.

`tests/save_check.sh <save.zip>` copies a save to a temp dir, symlinks the user's mod zips (read-only) plus this mod and `tests/save-check` (analysis mod), plans every surface's whole rail area and prints rail status counts, placements, removals, warning kinds and sample placements. It also checks layout invariants and prints `invariant_violations n` (0 expected): every placement's kind matches its role (boundary = either; entry, internal = chain; exit, stacker_exit, mainline, loop = rail), and no two signals that will exist afterwards (new + surviving) face the same way within 4 tiles on one track, except merge inputs / fork branches at one joint and signals in travel order through one zone (entry or internal, then internal or exit). It then builds the plan in instant mode on the copy and, a tick later, prints `built n of m place_failed turned detached wrong_way`: every placement must be built, keep its direction, attach to a rail, face against the planner's travel direction on that rail, and stand at least 1.45 tiles from tracks that do not meet at its joint (`on_other_track`). It also walks the engine's rail block (`is_rail_in_same_rail_block_as`) around every train stop and reports `with_junction_in_block` (0 expected): a stop sharing a block with a fork or merge blocks every train through it while a train waits there.

Route check (in save_check): for every consecutive pair of stations in every train schedule, `game.train_manager.request_train_path` (`any-goal-accessible`/`path`, starting from each "from" stop the way it faces) is asked before and after the plan is built; prints `routes n reachable_before m lost k` (0 lost expected) and, for a lost route, the old path's rails that run against the planned direction.

Deadlock check: `tests/deadlock.sh <save.zip> [ticks] [keep]` runs a save copy headlessly (about 1,000 ticks/s on the test save) after re-signalling every network instantly (`keep`: the save's own signals, as a baseline). Trains already waiting at a signal at the first tick are removed in both modes (a lockup in the save cannot be undone by signals). Reports total train time stopped at signals (`signal_wait_s`, chain and rail apart, and the signals trains waited at longest), trains waiting at a signal / with no path for over a minute, with schedule and locomotives, plus station arrivals as a throughput measure. Test save, 60 game minutes: original signals 4,265 arrivals, plan 4,245, no stuck trains in either; later autosave 5,952 (plan) vs 5,988 (previous planner), none stuck.

Scene check: `tests/scenes.sh <save.zip> <out-dir>` (headless) builds synthetic scenes (straight, fork + merge, station siding, crossing, T junction) on a lab surface and plans/builds every network of a save copy, then dumps fixed areas of the save (junctions, station siding, stacker) with each rail's engine block (`is_rail_in_same_rail_block_as`, joined across connections and crossings). `tests/render_scenes.py` draws them semi-realistically: ballast, sleepers and steel, one colour and number per engine block, signals with a lamp (green rail, blue chain), a travel arrow, a ring for new/kept/edge, a pink halo when a signal splits nothing and a red halo when a rail signal leads into a block with a fork, merge or crossing. save_check also reports `splits_nothing` for every built signal (0 expected), and `long_crossing_block` for every engine block holding a crossing that reaches more than 16 tiles past it (a train holds the crossing until it clears the whole block); the ones left on the test save are dense interchanges and curves too close together for a signal.

Blueprint check: `tests/bp_check.sh <blueprints.tsv> [render-dir]` builds third-party rail blueprints (with their authors' signals) on lab surfaces of a new map (`tests/bp-build`), then runs the save check over every surface, and optionally renders each one. `python3 -I tests/bp_extract.py <files>` turns blueprint strings or books found in downloaded pages into the TSV (one blueprint per line); `python3 -I tests/bp_summary.py <output>` prints one line per blueprint with its problems. The blueprints are not kept in the repo (third-party content). Tested with 106 designs: Tertius's 2-lane RHD book (factoriobin 9UxmvzEq, Factorio 1.1, legacy rails), TiMatic's 2.0 Intersection Compendium (forum t=116220, elevated interchanges) and LuziferSenpai's Space Age grid book (forum t=115929). All clean except one legacy-rail diagonal T junction, where direction detection takes part of a merge for two-way track.

Found and fixed with it:
- One signal per rail and direction: the engine attaches at most one signal per rail facing one way; a second (both ends of a 2-tile rail) is built but guards nothing, and whichever was built first wins. Every spot records its `owner` rail; a spot borrowed from the rail beyond a joint (see usable joints) moves back to its own rail's spot when the rail beyond gets another signal that way, or is dropped (`one_per_rail`). A placement on a rail that a staying signal (outside the selection) already holds that way is dropped too. Joint slots (`rail_graph.signal_slots`), measured by placing ~10,000 same-direction signal pairs on a real save: at a joint the engine attaches one signal per rail end and direction, and none facing that way on the far side of the joint from one it has there (forks and merges included); and one per rail on its main (out/in) locations: a main and an alternative location at the two ends of one rail both attach. Every such second signal stayed detached, so a placement on a slot taken by a staying signal, a kept one, or a new one of higher priority (junction signals, then selection edges, then plain-track splits) is dropped. Other pairs the engine sometimes refuses (about 3% of the rest) are not modelled.
- Selection edges with no usable spot (a train stop or inserter on every spot, as along a stacker's stops): where track enters, the inside rail's entry spots at the joint are tried, then, as where it leaves, the nearest usable joint along plain track into the selection (up to 8 rails, never into a junction). Without that the lanes behind the edge lose their signals and the stacker locks up (seen on the test save).
- Detached signals (attached to no rail) never prove a spot and are never kept; they are removed and rebuilt.
- Check fixes: rails at a joint are searched within 10 tiles (a rail ramp's centre is 8 from its end); `splits_nothing` is now exact: the signal (with its opposite-facing partner on the same rail, for two-way pairs) is removed for a moment and the check sees whether any two nearby rails' blocks merge (the engine updates blocks at once); build checks run 3 ticks after the build.

In-game check: `tests/screenshot.sh <save.zip> <out-dir>` loads a save copy in a real game window (a few seconds), plans everything, builds it instantly and writes `zoneNN-before.png`, `zoneNN-after.png` and `zoneNN-links.png` for every junction zone, plus `zones.txt` with their centres. The links image draws each planned signal's role (IN, I, OUT, S, M, L; `=` when an existing signal is kept), a line to the joint it guards and an arrow for the travel direction it controls; untouched edge signals are labelled EDGE. It runs a copy of the game binary from /tmp with `steam_appid.txt` and a throwaway HOME, so the Steam build neither relaunches through Steam with the user's data nor contacts the Flatpak Steam client.

Images of the current scenes: `docs/verification/scenes/`.

## Release
`tools/package.sh` builds `dist/auto-train-manager_<version>.zip` (one `auto-train-manager/` folder: info.json, changelog.txt, thumbnail.png, LICENSE, README.md, Lua, locale, graphics; no tests or docs). `tools/make_icons.py` redraws `graphics/icons/` (tool icon 64 px, white shortcut glyphs at 56 and 24 px) and `thumbnail.png` (144 px) with pycairo. README.md is the mod portal description. Bump `version` in info.json and add a changelog.txt entry (Factorio's format: a 99-dash line, `Version:`, `Date:`, indented sections) for every release.
`tools/promo_shots.sh <save.zip> <out-dir>` (game window, same isolation as tests/screenshot.sh) takes portal screenshots of the junctions listed in `tools/promo/control.lua`: the save's own signals, the planner's preview with its window, and the result after an instant build, with rail block colours shown and achievement/tip pop-ups off.

