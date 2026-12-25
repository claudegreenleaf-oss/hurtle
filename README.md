# Hurtle

A small native Mac arcade game: a ball rolls downhill through ten worlds and you keep it on the road.
Swift and Metal, no game engine, no asset files (graphics and sound are generated in code).

## Controls

| Key | Action |
| --- | --- |
| ← → or A D | steer |
| Space or Return | play, play again |
| Esc or P | pause |
| R | restart |
| M | sound on or off |
| F | full screen |

## Worlds

Neon Causeway, Glass Glacier (ice), The Foundry (pistons), Low Orbit (low gravity), The Abyss (currents),
Tempest (wind and lightning), Sunken Dunes (banked, crumbling road), Clockwork (turning arms),
Prism (forks and corkscrews), The Void (the road assembles ahead of you). Then they repeat, faster.

## Build

`sh bundle.sh` makes `build/Hurtle.app`. Every push also builds it on GitHub Actions, with screenshots.

`HurtleCore` (track generation, physics, autopilot) has no Apple dependencies, so `swift test` runs on Linux too.
Debug flags: `--world 0..9`, `--autoplay`, `--quit-after SECONDS`, `--background` (silent, no focus), `--snapshot DIR`.
