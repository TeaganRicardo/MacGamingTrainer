# Dead Cells

The macOS trainer uses the Steam installation's CastleDB and the PC save format. Run `./build.sh deadcells` for the single-game app.

## Gameplay and progression

| Area | Controls | When changes take effect |
| --- | --- | --- |
| Combat and movement | Starting health, weapon damage and recovery, skill cooldown, enemy health, attack power, attack cooldown and movement, rally, running speed, gravity | Start a game with the exported Workshop mod active |
| Economy and drops | Gold and cell multipliers, shop and blueprint costs, blueprint chance, ammunition, equipment level, scroll counts | Start a game with the exported Workshop mod active |
| Biomes and rules | Enemy density, trap frequency, timed doors, rune and Boss Stem Cell requirements on exits, fountain access, carried Malaise | Start a game with the exported Workshop mod active |
| Checkpoint | Health and max health, flask charges, three stat tiers, gold, cells, bank debt, curse, Malaise, timer, equipped item levels and ammunition | Read a supported slot and load it after applying |
| Permanent progression | Carried gold and cells, absorbed and activated Boss Stem Cells, traversal and mode runes, Legendary Forge investments, existing blueprint entries | Read a supported slot and load it after applying |
| Native modes | Assist Mode and Custom Mode settings in the game's existing files, including map reveal, multiple deaths, enemy and trap settings, starting gold, mutation limit, infinite ammo, equipment quality and fountains | Read the appropriate settings file and relaunch the game after applying |

The exporter reads `data.cdb` and names from the selected installation's `res.pak`. It writes a separate Workshop folder with a version-0 `res.pak` and private `settings.json`. The in-game Workshop loader, including the developer's local test slot, activates the gameplay mod. [Motion Twin's Workshop authoring guide](https://drive.google.com/file/d/1VHD_hkSQEbJMePIym3faiUbOrK8Ai5KV/view)

The Save Editor discovers standard Steam local and cloud paths. It verifies the envelope and HXS schemas before staging a binary edit. It retains unavailable checkpoint chunks while editing recognized profile fields. Apply uses the Host's stopped-game Save transaction, including the pre-write snapshot and installed-file verification.

## Verification

- Module and app builds use synthetic files for the save workflow. The macOS model test covers startup, Workshop export, a staged settings change, verified write and shutdown.
- The Workshop catalog and export can be checked against a read-only copy of the installed resource archive.
- Acceptance in a licensed game session still needs to confirm the effects after loading a disposable save and activating the mod. Live locks, instant item generation and game-wide time scaling remain outside the current implementation.
