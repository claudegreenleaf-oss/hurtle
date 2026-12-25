# Hurtle

A small native Mac arcade game: a ball hurtles down a road through twelve worlds and you keep it on.
Swift and Metal, no game engine, no asset files. Graphics, music and every sound are generated in code.
The app is under 2 MB.

## Play

| Key | Action |
| --- | --- |
| ← → or A D | steer (on the menu: pick a mode) |
| Space or Return | play, play again |
| Esc or P | pause |
| R | restart |
| M | sound on or off |
| F | full screen |

**Modes.** Endless rides through world after world and keeps getting faster. Daily Run is the same course
for every try that day. Zen has walls and no crashing: just roll, collect and listen.

**Score** comes from distance, gems, combos (up to ×8) and near misses. Missions pay gems, gems buy new balls,
and worlds you reach can be chosen as your starting point. Power-ups: shield, gem magnet, slow motion,
ghost, double score.

## Worlds

Neon Causeway, Glass Glacier (ice), The Foundry (pistons, hammers), Low Orbit (low gravity),
The Abyss (currents), Tempest (wind, lightning), Sunken Dunes (boulders, crumbling road),
Overgrowth (bouncy mushrooms), Clockwork (shutters, turning arms), Prism (forks, lasers, corkscrews),
The Void (the road assembles ahead of you) and Supernova. Then they repeat, faster.

## Sound

A real-time synthesiser: the ball's rolling texture changes with each surface, gems climb a scale in the
world's key, and each world has its own music and weather. Settings has separate levels for music,
effects, rolling and ambience, and a **Pure ASMR** preset. Headphones recommended.

## Light on the Mac

60 fps cap (30 on menus and in Low Power Mode), nothing drawn while paused, everything stops when the
app is in the background. On an Apple silicon Mac it measured roughly 6% of one core on the menu and
10 to 14% while playing, with about 120 to 135 MB of memory. Settings has a **Battery** preset.

## Build

`sh bundle.sh` makes `build/Hurtle.app`. Every push also builds it on GitHub Actions, with screenshots.

`HurtleCore` (track generation, physics, autopilot, synthesiser) has no Apple dependencies, so
`swift test` runs on Linux too. The tests drive every world with the autopilot to prove it can be passed,
and render every sound to check it never clips or clicks.

Debug flags: `--world 0..11`, `--autoplay`, `--coast`, `--quit-after SECONDS`, `--background`
(silent, never takes focus), `--snapshot DIR`, `--selftest DIR`.
