# Vampire Survivors / 吸血鬼幸存者: functions and evidence

Build: Steam app `1794680`, build `27500607`, version `1.17.129`, Unity `6000.3.24f1` IL2CPP, native `arm64` only. File identities are in [identity.md](1.17.129-27500607/identity.md) and [installed_source_hashes.json](1.17.129-27500607/installed_source_hashes.json). Addresses below are offsets in that build's `GameAssembly.dylib`.

**What has been checked.** Every hook entry, field, method signature, enum name and unlock table was compared with the installed files. The native rules, request packets, receipts, page readings and the Save Editor have tests. A few were also watched in the running game, listed under [Real-game check](#real-game-check). The other effects have **not** been watched in a running game, and the Save Editor has written no real save.

**Scope.** Local play. Effects rest, and edits are refused, unless the game reports that it is not in an online session (`GameManager.get_IsOnlineMultiplayer`). Steam achievements are not touched directly; the game itself may still award one for progress it sees.

## Real-game check

2027-01-01, on this build, with Core and pack from `4a7c5fd96`. The game ran with Orca Unlocker loaded. The save was copied first, and no permanent action was used.

| Checked | Seen |
| --- | --- |
| Launch and connect | Connected about 9 s after launch, without errors. |
| Readings | Every stat agreed with the pause screen, except Magnet: the page showed 150% and the game 94. |
| `might` set to 200% | The pause screen showed +101%: 200%, plus 1% from a level-up. |
| `freezeStageTimer` | The clock stayed at 00:05 while the kills went from 2 to 139. |
| `spawnPickup`, Roast Chicken | It appeared beside the character. |
| Disable All, then quitting the trainer while connected | The clock ran on, and so did the game. |

The Magnet edit of that version reported success but could not change the pickup range. It wrote `PlayerModifierStats.Magnet`, which only adds up bonuses. The card now uses the radius, described below. The corrected card has **not** been watched in a running game.

## Sources

1. **Wand (formerly WeMod), 15 options:** Unlimited Health, Set Damage Multiplier, Guaranteed/Force Item On Level Up, Choose Item to Force, Set Coins, Force Duplicate Next Weapon, Force Duplicate Next Accessory, Set Level, Set Experience/XP, Get Stat, Set Stat, All Characters Available, Always Get Best Treasure, Instant Treasure Opening Animation, Timer Speed Multiplier.
2. **FLiNG and 3DMGAME listings:** God Mode, Unlimited Health, Coins (run, lifetime, total), Player Speed, Easy Kills, Enemy Speed, Freeze Enemies, EXP Multiplier, Player Level, Golden Eggs, Damage Multiplier, Max/Instant Treasure, Game Speed. The `flingtrainer.com` search asked for a bot check and was left alone.
3. **Fearless Revolution tables, Cheat Evolution and PLITCH listings:** HP, God Mode, XP, Level, Coins, Coin/EXP/Damage Multipliers, One-Hit Kill, No Cooldown, Magnet, Attack Radius, Enemy Speed/Freeze, Force Pause, all player stats, Game Speed, item forcing, chests, Arcanas and Golden Eggs. The `.CT` attachments need a login and were not read.
4. **Other packs here,** for shared names, section order and the meaning of "Keep".
5. **The game's own files:** `VampireSurvivors.Runtime.dll` metadata and code, `resources.assets`, and the format of `SaveData`. Names come from the game's English and Simplified Chinese texts.

Public listings were read as text. No trainer was downloaded or run.

## Values

A value is read and written where the game keeps it. `EggFloat` and `EggDouble` hold the run's own amount and the Golden Egg bonus apart; the page shows their sum and an edit leaves the bonus alone.

| Control | From | Decision | Player gets; not covered | Root evidence |
| --- | --- | --- | --- | --- |
| `health`, `maxHealth` | 1, 2, 3 | keep | Current HP and Max Health of this run. Does not revive. | `CharacterController._currentHp`; `PlayerModifierStats.MaxHp` |
| `level` | 1, 2, 3 | keep | The level and its next XP goal. Skipped level-up choices do not appear. | `CharacterController._level`, then `LevelUpFactory.CalculateXpFactor` |
| `xp` | 1, 3 | keep | Current XP. Reaching the goal opens the game's level-up screen. | `CharacterController._xp` |
| `coins` | 1, 2, 3 | keep, permanent | Coins of the active mode, main game or current Adventure. | `PlayerOptions.get_Config().Coins` through `SetCoins`, then `Save` |
| `adventureStars` | 5 | add, permanent | Adventure Stars, shared by all Adventures. | `PlayerOptions._mainGameConfig.AdventureStars`, then `Save` |
| `runCoins` | 2, 3 | keep | Coins collected in this run. | `PlayerOptionsData.RunCoins` |
| `kills` | 3 | keep, read-only | Enemies defeated in this run. The Bestiary and unlocks count from it. | `PlayerOptionsData.RunEnemies` |
| `stageTime` | 3 | add | Elapsed time. Waves already passed are not replayed. | `GameManager.SurvivedSeconds` |
| `revivals`, `rerolls`, `skips`, `banishes` | 3 | keep | What is left in this run. | `PlayerModifierStats.{Revivals, ReRolls, Skips, Banish}` |
| `maxWeaponSlots`, `maxPassiveSlots` | 5 | add | Slots in this run, 1–20. | `CharacterController._maxWeaponCount`, `_maxAccessoryCount` |
| `might`, `area`, `projectileSpeed`, `duration`, `cooldown`, `moveSpeed`, `luck`, `growth`, `greed`, `curse`, `armor`, `recovery`, `amount` | 1, 2, 3 | change: one card per stat instead of Get/Set Stat | The stat under the game's own name. 100% is normal for the percentages. | `PlayerModifierStats.{Power, Area, Speed, Duration, Cooldown, MoveSpeed, Luck, Growth, Greed, Curse, Armor, Regen, Amount}` |
| `magnet` | 1, 3 | change | Pickup range as the pause screen shows it, applied at once. 30 is normal. Not covered: Jet Black, which reads the bonus sum `PlayerModifierStats.Magnet`. | `CharacterController._magnet`, `MagnetZone.Radius` (starts at 30 in `MagnetZone..ctor` `0x7c2647c`), then `CharacterController.UpdateMagnet` `0x82d1284`, which sizes the pickup circle from it in `MagnetZone.RefreshSize` `0x7c2637c`. The zone inherits `PhaserGameObject.body` (`PhaserPort.dll`); the virtual `BaseBody.setCircle` / `Body.setCircle` stores `_radius = Radius * 0.01f` and `_isCircle = true` (`0x5a0e468–0x5a0e594` / `0x5a0fd50–0x5a0fe5c`). The receipt checks the same actual body, circle state and `get_PhaserRadius` `0x5a0e838`, which returns `_radius / 0.01f`. |
| `charm`, `defang` | 5 | add | Extra enemies; chance for an enemy to spawn unable to deal damage. | `PlayerModifierStats.Charm` (Int32), `.Defang` (Single, 0–1) |

## Effects

Each effect replaces the first four instructions of the function named, after comparing them with the recorded ones. The comparison words are beside each hook in [VSHooks.h](../native/VSHooks.h). With the effect off, the lease gone or an online session open, the game's own code runs unchanged.

| Control | From | Decision | Player gets; not covered | Root evidence |
| --- | --- | --- | --- | --- |
| `damageMultiplier` | 1, 2, 3 | keep | Scales weapon damage to enemies. Not covered: enemies with their own damage code, listed below. | `EnemyController.DealDamage` `0x738c8a0` |
| `oneHitKill` | 2, 3 | keep | Any weapon hit that deals damage defeats the enemy. Same exceptions. | same |
| `xpMultiplier` | 2, 3 | keep | Scales XP gains, not losses. | `CharacterController.AddXp` `0x82ca7a0` |
| `coinMultiplier` | 3 | keep | Scales Coin gains. Prices stay. | `PlayerOptions.AddCoins` `0x7c388c8` |
| `enemySpeedMultiplier`, `freezeEnemies` | 2, 3 | merge three speed hotkeys; keep freeze | Scales enemy movement, or stops it. Attacks go on. | `GameManager.get_EnemySpeed` `0x749947c` |
| `stageTimerSpeed`, `freezeStageTimer` | 1, 3 | keep | Runs whole stage seconds more or less often, so every minute event still happens once; or stops them. | `GameManager.OnTickerCallback` `0x749d1f4` |
| `invincibility` | 2, 3 | keep | Hits do not land. Does not heal. Not covered: the White Hand. | `CharacterController.GetDamaged` `0x82cf028` and `TakeDamage` `0x82cf55c` |
| `keepHealth` | 1, 2, 3 | change | Hits land but take no HP. Not covered: Gekkojin, whose own `TakeDamage` does not call this one. | `CharacterController.TakeDamage` `0x82cf55c` |
| `infiniteGold` | 2, 3 | change, merge free shopping | Purchases and losses take no Coins. None are added, and the price must still be met. | `PlayerOptions.RemoveCoins` `0x7c38d60`, `0x7c38f84`, `0x7c3925c`; `RemoveCoinsFlat` `0x7c18150` |
| `noWeaponCooldown` | 3 | change | Weapons attack again after at most 50 ms. Not covered: weapons with their own interval, listed below. | `Weapon.PIntervalCore` `0x829bc40` |
| `keepRerolls`, `keepSkips`, `keepBanishes`, `keepRevivals` | 3 | change | Using one does not spend it. None are added at zero. | `EggFloat` `--` `0x79d10c8`, `EggDouble` `--` `0x79d09b8` and `-` `0x79d08e8`, only for the counters that a player's stats hold |
| `bestTreasure` | 1, 2 | keep | Chests open at the five-item level. Not covered: a new player's first chests, whose contents the game fixes elsewhere. | `Stage.RollTreasureLevel` `0x7c4f448` |
| `quickTreasureAnim` | 1, 2 | keep | The game's quick animation for every chest. | `GameManager.CanPlayQuickTreasureAnim` `0x74bf1fc` |
| `preventWhiteHand` | 5 | agreed (skips the scripted end) | The White Hand does not end the run. | `WhiteHandManager.OnUpdate` `0x7516954` |
| `gameSpeed` | 2, 3 | keep, merge | 10–500%. Pausing and the game's own speed-up still work. | `Time.get_timeScale` and `set_timeScale` call slots at `0xa0ce548`; no code is changed |

Not reached by `damageMultiplier` and `oneHitKill`, because these classes handle damage themselves: BigFuzz, the Gekkojin boss, DCluster, Drowner, Stalker, TreasuryStalker, Jeneviv, TheEnder, TP_GateBoss, RedBlue, SnekShielded, the Diamond family, StaticPot, DeathScytheBig, KitsuneTailTip and enemy bullets. Open: EnemyBMN_Baalthasar_Boss and EnemyMidasMedusas.

Not reached by `noWeaponCooldown`, because these classes compute their own interval: Cart, FB_BigFuzzyFist, FB_MetalClaw, FB_RapidFire, TP_Custos4, TP_Dominus3, TP_Dominus4, TP_Mace1, TP_Mace2, TP_SpiritTornado2, Sire and Sole Solution.

## Actions in a run

Each one calls the game's own method with the arguments the game uses for the same event. A method that returns is not proof: an action counts as done only when the object it made exists, or when the record below has moved. Otherwise it stays unconfirmed and is never replayed; pressing the button again is a new action. That is also the honest answer when there was nothing to act on, such as a Vacuum with no gems or an event wave that leaves the spawn list as it was.

| Action | Record that proves it |
| --- | --- |
| `triggerVacuum` | More gems fly to the player: `Pickup` homing flags in `GameManager`'s gem sets. |
| `clearEnemies` | Less total HP among `Stage`'s spawned enemies. |
| `triggerGoldFever`, event `GOLD_FEVER` | More time left in `GoldFeverController`. |
| `triggerGoldFinger` | Gold Finger is active and its time started again. |
| `openMerchant`, `openArcanaSelection`, `openSurvarotSelection` | One more screen waits in `GameManager`. |
| `spawnTreasureChest`, `spawnPickup`, events that drop something | The new object, or one more pickup or coin drop on the stage. |
| event `LIGHT_SOURCES` | More light sources: `DestructibleManager.AllActiveDestructibles`. |
| event waves | `Stage`'s spawn type or enemy list changed. |

| Control | From | Decision | Player gets; not covered | Root evidence |
| --- | --- | --- | --- | --- |
| `triggerLevelUp` | 3 | add | Fills the XP bar; the game opens its level-up screen. | `_xp` raised to `LevelUpFactory._currentXpFactor` |
| `triggerVacuum`, `clearEnemies` | 3, 5 | add | What a Vacuum and a Rosary do. | `GameManager.TurnOnVacuum`; `RosaryDamage(true, 1.8, ROSARY, false)` |
| `triggerGoldFever`, `triggerGoldFinger` | 5 | add | Starts each in this run. | `GameManager.TriggerGoldFever(10000)`; `GoldFingerManager.ActivateGoldFinger` |
| `openMerchant`, `openArcanaSelection`, `openSurvarotSelection` | 5 | add | Opens the game's own screen. | `GameManager.{QueueEnterShop, QueueOpenArcana, QueueOpenSurvarots}` |
| `spawnTreasureChest` | 3, 5 | add | A normal or evolution chest beside the player. | `Stage.SetTreasureLevelFromChance`, `GameManager.MakeTreasure` |
| `spawnPickup` | 5 | add | The chosen stage pickup beside the player. Not covered: Coins and gems, see [Left out](#left-out). | `GameManager.MakePickup` |
| `triggerRandomEvent` | 5 | add | One of 14 Random Events. | `StageEventManager.fn*`, one method for each event |
| `equipmentEditor`, `setEquipmentLevel`, `maxEquipmentLevel`, `removeEquipment` | 5 | add | Raises or removes held equipment. Levels cannot be lowered: the game applies each level's bonus once and has no way back. With two of one kind, only the first can be removed, because the game removes by kind. | `EquipmentManager.ActiveEquipment`, `Equipment.LevelUp`; `WeaponsFacade.RemoveWeapon`, `AccessoriesFacade.RemoveAccessory` |
| `acquireEquipment` | 5 | add | Any weapon, evolution or passive item, above the slot limit too. One already held is raised. | `WeaponsFacade.AddWeapon`, `AccessoriesFacade.AddAccessory`, then `LevelUp` |
| `grantArcana` | 3, 5 | add | Any of the 38 Arcanas and Darkanas. Refused when already active. | `ArcanaManager.ActiveArcanas.Add`, then `TriggerArcana` `0x74913ec`, as `GameStateArcanaSelectionMain.AddArcana` does |

## Progression (permanent)

Changes the profile the game has open, main game or current Adventure, and saves it. Unlocks use the game's own methods over the entries its loaded data contains, so DLC that is not installed is left out.

| Control | From | Decision | Player gets; not covered | Root evidence |
| --- | --- | --- | --- | --- |
| `powerUpEditor`, `setPowerUpRank`, `maxPowerUpRank`, `maxAllPowerUps` | 5 | add; maxing all agreed | Any rank the game has data for, above the unlocked rank too. Free of Coins. | `PlayerOptionsData.BoughtPowerups`, then `ReconcilePowerUpsWithData` `0x7c2fdb8` and `Save` |
| `goldenEggEditor`, `addGoldenEggs`, `clearCharacterEggs` | 2, 3 | keep, add clearing | Adds eggs with their bonuses, or removes a character's eggs with their bonuses. Refused when the game's number format cannot hold the exact new count. | `EggManager.LightEggForCharacter`; `CharacterEggCount`, `CharacterEggInfo`, `TotalEggCount` |
| `singleUnlockEditor`, `unlockSingle` | 5 | add | One character, stage, weapon, Arcana, secret or Collection entry. The Collection lists weapons, passive items, pickups and relics; the game's `DUMMY_*` placeholders are left out. | as below |
| `unlockAllCharacters` | 1 | agreed | Unlocks and buys every loaded character. | `PlayerOptions.UnlockCharacter`, `BuyCharacter` |
| `unlockAllStages` | 5 | agreed | Every loaded stage with its Hyper mode. | `UnlockStage`, `UnlockHyper` |
| `unlockAllWeapons` | 5 | agreed as part of the Collection; now its own row | Every loaded weapon and passive item. | `UnlockWeapon` |
| `unlockAllArcanas` | 5 | agreed | Every Arcana and Darkana (`ArcanaType` 0–43). | `UnlockArcana` `0x7c30ff4` |
| `unlockAllCollection` | 5 | agreed | Every weapon, passive item, pickup and relic as found. | `UnlockItem`; `CollectedWeapons`, which has no method of its own |
| `unlockAllSecrets` | 5 | agreed | Every secret. | `UnlockSecret` |

## Left out

| Control | From | Decision | Reason |
| --- | --- | --- | --- |
| Force Item On Level Up | 1, 3 | drop for now | No verified way in: `LevelUpFactory.GetLevelUpOptions` `0x74d4010` returns how many choices to offer, not the choices. `acquireEquipment` gives the item directly. |
| Force Duplicate Weapon / Accessory | 1 | drop for now | No verified way in: `LevelUpFactory.IsAvailableAsLevelUpOption` `0x74d9244` is used only by the weapon selection page, not by level-up choices. |
| Ignore walls | 5 | drop for now | `CharacterController.ShouldCollideWithWalls` `0x82d35e8` is asked only when the character is created, so a switch during a run does nothing. |
| Unlimited Arcanas | 5 | drop | `ArcanaManager.MaxArcanasPerRun` belongs to one run and many characters set it as they start. `grantArcana` is not bound by it. |
| Arcana chest | 5 | drop | `openArcanaSelection` opens the same screen. |
| Single Survarot cards | 5 | drop | They are a character's skill cards and unlock in sets. `TriggerArcana` throws for them. `openSurvarotSelection` stays. |
| Coin, Coin Bag and XP gem as a pickup | 5 | drop | `GameManager.MakePickup` only logs that these need another method. `runCoins`, `coins` and `xp` set the amounts. |
| Force Pause | 3 | drop | The game has its own pause. |
| Lifetime and Total Coins | 2, 3 | Save Editor only | Statistics, not spendable. |
| Online play, Steam achievements | 5 | drop | Out of scope. |

## Saves

Steam `userdata/<id>/1794680/remote/SaveData`, `SaveData2` and so on, edited only while the game is stopped. `checksum` is the SHA-256 of the file's text with the checksum empty; a file whose checksum does not match is refused. `BoughtPowerups` lists a name once for each rank. `EggData.<character>.total` is the egg count, apart from the bonus fields beside it. Coins, lifetime counts, Stars and eggs can be decimals in the file and are shown and written as they are. A number that is negative, above 2^53 − 1, or not whole where the game needs a whole one is not shown. The editor changes only the values the player edits; everything else keeps its exact bytes.
