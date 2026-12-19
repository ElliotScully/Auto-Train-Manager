# Contributing

Bug reports and pull requests are welcome.

## Reporting a bug

Open an issue with the bug report form. Include a blueprint string or a zipped save of the track; most signalling bugs depend on the exact layout. For crashes, include the error text or `factorio-current.log`.

Questions about using the mod fit better on the [Mod Portal discussion page](https://mods.factorio.com/mod/auto-train-manager/discussion).

## Working on the code

- `control.lua` wires up events; the planner lives in `scripts/` (`rail_graph.lua`, `direction.lua`, `clusters.lua`, `planner.lua`, `executor.lua`).
- [DESIGN.md](DESIGN.md) describes the signalling rules and why they are what they are.
- To try a change in game, link or copy this folder into your Factorio `mods` directory as `auto-train-manager`.

## Tests

The tests run a headless Factorio and never touch your own saves or mods. They need Bash and Python 3.

```sh
FACTORIO=/path/to/factorio/bin/x64/factorio tests/run.sh
```

Other scripts in `tests/` cover deadlock simulations (`deadlock.sh`), community blueprint books (`bp_check.sh`), Cargo Ships (`cargo-ships.sh`) and the GUI (`gui.sh`).

## Pull requests

- Keep each pull request to one change.
- Add a `changelog.txt` entry under the next version for anything players will notice.
- Run `tests/run.sh` before opening the pull request.
