# Dead Cells

The macOS trainer uses the Steam installation's CastleDB and the PC save format. Run `./build.sh deadcells` for the single-game app.

## Live run

With Steam running, use **Launch Game** in the sidebar and continue a Steam save as usual. The trainer connects to the launched process and fills in **Run Values** when the game enters a run. Expand the values to edit flask charges, the three base attribute tiers, bank debt and status effects. **Common Cheats** contains health restoration, the run timer lock and the simulation speed slider.

- **Mutations** shows the current loadout and 56 selectable mutations grouped by scaling stat. Add or remove them anywhere in a run, including beyond the usual three slots. The active list reflects the game's inventory, including mutations whose effects have been consumed. [Mutations](https://deadcells.wiki.gg/wiki/Mutations)
- **Equipment and Drops** spawns a pickup of the chosen level from the base game and the installed DLC that the game reports. Edit affixes on both weapons, both skills, the amulet and the backpack item. The game checks additions against the selected item and its active affixes. Legendary additions use the item's own legendary pool. [Affixes](https://deadcells.wiki.gg/wiki/Affixes)
- **Biomes and Encounters** shows the current biome or passage and the game's enemy count. Reveal the map, spawn a regular or eligible elite enemy, or clear regular enemies in the current room. Travel uses the stage's configured exit routes and preserves intervening passages. The panel updates to the destination when the game loads it. [Biomes](https://deadcells.wiki.gg/wiki/Biomes), [Enemies](https://deadcells.wiki.gg/wiki/Enemies)

Set **Curse counter** to zero to clear accumulated curse or change the count for practice. The game's mutations can affect curse added during a run. **Malaise buildup** appears when the game enables that mechanic and uses its 0–500 point scale. [Curse](https://deadcells.wiki.gg/wiki/Curse), [Malaise](https://deadcells.wiki.gg/wiki/Malaise)

The live controls use the exact build declared in the module manifest. The app passes a separate gameplay asset to the installed game executable and uses its usual save paths. Workshop export and Save Editor support remain available independently of the live session.

The backend posts one request at a time to the game's file mailbox. The game update loop consumes each request sequence at most once and checks the observed run, equipment instance or level before executing the relevant action. Replies return observed state. A change without a receipt requires a game restart before the next live change. Continuous effects run in the game update loop.

**Management** opens the Save Editor, backup manager, Workshop export, shortcuts and diagnostics using the Host's shared actions. **Disable All** resets health restoration, the run timer lock and simulation speed in one game request.

## Gameplay and progression

| Area | Controls | When changes take effect |
| --- | --- | --- |
| Combat and movement | Starting health, weapon and critical damage, weapon animation and recovery, skill and dodge cooldowns, post-hit protection, flask healing, enemy health and attack settings, rally, running speed, jump strength, gravity | Start a game with the exported Workshop mod active |
| Economy and drops | Gold and cell multipliers, shop and blueprint costs, blueprint chance, ammunition and its recovery, equipment level, scroll counts | Start a game with the exported Workshop mod active |
| Biomes and rules | Enemy density, elite-room chance, trap frequency, timed doors, rune and Boss Stem Cell requirements on exits, fountain access, carried Malaise | Start a game with the exported Workshop mod active |
| Checkpoint | Health and max health, flask charges, three stat tiers, gold, cells, bank debt, curse, Malaise, timer, equipped item levels and ammunition | Read a supported slot and load it after applying |
| Permanent progression | Carried gold and cells, absorbed and activated Boss Stem Cells, traversal and mode runes, Legendary Forge investments, existing blueprint entries | Read a supported slot and load it after applying |
| Native modes | Assist Mode and Custom Mode settings in the game's existing files, including map reveal, multiple deaths, enemy and trap settings, starting gold, mutation limit, infinite ammo, equipment quality, fountains, and the mod selection menu | Read the appropriate settings file and relaunch the game after applying |

The exporter reads `data.cdb` and names from the selected installation's `res.pak`. It writes a separate Workshop folder with a version-0 `res.pak` and private `settings.json`. The in-game Workshop loader, including the developer's local test slot, activates the gameplay mod. [Motion Twin's Workshop authoring guide](https://drive.google.com/file/d/1VHD_hkSQEbJMePIym3faiUbOrK8Ai5KV/view)

The Save Editor discovers standard Steam local and cloud paths and accepts managed backups opened from Save Management. A backup needs a matching current target file before Apply. The editor reads the current run state from the active checkpoint when present, updates the entered-biome copy for shared fields, and preserves the serialized scene. Apply uses the Host's stopped-game Save transaction, including the pre-write snapshot and installed-file verification.

## Verification

- The macOS model test covers sidebar startup, automatic run readiness, mutation and affix readback, encounter actions, arrival after travel, disconnect and reconnect, bilingual search, Workshop export, current and managed-backup edits, and shutdown using disposable fixtures.
- A licensed game session generated a disposable slot and options file with Steam Cloud off. The Save Editor verified changes to gold, cells, starting equipment level and Assist Mode settings, with recoverable copies of each original file.
- A diagnostic game copy used the native save reader to verify the edited slot. It read back 4,321 gold, 21 cells, a level 7 starting weapon and the Assist Mode map setting.
- Export verification covered 35 controls against a read-only copy of the Steam resource archive. The native mod loader in the diagnostic copy read 180 starting health and half the usual dodge cooldown from an exported pack. Opening the pack through the Steam Workshop menu and checking effects during play remain gameplay acceptance steps.
- A disposable gameplay session verified every editable live value, health restoration, a stationary run timer, and roughly twice the elapsed game time at 2× speed. The game initialized a weapon, a deployable skill and a shield as native world pickups with their requested equipment levels. A fresh read after each drop confirmed that the run continued normally.
- Disposable sessions at zero and five Boss Stem Cells verified curse increases, decreases and clearing. The native game reported Malaise only in the five-cell run and read back 126.75, 500 and 0 points when set through the trainer.
- Isolated Steam runs read back the addition and removal of all 56 selectable mutations, including a run with four active at the same time, and all 31 affixes the starting sword accepted. They verified map reveal, regular and elite Zombie spawns, seven regular enemies cleared in the current room, a licensed DLC pickup, and arrival in the passage to Promenade of the Condemned.
