# Dead Cells live controls: overlay today, Direct mechanism needed (#1359)

> **Superseded — historical record.** This desk inventory predates Route C.
> Its "Overlay today" column describes the launch-time overlay, which the
> #1724 cutover ([PR #1779](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1779))
> retired. The `backend/` Python files it cites were deleted in #1728
> ([PR #1944](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1944)).
> The §7 build plan was overtaken: the #1719 gate chose Route C and marked
> its Steps 2–6 superseded. The tables are kept as they were. For the current
> mechanism, see [direct-live-test.md](direct-live-test.md),
> [#1718](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1718) and
> the module tracker [#2080](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2080).

[Source snapshot](https://github.com/TeaganRicardo/MacGamingTrainer/tree/b525087d558c3a94ff9797d79d0b86ce29e3f856) · 2026-12-16 · **Desk inventory, no game run.** Nothing here was observed in Dead Cells or on a Mac. It maps every live command and standard control to what the launch-time overlay does today and to what the native Direct consumer will need. Inputs: the overlay generator, the native consumer from [#1664](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1664) and the unwired worker session from [#1700](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1700) (both merged), and the hot-patch spike on `deadcells/hot-reload-spike` (`ef8f428`, `evidence/20260616-23762174/behaviour-hooks.md` there). Anything not read directly from source is marked *inferred*.

## How to read this

Line numbers are at the snapshot. Short names:

| Short | File (under `Modules/deadcells/`) |
| --- | --- |
| `session.py:` | `backend/runtime/session.py` (Python live session, request/response files) |
| `adapter.py:` | `backend/adapter.py` (command validation and desired state) |
| `fields.py:` | `backend/runtime/fields.py` (opcodes, receipt fields, packing) |
| `blb:` | `tools/build_live_boot.py` (generates the overlay) |
| `<name>.py:` | `tools/<name>.py` (one hook family each) |
| `CM.c:` | `native/CommandMailbox.c` (the consumer, added in #1664) |

`backend/runtime/live_boot_patch.json` has no named entries. It holds 722 `[start, end, base64]` byte replacements against `hlboot.dat` SHA-256 `3d0b4b5b…dd84e`, produced by `recipe()` (blb:1460-1535) from whole-function spans. So "the patch entry" for a row is the `function <index>` span of the HashLink function it names. The spans are listed at blb:1462-1489, plus the two type spans at blb:1496. `fn N` is a HashLink function index in the pinned `hlboot.dat` (Steam build 23762174). Its name is taken from the source comment or check next to it; where the source gives no name, only the index is shown.

Every overlay handler runs on the main thread. It is prepended to `Boot.update` (fn 6130, blb:72, blb:1450-1456), which reads `request` once per frame (blb:1298-1301). Today the consumer pumps the Core mailbox from sdl.hdll's `SDL_GL_SwapWindow` import (CM.c:534-540). It answers opcode 0 (status) and opcode 1 (`data.money` write with readback) and refuses everything else with `DC_UNSUPPORTED` (CM.c:742-750).

**Mechanisms** (as requested):
- **S**: plain field read/write by the consumer on the main thread, like gold in #1664.
- **F**: per-frame enforcement of a desired value in the consumer's frame pump.
- **M**: calling a game method from the main thread (*inferred* route: `m->functions_ptrs[findex]` through `hl_dyn_call_safe`; see the open questions).
- **R**: replacing or splicing game bytecode with the spike's own patch routine.
- **not live**: offline or profile only, or no Direct equivalent needed.

Issues: [#1513](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1513) live state · [#1514](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1514) preferences/unknown outcomes · [#1515](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1515) equipment/affixes/shop · [#1516](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1516) progression/discovery/run actions. Where an issue's text does not name the control, the assignment is *inferred*.

## 1. Preference features (25)

There are 25 features: `DESIRED_FIELDS` (adapter.py:21-27) is exactly the catalog's 17 toggles and 8 values (cheats.py:41-65). Each feature reaches the game in three ways:
- `set_desired {feature, value}`: stored only (adapter.py:148-153).
- `live_set {field, value}` when connected (adapter.py:273-283 → session.py:365-376, opcode = `EDITABLE` ordinal, fields.py:124-158).
- One packed `live_apply_preferences` (session.py:393-414 → blb:1216-1268). Toggles use bit `n` of `PREFERENCE_FLAGS` (fields.py:225-227). Drop chances, the cell bonus and multipliers use the packed words described at fields.py:45-50 and fields.py:190-194.

Most overlay toggles are a Bool global written by `apply_field` (blb:1180-1185) and read by a splice in a game function.

| # | Control → feature/field | Command, params | Overlay today | HashLink objects / fields / methods | Direct | Issue |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | invincibility → `invincible` | `live_set` op 125 · pref bit 4 | Global `invincible` (blb:95). A 4-op prefix in `en.Hero.canReceiveAttack` returns false (blb:139-163, installed blb:1278) | fn 2041 (Hero, AttackData)→Bool | **R**: 4-op prefix, Bool guard, no signature change (smallest splice) | #1514 |
| 2 | infiniteHealth → `lifeLock` | op 14 · bit 1 | Native debit guard in `Entity.applyAttackResult` (`life_lock.py`, installed in `build_live_boot.py`): when `lifeLock` is on, target is `Game.ME.hero`, and `hero.life > 0`, zeroes the 1-HP and normal/lethal life decrements without frame healing or calling `Hero.setLifeAndRally` | fn 852 (`Entity.applyAttackResult`); `hero.life`, `Game.ME.hero` | **R** (native debit interception; no `Boot.update` frame refill) | #2272 |
| 3 | noSkillCooldowns | op 127 · bit 5 | Tail of `Hero.onActiveSkill` resets the still-equipped skill after stock completion (no_skill_cooldown.py:15-53, blb:1281) | fn 4603 (cooldown start fn 4635) | **R** | #1514 |
| 4 | infiniteAmmo | op 134 · bit 13 | Debit guards in base consume and per-weapon shot paths (ammo_consume.py:203-264, blb:1483) | fns 1845, 1741, 35307, 35214, 35356, 35365, 35359; `InventItem.ammo` | **R** (7 functions) | #1514 |
| 5 | rapidFire | op 129 · bit 10 | Halves native ranged attack clocks of the equipped hero (rapid_fire.py:84-129, blb:1482) | fns 1896, 1505, 35122, 35120, 35121, 36157, 35344, 35525 | **R** (8 functions) | #1514 |
| 6 | invisible | op 131 · bit 9 | Every frame (blb:305-332, called blb:1296): when idle and outside a cinematic, keep an owned affect 48 with value 131073 alive. Turning it off removes only that entry (blb:299-303, blb:1182-1185); disable does the same (blb:1211) | `hero.invisibilityTimer`, `hero.cd` (fn 340), `Entity.getAffect` 880, `hasAffect` 873, add affect 2083, `removeAffects` 882, `Game.hasCinematic` 664 | **F** with M calls each frame. An affect is an object list entry, so no field write creates one | #1514 |
| 7 | infiniteGold | op 136 · bit 11 | Free shop purchases, **not** a kept wallet. `ShopBooth.onActivate` snapshots the global. `ShopBooth.buy` gains a 4th Bool that skips the gold debit (fn 1977), and the pickup receipt carries it (free_shop_purchases.py:32-95, blb:1280) | fns 18788, 18789, 24538; **types 10506** (enum gains a field) **and 10508** (`buy` gains an argument), spans blb:1496 | **R, blocked as written**: the spike's routine cannot change types live (spike Q1). Needs a Direct variant with no type change | #1514 |
| 8 | infiniteCells | op 137 · bit 12 | Skips the cell debit (fn 1983) at the Collector and the Legendary Forge, and keeps their native UI (cell_investments.py:44-95, blb:1279) | fns 14745 `CollectorPanel.canInvest`, 14754 `tryInvest`, 14700 `ForgeLegendary.onTryToInvest` | **R** | #1514 |
| 9 | noMalaise | `live_set noMalaise` → op 122 (session.py:504-510, blb:1270-1274) · bit 2 (blb:1254-1258) | 5-op prefix in `Hero.addInfection` drops positive gains (malaise_effect.py:10-46, blb:1277) | fn 1948 | **R** | #1514 |
| 10 | freezeTimer → `stopGameTime` | op 13 · bit 0 | `SetField data.stopGameTime` (blb:1178-1179); disable clears it (blb:1210) | `tool.GameData.stopGameTime` (stock Bool) | **S** | #1514 |
| 11 | infiniteFlasks → `unlimitedFlasks` | op 126 · bit 7 | 2-op gate skips only the charge decrement in `HealFlask.onEnd` (blb:165-194, installed blb:1468) | fn 34985 (get/set healings 13794/13795) | **R** | #1514 |
| 12 | unlimitedJumps | op 121 · bit 3 | `AirJump.canUse` exhausted-count result reads the global (air_jump.py:55-82, blb:1469-1471) | fn 34909 | **R** (same splice as row 50) | #1514 |
| 13 | revealHidden | op 170 · bit 16 | Draws hidden mobs, secret blocks, levers, breakable ground and passages without discovering them (reveal_hidden.py:124-133, blb:1489) | fns 1088, 24024, 24042, 15247, 19102, 8963, 3048; new string constant and global `reveal_tag` (blb:109) | **R** (7 functions; appends a string, ints and a global) | #1514 |
| 14 | oneHitKills | op 130 · bit 8 | Guard in `Entity.applyAttackResult`. A secondary-damage scope global (type 321) is set at six call sites (player_damage.py:104-173, blb:1475-1478) | fn 852; scope in fns 2155, 2017, 1076, 1083, 18735, 21217 | **R** (shares the scope with row 22) | #1514 |
| 15 | noKnockback | op 128 · bit 6 | `Hero.onDamage` skips the ordinary hostile-mob hit impulse at op 835 (hit_knockback.py:10-61, blb:1282) | fn 2017 (impulse fn 2046) | **R** | #1514 |
| 16 | freeMovement | op 144 · bit 14 | Flight through stock physics: steer in the hero update, skip gravity in the position update (free_movement.py:176-210, blb:1479-1481) | fns 2155, 949 | **R** (shares the splice with row 24) | #1514 |
| 17 | ignoreDoorConditions | op 159 · bit 15 | Door, ZDoor and challenge-door gates take their success branch at interaction only (traversal.py:68-153, blb:1473) | fns 2062, 18913, 25046, 14056, 14053, 26558, 16731, 19482, 26543, 16673 | **R** (10 functions) | #1514 |
| 18 | equipmentDropChance | op 156 · loot word slot 0 | Reweights the native biome equipment lottery (equipment_drop.py:6-41, blb:1486) | fn 18965 `LootGen.generateLootOnMobs` | **R** | #1514 |
| 19 | extraFoodDropChance | op 157 · slot 1 | Overrides the optional second food roll (food_drop.py:6-34, blb:1487) | fn 18965 | **R** | #1514 |
| 20 | extraGemDropChance | op 158 · slot 2 | Adds one ordinary gem after native gold allocation (extra_gem_drop.py:11-98, blb:1488) | fns 19010, 19002 (add gem 19000) | **R** | #1514 |
| 21 | blueprintDropChance | op 143 · pref bits 17-23 | Optional non-outfit blueprint on the native LootGen path (blueprint_drop.py:78-254, blb:1485) | fns 18965, 18967, 18968, 19029 | **R** | #1514 |
| 22 | damageMultiplier | op 154 · multiplier word slot 2 | Scales outgoing hero damage in `AttackUtils.updateDamages` (player_damage.py:60-101, blb:1475-1478) | fn 35956 | **R** | #1514 |
| 23 | cellsMultiplier | op 155 · pref bits 24+ | Scales newly materialized enemy cells in `Level.updatedDelayedLoots` (enemy_cell_drops.py:8-69, blb:1472) | fn 2385 | **R** | #1514 |
| 24 | movementSpeed | op 153 · slot 1 | Scales the native walk impulse (free_movement.py:118-131, 194-200) | fn 2155 | **R** | #1514 |
| 25 | gameSpeed | op 15 · slot 0 | Replaces `Boot.update` op 68 (frame multiplier `ToSFloat` → `Mov`) with the global (blb:1283-1287, blb:334-339) | fn 6130 itself | **R**. Whether a stock field (for example a timer scale) could stand in is *unchecked* | #1514 |

## 2. One-shot catalog actions (13)

Rows 27 and 28 are `live_set` with value 0. They share their method with rows 34 and 35.

| # | Control | Command, params | Overlay today | HashLink objects / fields / methods | Direct | Issue |
| --- | --- | --- | --- | --- | --- | --- |
| 26 | refillFlasks | `live_refill_flasks {runId}` → op 112 (session.py:517-520) | Uses the base `Heal.onFountainRefill` when below capacity, then checks the count (blb:1123-1135) | `HeroMainSkillsManager.getEnabledMainSkill` 4719, `Heal.get_maxHealings` 13796, `get_healings` 13794, `onFountainRefill` 13807 | **M**. The count is a getter/setter on the Heal skill plus HUD; there is no single field | #1516 |
| 27 | liftCurse | `live_set {curseCounter: 0}` op 10 | `Hero.reduceCurse(current)` (blb:1004-1021) | `hero.curseCounter`; fn 2028 | **M** (= row 34) | #1516 |
| 28 | clearMalaise | `live_set {heroInfection: 0}` op 11 | `Hero.setInfection(0)` only if `User.br_hasInfection` (blb:1163-1166) | fn 1944, fn 233; `data.heroInfection` | **M** (= row 35) | #1516 |
| 29 | addScroll | `live_add_scroll {runId}` → op 111 (session.py:512-515) | Refuses if a `TierSelect` is open, paused or in a cinematic. Otherwise allocates a `ui.TierSelect` for item `AnyUp` and checks that it is frontmost (blb:1072-1121) | `ui.Process.ALL`, `Std.is` 6007, `InventItem.fromItem` 552, `TierSelect` constructor 18952 | **M**, plus allocating an HL object from C (`New` + constructor) | #1516 |
| 30 | revealMap | `live_encounter {action: reveal, runId, sceneId}` → op 106 | Minimap reveal and `hero.assistMapRevealed = true` (blb:922-930) | `HUD.ME.minimap.fow`; fn 3317 | **M** (the flag alone does not reveal) | #1516 |
| 31 | activateTeleporters | `live_encounter {action: teleporters}` → op 160 | Opens each unbroken, unopened Teleport and reveals its room (traversal.py:55-65, blb:931-932) | `stage.entitiesByClass` (fn 339), `Teleport.open` 7582, map reveal 3191 | **M** | #1516 |
| 32 | refreshShop | `live_refresh_shop {runId, sceneId}` → op 113 (session.py:522-527) | Picks the area's `ShopReroll` and runs its normal activation, then checks `remainUses` (blb:869-884, shop_restock.py:11-83) | fn 21432 `ShopReroll.onActivate`; `remainUses` | **M** | #1515 |
| 33 | teleportToExit | `live_encounter {action: exit, id}` → op 108 (adapter.py:432-447) | Finds the `Exit` to `destLevel = id`, checks the cell, moves the hero and tracks the camera (traversal.py:32-52, blb:959-966) | fns 815, 831, 2012 `Hero.setPosCase`, 2151 `onTeleportation`, 2858 `Viewport.track` | **M** | #1516 |
| 34 | restockShop | `live_restock_shop {runId, sceneId}` → op 140 (session.py:529-535) | Moves the next native reserve row into a new paid `ShopBooth` at an empty authored slot (shop_restock.py:118-202, blb:952-955) | `ArrayObj.splice` 57, `ShopBooth` constructor 9544, `Entity.init` 783, `LevelMap.getRoomAt` 3179, eligibility 21433 | **M**, plus object allocation | #1515 |
| 35 | resetMutations | `live_reset_mutations {runId}` → op 133 (session.py:537-545) | Frontmost `ui.PerkSelect` only. Takes the free or paid native reset path, then checks money, `perkResetCount` and mutation count (blb:591-630) | fns 25972, 25987, 37335, 25977, 25989; `Game` 626/627, bossRush 5109; `data.money`, `data.perkResetCount` | **M** | #1516 |
| 36 | makeLegendary | `live_make_legendary {runId, slot, token}` → op 146 (session.py:588-614) | Stock Wish-style regeneration on the exact equipped item (equipment_legendary.py:14-78, blb:802-808) | `ItemGen` constructor 15610 (`New`), `generateStats` 15596, finalize 15595, hero refresh 1998; affix checks 490/498/500/506 | **M**, plus object allocation | #1515 |
| 37 | reforge | `live_reforge {runId, slot, token}` → op 132 (session.py:579-586) | `ForgeLegendary` reforge with a null receiver, then identity, level and quality readback (blb:720-743) | fn 14928; 485, 473, 531, 472, 488 | **M** | #1515 |
| 38 | collectorProgress | `live_complete_collector {runId, profileGeneration, menuID, id}` → op 147 (session.py:466-492) | Sets a completion-scope global to the selected `ItemProgress`, then calls the stock `CollectorPanel.tryInvest` (collector_progress.py:7-116). The guard spliced into fns 14745/14754/5570 completes only that row (cell_investments.py:31-38, 96-107) | `ui.CollectorPanel.ME`, `metaList`, `profile.itemProgress`; fns 14754, 5570, 5545, 5569, 14767 | **R** (completion guard) then M | #1516 |

## 3. Other `live_set` scalar values (13)

These fields are in `EDITABLE` but are not catalog controls. All are `live_set {field, value}` with opcode = the field's ordinal (fields.py:148-158). The workbench edits all of them except `debt` (frontend `DeadCellsWorkbench.swift:31-47`); `debt` is accepted by the backend only.

| # | Field | Op | Overlay today | HashLink | Direct | Issue |
| --- | --- | --- | --- | --- | --- | --- |
| 39 | `money` (gold) | 1 | Native add/remove by delta (blb:1138-1152) | `data.money`; fns 1976/1977 | **S**: **done in #1664** as a direct field write (CM.c:773-783) | #1513 |
| 40 | `cells` | 2 | Same, on the hero (blb:1138-1152) | `hero.cells`; fns 1982/1983 | **S** (follow #1664; M fallback if the HUD lags) | #1513 *inferred* |
| 41 | `debt` | 3 | Same (blb:1138-1152) | `data.debt`; fns 1979/1980 | **S** | #1513 *inferred* |
| 42 | `life` (health) | 4 | `Hero.setLifeAndRally(value, 0)` (blb:1153-1154) | fn 1991 | **M**: rally and HUD state | #1513 *inferred* |
| 43 | `healings` (flasks) | 6 | `Heal.set_healings` then HUD flask update (blb:1167-1173) | fns 4719, 13795, 13796, HUD 5327 | **M**: setter property plus HUD | #1516 |
| 44-46 | `tacticTier`, `brutalityTier`, `survivalTier` | 7, 8, 9 | Adds or removes `TacticUp`/`BrutalityUp`/`SurvivalUp` inventory items, then `computeTiers` (blb:1029-1055) | `Inventory.countItemKind` 448, `add` 422, `removeOne` 434, `fromItem` 552, `Hero.computeTiers` 1961 | **M** ×3: a tier is derived from an inventory count, so it has no field to write | #1516 |
| 47 | `curseCounter` | 10 | `Hero.curse(+n, hidePopup)` or `reduceCurse(-n)` (blb:1004-1021) | fns 2029, 2028 | **M** | #1516 *inferred* |
| 48 | `heroInfection` (malaise) | 11 | `Hero.setInfection(v/100)` if `User.br_hasInfection` (blb:1163-1166) | fns 1944, 233 | **M** | #1516 *inferred* |
| 49 | `gameTimeS` (level time) | 12 | `SetField data.gameTimeS` (blb:1176-1177) | `data.gameTimeS` (Float) | **S** | #1513 *inferred* |
| 50 | `extraJumps` | 169 | Writes globals `jump_limit = v+1`, `jump_run = curRunId` (blb:1157-1162), read by the `AirJump.canUse` splice (air_jump.py:55-82) | fn 34909; `data.curRunId` | **R** (shares the splice with row 12); the write itself is then S | #1516 *inferred* |
| 51 | `scrollFragments` | 48 | Adds or removes `QuarterUp` items, then `Hero.hudUpdateKeyStock` (blb:1029-1055) | 448, 422, 434, 552, 2172 | **M** | #1516 |

## 4. Remaining live commands (15)

Commands already covered above: `live_encounter` (rows 30, 31, 33), `live_reset_mutations` (35), `live_make_legendary` (36), `live_reforge` (37), `live_complete_collector` (38), `live_add_scroll` (29), `live_refill_flasks` (26), `live_refresh_shop` (32), `live_restock_shop` (34).

| # | Command, params | Overlay today | HashLink | Direct | Issue |
| --- | --- | --- | --- | --- | --- |
| 52 | `live_launch {}` | Builds `DeadCellsTrainer.hl` from `hlboot.dat` and launches the game with it (session.py:314-354) | whole bytecode | **not live**: replaced by attach (`RosettaDirectBootstrap` + `MGTCommandMailboxBootstrap`, #1662/#1700) | #1513 |
| 53 | `live_state {}` / `{readOnly}` | Status request op 0. The 82-token receipt is built every request (blb:1380-1449). See §5 | see §5 | **M**. #1664 already answers with the plain-field subset (S); full parity needs getters | #1513 |
| 54 | `live_apply_preferences {pid, runId}` | One packed write of all 25 features (session.py:393-414, blb:1216-1268) | globals plus `data.stopGameTime` | **S** (composite): the consumer stores desired state. Each feature still needs its own §1 mechanism, and until those exist the consumer must refuse the whole packet, never apply part of it | #1514 |
| 55 | `live_disable {}` / `{resetDesired}` | op 101: resets every flag, multiplier and chance global and `stopGameTime`, and removes the owned invisibility (blb:1199-1214) | globals, `data.stopGameTime`, fn 882 | **S** (composite) plus one M call (fn 882) | #1514 |
| 56 | `live_set {field: ammo, value, runId, slot, token}` | ops 171/172: bound to the observed slot token; writes `item.ammo` within `getMaxAmmo`, then HUD update (ammunition_observation.py:15-59, session.py:378-391) | `HeroWeaponsManager.findItemInMain` 4799, `InventItem.getMaxAmmo` 494, `item.ammo`, `HUD.updateAmmo` 5318 | **M**: the write is a field, but eligibility and capacity need getters and the HUD needs a call | #1515 *inferred* |
| 57 | `live_mutation {runId, action: add\|remove, id}` | ops 102/103: `Inventory.add(fromItem(id))` or `removeOne(id)`, then `computeTiers` and `hudUpdatePerkStock` (blb:557-572, session.py:547-553) | 460, 552, 422, 434, 1961, 2173 | **M** | #1516 |
| 58 | `live_grant_rune {runId, profileGeneration, runeId}` | op 135: `ItemMetaManager.addPermanentItem`, `Inventory.add`, `Main.ME.waitToSave`, then refreshes scene entities as the stock pickup does (blb:471-520) | 5559, 5560, 460, 422; entity refresh 19051, 15154, 19083, virtual slot 29 | **M** | #1516 |
| 59 | `live_blueprint_discovery {action: options\|discover}` | op 152. With ordinal −1 it lists candidates in the detail token. Otherwise it calls `ItemMetaManager.revealItem` and requests the stock save (discover_blueprint.py:6-86, session.py:442-464) | `$Data.item.byId` 295, 5556, 5546, `Hero` 2001, 5544, 5545; `Game` 625/627 | **M** (both actions; even the listing needs method calls) | #1516 |
| 60 | `live_affix {runId, action, slot, token, id}` | ops 104/105: `canReceiveAffix`, then `addAffix` or `removeOneAffix`, then inventory refresh (blb:779-829, session.py:616-633) | 499, 503, 502, 1961, `HUD.initItems` 5332 | **M** | #1515 |
| 61 | `live_gear_level {runId, slot, token, level}` | op 123: `InventItem` set level, then hero equipment refresh (blb:653-685) | 490, 472, 474, 1998 | **M** | #1515 |
| 62 | `live_gear_quality {runId, slot, token, quality}` | op 139: adds or removes `QualityUp` affixes until the tier matches, then checks that nothing else changed (equipment_quality.py:10-53, blb:745-777) | 488, 499, 503, 502, `item.ammo` | **M** | #1515 |
| 63 | `live_spawn_equipment {runId, sceneId, id, level, quality}` | op 100: builds an `InventItem`, sets level and quality, places a new `ItemDrop` at the hero (blb:347-397) | 552, 474, `New en.inter.ItemDrop` + constructor 10015, `init` 9982, `setPosCase` 859 | **M**, plus object allocation | #1515 |
| 64 | `live_outfit {id, generation}` | op 141: `Hero.applySkin` inside a trap; restores `user.heroSkin` even on an exception (live_appearance.py:39-62, 65-129) | fn 1966; `user.heroSkin`, `hero.spr`; overlay globals for sprite, outfit, head, scene and generation (blb:80-84) | **M**. The call must be exception-safe (*inferred*: `hl_dyn_call_safe`, then restore in C) | #1515 |
| 65 | `live_head {id, generation}` | op 145: finds the `customHead` row, disposes the old head, creates and initializes a new one with `forcedCustomHead` (live_appearance.py:4-36) | fn 2200, virtual slots 122 (`Hero.createHead`) and 0 (init); `$Data.customHead` | **M** | #1515 |
| 66 | (overlay only) `SPAWN_ENEMY` 107, `CLEAR_ROOM` 110 | Handlers exist (blb:933-948, 831-867), but `live_encounter` accepts only `reveal`, `teleporters` and `exit` (adapter.py:433-438) | — | **not live**: unreachable; do not port | — |

| # | Offline commands | Direct |
| --- | --- | --- |
| 67 | `status`, `set_desired`, `restore_desired`, `disable_all`, `list_profiles`, `save_profile`, `load_profile`, `delete_profile`, `diagnostics`, `export_workshop`, `workshop_catalog`, `item_description_catalog`, and the Save Editor specs (command_contract.py:26-71) | **not live**. They stay in the worker. `set_desired` becomes a `live_set` only through the Host when connected (frontend `DeadCellsModel.swift:431-454, 560-575`) |

## 5. `live_state` receipt tokens

The receipt has 2 + 60 + 14 + 6 tokens (session.py:699). #1664 fills `money`, `cells`, `life`, `maxLife`, the profile generation, the level ID and the scene, and writes `-` for the rest (CM.c:786-818).

| Tokens | Source today | Direct |
| --- | --- | --- |
| sequence, `runId`, `money`, `cells`, `debt`, `life`, `maxLife`, `curseCounter`, `gameTimeS`, `stopGameTime`, `assistMapRevealed`, level ID, scene, `item.ammo` | Plain fields (blb:1425-1427, 1436-1439) | **S** (7 of them done in #1664) |
| `heroInfection` | `data.heroInfection`, gated by `User.br_hasInfection` 233 (blb:1398-1402) | M (gate) + S |
| Feature flags, multipliers, chances, `cellsMultiplier`, `extraJumpsOverridden`, `runeProfileGeneration`, equipment slot tokens, wardrobe generation | Overlay globals (blb:79-121, 399-407, 641-651) | **S** on consumer-owned C state. Held object references (profile, equipment items, sprite) need `hl_add_root`, as #1664 does for the profile (CM.c:135-137, 571-574) |
| `healings`, three tiers, `scrollFragments`, `activeBossCells`, `bossStemCells`, `recyclingLevel`, `goldReservesLevel`, three `forgeInvested*` | Getters 13794, 448, 223, 222, 5567, 5565, 5578 (blb:1382-1424) | **M** |
| `extraJumps` cap | `Game`/`Inventory` modifier checks 633/458 (air_jump.py:23-53) | **M** |
| Rune grants (4 × available/owned/active) | 5559, 460, `$Data.item.byId` 295 (blb:452-469) | **M** |
| `remainingEnemies`/`totalEnemies` | `Level.get_mobsLeftCount` 2313 / `get_totalMobCount` 2312 (blb:886-900) | **M** |
| Owned DLC | `Meta.hasDlc` 36078 × 5 (blb:995-1002) | **M** |
| Mutations | `Inventory` 431 + `getItemKind` 531 (blb:1440) | **M** |
| Six equipment records | Getters 436/462/425/440, then 531, 472, affix arrays, and a CastleDB scan with `canReceiveAffix` 499 for compatible affixes (blb:632-651, 687-718, 975-993) | **M** (the compatible-affix scan is the costliest read; the overlay caches it per slot) |
| Shop availability | `area_shop` scan (blb:902-909) | **M** |
| Collector selection, wardrobe witness, blueprint discovery list | collector_progress.py:7-116, live_appearance.py:65-129, discover_blueprint.py:6-86 | **M** |

## 6. Counts

| Mechanism | Rows | Count |
| --- | --- | --- |
| S | 10, 39, 40, 41, 49, 54, 55 | 7 |
| F | 2, 6 | 2 |
| M | 26-37, 42, 43, 44-46, 47, 48, 51, 53, 56-65 | 31 |
| R | 1, 3-5, 7-9, 11-25, 38, 50 | 24 |
| not live | 52, 66, 67 | 3 |

Of the 24 R rows, row 7 (`infiniteGold`) cannot use the spike's routine as written, because it changes two types. Rows 38 and 50 need R only for a guard; their action is then M or S.

Possible F stand-ins, if R is delayed (*inferred*; each changes behaviour and needs the owner's decision): `unlimitedFlasks` → refill each frame; `infiniteAmmo` → hold `item.ammo` at capacity; `noSkillCooldowns` → clear the skill's cooldown entry each frame; `infiniteGold` → hold `money` high (today it is free purchases, not a full wallet).

## 7. Build plan (cheapest first, one PR each)

1. **S writes and plain reads** (#1513). Extend the opcode whitelist (CM.c:742) to ops 2, 3, 12 and 13 (rows 10, 40, 41, 49). Fill every S token in §5. This reuses #1664's field lookup only; there is no new risk.
2. **M foundation and scalar M** (#1516, #1513). Resolve the module's `functions_ptrs` and call through `hl_dyn_call_safe`, with HL `String` and object allocation from C. Rows 26-28, 42-48, 51 and the M getters in §5. Hold back any write whose readback is unclear: it is UNKNOWN, as in #1664.
3. **F pump and desired state** (#1514). Consumer-owned desired flags, an enforcement step in the swap hook, rows 2 and 6, and rows 54/55 for S/F features only. Refuse a packet that carries an R feature.
4. **Equipment** (#1515). GC-rooted slot tokens, then rows 56, 60, 61, 62, 36 and 37.
5. **Run and progression actions** (#1516). Rows 29-31, 33, 35, 57, 58, 59, then shop rows 32 and 34 (#1515).
6. **Object creation and cosmetics** (#1515). Rows 63, 64 and 65 (allocation plus exception-safe calls).
7. **R foundation** (#1514), only after the Rosetta check below passes. The spike's `own` sequence with a slim overlay; first hook row 1 (4-op prefix, Bool guard).
8. **R batches** (#1514): combat (9, 11, 15, 3, 22 + 14); traversal (12 + 50, 16 + 24, 17, 13); loot (18-21, 23); weapons (5, 4); economy (8 + 38); then 25 (`Boot.update` itself).
9. **`infiniteGold`** (row 7). Design a variant with no type change first.
10. **Retire the overlay** (#1359): `live_launch`, `live_boot_patch.json`, `build_live_boot.py` and the file exchange.

## 8. Open questions only the real game can settle

1. Does Rosetta drop its translation when `hl_jit_patch_method` rewrites an entry that has already run (spike Q4)? This blocks all R rows.
2. Does the shipped `deadcells` export `hl_code_read`, `hl_jit_*` and `hl_module_alloc`? Are the locals `cur_modules` and `call_jit_c2hl` in its symbol table? Do the 1.10 `hl_module`/`hl_code` layouts match (spike "still to verify" 1-2)? M needs the module's `functions_ptrs` too.
3. After the S write to `money` (and `cells`, `debt`), does the HUD update, or does it lag until the next native change (open point from #1664)? This decides between S and M for rows 39-41.
4. The overlay ran before the frame's update, at `Boot.update` entry; the hook runs at present. Do actions that open UI (29), spawn entities (34, 63), teleport (33) or rebuild sprites (64, 65) behave the same between render and the next update?
5. Is `Main.ME.waitToSave` (rows 58, 59) consumed the same way when it is set from the swap hook?
6. Does `GameData.stopGameTime` (row 10) persist across level transitions and cinematics, or does the game clear it, in which case it becomes F?
7. Which HashLink threads run in the game, and does any of them execute a function the R rows patch (spike "still to verify" 6)?
8. What do the F pump (rows 2 and 6, about 10 calls a frame) and a full R install cost in frame time under Rosetta?
9. Does a game method that throws (for example `Hero.applySkin` in row 64) unwind cleanly back into `hl_dyn_call_safe` from the swap hook under Rosetta?
