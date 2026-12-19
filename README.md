# Auto Train Manager

[Mod Portal](https://mods.factorio.com/mod/auto-train-manager) · [Changelog](changelog.txt) · [Report a bug](https://github.com/ElliotScully/Auto-Train-Manager/issues/new/choose)

![Factorio 2.1](https://img.shields.io/badge/Factorio-2.1-orange) ![License: MIT](https://img.shields.io/badge/license-MIT-blue)

Drag over your rail network and get a complete signal layout. The mod works out which way each track runs, splits junctions into sensible blocks, and replaces the signals in the selection. You see a preview first, then confirm.

## How to use

1. Take the **Train signal planner** from the shortcut bar (or press **Alt + S**).
2. Drag over the rails you want signalled. Planning a big network takes a moment; a progress bar shows it.
3. Check the preview: green circles are rail signals, blue are chain signals, red crosses are signals that will be removed. Warnings list anything it could not handle.
4. Press **Confirm**. Construction robots build the change, and **Ctrl + Z** undoes it. Admins can tick **Build instantly** to swap the signals at once.

Where something already stands on every spot a signal could go at a joint, the plan window lets you choose: **Move the signal** to the next free joint (the default), **Ask me** for each taken spot, or **Demolish what's in the way**. Free spots are always used first, and only your own buildings, ghosts, trees and rocks are ever demolished.

Alt-drag with the planner clears the preview.

## What it does

- **Directions.** Travel direction comes from existing signals, train stops, the trains running on the track, and your drive side (mod setting) for plain double track.
- **Junctions.** Chain signals into a junction, rail signals out. Forks, merges and crossings inside a junction get blocks of their own, so several trains can pass through at once without locking up.
- **Plain track.** A signal at least every train length. The train length is detected from the trains that use the selected track (or set in mod settings), so a stopped train always fits in its block.
- **Stations.** A station never shares a block with a junction, so a train waiting at it does not block the line.
- **Two-way track.** A stretch of single track used both ways becomes one block, with chain signals at both ends: a train only enters when it can get all the way through.
- **Fewer changes.** Signals that already do their job are left in place.
- **Selection edges.** Signals outside the selection are never touched; the track where it leaves the selection is closed off with new signals.

## Settings (map settings)

- **Default train length / Train length override.** Used when no train is found, or always.
- **Block margin.** Extra tiles added to the train length.
- **Drive side.** Right or left; used to guess directions on unsignalled double track.
- **Junction grouping distance.** Junctions closer than this are signalled as one zone with chain signals through it. Higher is the safest against lockups, but trains wait longer. The default (8 tiles) gave the least waiting with no lockups in testing.

## Good to know

- Check the preview before confirming, especially the warnings: track of unknown direction is skipped.
- Old rails from saves started before Factorio 2.0 (legacy rails) work, but diagonal legacy junctions can be misread.
- Works with elevated rails.
- Minimal Cargo Ships support: waterways get buoys and chain buoys by the same rules, ports count as stations, ships set the block length, no landfill goes near a waterway, and bridges are left as Cargo Ships builds them. Tested on test maps only, not yet on a real Cargo Ships save.

## Bugs and feedback

Report bugs and request features on [GitHub Issues](https://github.com/ElliotScully/Auto-Train-Manager/issues). A blueprint string or save of the affected track helps most. See [CONTRIBUTING.md](CONTRIBUTING.md) to work on the code.

## Testing

Tested headlessly against real saves (including hour-long train simulations checking for lockups and time spent waiting at signals) and against over a hundred published rail blueprints (Tertius's 2-lane book, TiMatic's Intersection Compendium, LuziferSenpai's Space Age grid book), checking that every signal is placed, attached to its rail, and actually separates blocks.

## Publishing

Requires Python 3, Bash and curl. Copy `.env.example` to `.env`, run `chmod 600 .env`, and set `FACTORIO_API_KEY` to a Factorio profile API key with the `ModPortal: Upload Mods` permission. `.env` and `.env.*` are ignored by Git, except for the empty example. The release ZIP includes only the files listed in `tools/package.sh`.

Update the version in `info.json` and add a matching entry at the top of `changelog.txt`, then run:

```sh
tests/run.sh
python3 tools/publish.py --dry-run
python3 tools/publish.py
```

The publisher builds the ZIP, refuses an already published version, uploads it and verifies its checksum on the portal. An exported `FACTORIO_API_KEY` takes precedence over `.env`; `--env-file /path/to/file` selects another local file. Env values are literal, with optional quotes and comments, without shell expansion. API keys and upload URLs stay out of command arguments and logs. This project uses Factorio's upload API and is not affiliated with Wube Software.
