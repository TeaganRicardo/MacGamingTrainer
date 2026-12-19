# Steam v1.0.6.790.mac, build 27054572, Apple Silicon

The [source hashes](installed_source_hashes.json) and [registration recipe](unity_plugin.json)
identify the tested installation. These notes separate observations from the
earlier game trials and verification of the expanded standalone module.

## Observations from earlier ARM64 game trials

- The original Steam installation matched the source hashes. Deep signature
  verification already reported missing DevQuickSaves resources on the stock
  installation and a copy. A matching hash set makes no claim about the
  signature of the entire game bundle.
- With the game stopped, the earlier trainer prepared the installed game.
  Launching the installed app externally connected to the open trainer.
  Restarting MGT with the game running offered Direct and manual connection
  succeeded. Launching via MGT's Steam URL also connected. The Steam library
  Play button was not separately exercised.
- After delaying breath access until the diver and initial items were ready,
  a dive started alive and oxygen decreased normally. This observation does
  not establish a single cause for the earlier deaths on entry.
- After swimming, the oxygen switch held 478/480 without refilling to 480.
  The damage and ammo switches reported enabled. Speed changed from 0.5×
  to 1.5×. After Disable All, oxygen dropped to 476. After locking again at
  475, disconnecting, swimming and reconnecting, the observation was 472
  and the switches were off. A separate test of ammo consumption on a
  copy showed 8 → 7 → 8. No actual damaging encounter was established.
- A separate, temporary game-side experiment changed the readings below,
  sampled them again and restored the inputs. In-game swim speed calculation
  went from 2.3 to 2.875 at 1.25×. Pressure tolerance, actual invulnerability
  duration, breathing cadence and use of story-locked items remain unverified.

| Parameter | Original | Edited |
| --- | --- | --- |
| Oxygen / capacity | 477 / 480 | 372 / 502 |
| Rounds / magazine | 8 / 8 | 6 / 12 |
| Salvage drone calls / crab traps | 0 / 0 | 3 / 2 |
| Swimming multiplier | 1 | 1.25 |
| Dive depth parameter | 0 | 220 |
| Hit protection duration | 2 | 3 |
| Breath interval multiplier | 1 | 1.2 |

Game file restoration was checked by comparing the original Unity settings
byte for byte and checking that the module plug-in was absent. Normal game
autosaves and Steam cache changes were retained. No user save was restored.

## Expanded module verification

The final value protocol, slider, layout, search and shortcut changes were
verified at code level. The macOS fixture runs the Host, Swift worker and
native mailbox with synthetic game callbacks. It covers setup and rollback
on temporary files, all 11 edits, five toggles, guarded entry, weapon changes,
pause, external time changes, disconnect and loss of a write acknowledgment.
It also tests shortcut dispatch after entering a dive without focusing MGT.
The portable contract checks worker behavior and localized resources.

The sidebar test measures the production SwiftUI card with the official
uppercase name, icon and status dot. Before the spacing change the card took
60 points at the standard width and 58 with extra space. The test now
requires the same height at both widths. The launch tests distinguish a
stock installation, a detected game with no live session and an external
compatible session. The last case must connect without a manual test action.

This is not a full real-game run of the final artifact. In particular, the
system-wide key chord did not produce a visible effect in the earlier
automated UI trial. Check physical shortcuts and the final sidebar layout
separately if doing manual acceptance.

## Feature selection

The [FLiNG trainer](https://flingtrainer.com/trainer/dave-the-diver-trainer/),
[WeMod feature list](https://community.wemod.com/t/dave-the-diver-cheats-and-trainer-for-steam/235998),
[public CT listing](https://vgtimes.com/games/dave-the-diver/files/82648-table-for-cheat-engine-upd-23-04-2025.html)
and [Super Dave diving mod](https://github.com/devopsdinosaur/dave-the-diver-mods/blob/7ed1a8c68f98003dc41137185749371027602ce6/super_dave/Diving.cs)
were used to compare features. Only public listings were used for the CT
comparison. No Windows table or third-party loader ships with this build.

Ammo, drones and traps use the observed positive count as a floor. Pickups
above the floor are preserved. Changing that count in the trainer updates
the floor. A different weapon releases the ammo lock. Oxygen and damage use
separate game switches. Pause or a script overriding time releases speed.

The trial weight multiplier changed its own getter but maximum load stayed
at 185. Weight, currency, weapon damage, consumable batteries and restaurant
actions have no verified end-to-end implementation in this build and are
omitted from the catalog.
