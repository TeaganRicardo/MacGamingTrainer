# Hades I Common and Boons & Effects capabilities

This is the source-backed coverage map shipped under [#571](https://github.com/TeaganRicardo/MacGamingTrainer/issues/571). Compatibility is owned by `Modules/hades/module.json`; the extracted native script and official bilingual text hashes are recorded in `catalog.json.sourceEvidence`. The supported native owners below are relative to the game's `Content/Scripts/` directory. They were inspected read-only; extraction loads data chunks rather than the game.

Resources, NPC rewards, exits and rooms have a separate [capability map](rooms_resources.md). [Management parity](../management-parity.md) covers profiles, diagnostics and the Save Editor.

## Common

Hero-owned controls follow the playable Hero, not its `IsDead` marker. `DeathLoop.lua` `HandleDeath` sets `CurrentRun.Hero.IsDead`, and the Hero keeps it through the House and Courtyard; `RoomManager.lua` sets it again on every DeathArea load. `DeathAreaRoomTransition` publishes `CurrentDeathAreaRoom` in the same call whose `SetupHeroObject` binds the playable unit, and `StartOver` clears it before `StartNewRun`. These controls therefore apply and report active in the House and Courtyard, and stay waiting while a Hero dies in a run. `Modules/hades/tests/test_hades_house_hero_ownership.py` covers that journey.

| Visible control | Implementation and native owner | Coverage |
| --- | --- | --- |
| Life, maximum life, Heal Fully | Absolute current life and native `Heal`; maximum life uses processed `RoomRewardEmptyMaxHealthTrait`, `GetMaxHealthUpgradeIncrement` and `ValidateMaxHealth`, preserving native multipliers. `TraitScripts.lua`, `Powers.lua`, `UIScripts.lua`. | Existing paths retained. Maximum life is an intentional run-state mutation. |
| Invincibility | Pair the named `SetPlayerInvulnerable` damage flag (`Combat.lua`) with the Hero’s `ImmuneToForce` Thing property (`TraitData.lua`, `Powers.lua`, `ShoutScripts.lua`). | Reapply both after `SetupHeroObject`. Disable preserves native flags and the game’s latest force immunity. |
| Keep Life | Copy the local hero’s `Damage` arguments and constrain its pre-death health floor to pre-hit life (explicit numeric locks remain separate). `Combat.lua:723–806`. | Activation no longer heals; native damage records and ordinary healing remain. |
| Charon's Obol; No Obol Consumption | On the protected local purchase path, skip only the balance debit; record the actual cost in run history, source ledger and lifetime spend, and run native spend presentation/HUD. `RoomManager.lua:3261–3274`. | Normal eligibility, costs, history, gains and native resets remain. |
| Rerolls; No Reroll Consumption | The three native boon, panel and target reroll admissions retain eligibility, logical post-cost RNG synchronization, panel escalation, presentation, checkpoint invalidation and callbacks without subtracting the protected balance. `UpgradeChoice.lua:575`, `Interactables.lua:1301–1356`. | Protected panel yields preserve raw native state, concurrent gains and input cleanup. |
| Enable Native Rerolls | A query-local `IsMetaUpgradeSelected` override only inside native boon, store, purge and exit construction. Native blocked offers, cost requirements and exit eligibility still run. `UpgradeChoice.lua:83`, `StoreScripts.lua:561`, `SellTraitScripts.lua:111`, `RoomManager.lua:4973`. | Implemented both Fated Persuasion and Fated Authority UI families without changing Mirror selections/ranks. New menus/exits pick up the setting. Disable removes forced door permissions and rejects a stale forced panel button. |
| God Gauge; Keep God Gauge | Direct edits continue through native `BuildSuperMeter`; the owned Aid tick skips only the debit when enabled, preserving counters, wait tag, warning schedule and downstream native cleanup. The post-encounter loop exits when protection is enabled, also mid-drain. `ShoutScripts.lua:223–300`. | Activation and ordinary gains do not fabricate gauge. Both toggle directions during Aid, interrupted room threads, native duration, and explicit resets are separately tested at fixture level. |
| Infinite Ammo | `GunWeapon` uses the native `MaxAmmo = -1` property from `GunInfiniteAmmoTrait` (`TraitData.lua:30673–30710`); verify property readback and restore the original value on disable. | Bloodstones are separate: see Infinite Cast. Native Gun consumption and weapon-variant behavior still require supported-build real-game validation. |
| Infinite Cast | The engine spends a Bloodstone, then `OnWeaponFired{ "RangedWeapon" }` (`Combat.lua:70`) calls `RangedLastAmmoPresentation` exactly when none is left. There the trainer adds one with `RunWeaponMethod` `AddAmmo`, the call `LoadAmmo` uses to refund a Cast (`Powers.lua:1249`) and Stygian Soul uses to return one (`Powers.lua:1187`). | Firing, lodging, drops, pickups and their boon effects stay native. `CheckAmmoDrop` withholds only drops that would exceed the capacity, so free Casts leave nothing that cannot be collected (#230). With Stygian Soul a reload that is no longer needed (`IsWeaponAmmoFull`) adds nothing. Both hold for the rest of the map after the switch goes off. Bloodstones loaded by the Aspects of Hera and Beowulf return when they are fired, so none is added while any is loaded. An empty Cast gets one when the switch goes on. `test_hades_infinite_cast.py`; not yet observed in the real game. |
| Damage; incoming damage | Trainer-owned outgoing and incoming `GlobalMultiplier` modifiers, multiplicative alongside native modifiers. `Combat.lua` damage calculation and `TraitScripts.lua` modifier owners. | Outgoing retained; incoming implemented. Neutral 1 removes only the Trainer modifier. |
| Movement; attack speed; additional dashes | Reversible native property changes, Hermes speed property definitions, `WeaponSets.HeroRushWeapons`; scripted movement leases preserve native entrances/flashbacks. | Existing paths retained, including the delivered native movement ownership work. |
| Bonus Dodge Chance; Dash Interval | `TraitData.lua`'s `DodgeChanceTrait` uses a live, additive `DodgeChance` property. `Game/Weapons/PlayerWeapons.sjson` gives `RushWeapon` a separate `ClipRegenInterval`. | The bonus is percentage points, not a promised final probability. The interval scales the equipped RushWeapon's native recharge (not dash count, range or duration). Neutral intent restores the native properties. |
| Dash Speed | `RushWeapon` blinks its distance in `BlinkDuration` (0.21 s in `PlayerWeapons.sjson`); `RapidRushTrait` multiplies the same property. | A factor divides `BlinkDuration`, so the Dash covers the same distance in less time. Recharge, dash count and movement speed are separate controls. |
| Charge Speed | `ChargeTime` of the moves that fire on release in `PlayerWeapons.sjson`: the bow's Attack and Dash-Strike, Bull Rush, Spin Attack and the Hammer moves that add a charge to a Special. `DoSpearCharge` times the later two Spin Attack stages with `NotifyOnWeaponCharge`. | A factor divides the named charge times, and the Hero's own Spin Attack waits by the same amount. Wind-ups of moves that are not charged stay with Attack Speed. Weapons without a charged move report the setting as waiting. |
| Bonus Critical Chance | Artemis Pressure Points in `TraitData.CritBonusTrait` adds native Hero `CritAddition` (`TraitData.lua:7161–7204`). | Additive percentage points, not a final roll override: projectile-specific crit, vulnerability and native forced-crit rules remain in force. |
| Enemy projectile speed and enemy health | The native Athena/Dionysus `SlowProjectileTrait` composes a unit `ProjectileSpeedMultiplier` (`TraitData.lua:34724+`); `RoomManager.lua:3990+` sets MaxHealth/current Health, then registers the enemy in ActiveEnemies. | Apply to current and newly registered combat enemies, including their subsequently launched projectiles. Keep the current health fraction and leave armor and hit shields unchanged. Do not rescale allied units, cloned decoys, or modifier-exempt objects; dropping a control restores only its contribution. |
| Attack Area; Special Area | `PlayerProjectiles.sjson` gives Shield swings and all three Spear spin stages a real `DamageRadius`; `TraitData.SpearSpinDamageRadius` multiplies all three. Special routes include Sword Nova (`SwordParry`, as in `SwordSecondaryAreaDamageTrait`), Rail grenade and Lucifer orb blast/pulse, Shield explosive throw variants, and the Fist landing blast with `FistSpecialLandTrait`. | Change named damage projectiles only, once per explicit route. Polygon strikes, normal arrows and throws, movement, defense radius and grenade self-damage are not resized. VFX asset scaling is not part of the control. |
| Cast Area | `DamageRadius` of the equipped Cast in `PlayerProjectiles.sjson`: Ares, Dionysus, Poseidon, Athena, and the Beowulf Casts, including the separate `ZeusShieldLoadAmmoStrike`. | Scale the caster's blast, rift or cloud radius once per named projectile. Bolts without a damage radius have nothing to resize. Aphrodite's Crush Shot is a cone that follows its travel `Range`, so it stays native, as does Athena's Cast with `ReboundingAthenaCastTrait`. |
| Cast Duration | `AresProjectile`, `DionysusField` and `DemeterProjectile` in `PlayerProjectiles.sjson`; `TraitData.lua` keeps `Fuse` (tick interval) separate from `TotalFuse` (lifetime). | Scale the caster's supported rift, cloud or beam lifetime after native boon changes. Ordinary Bloodstone, instant loaded Demeter and unsupported Cast variants are left native. |
| Game Speed | Engine-global `sgg::App::TimeScale` + `AUTO_RESET_TIME_SCALE` controller (with `UseFixedStep` routing at `0×` and `> 5×`) through Hades' durable `gameSpeed` preference; composes with native `World::SimulationSpeed` (`SimSpeedChanges`), with desired/actual/active projection and reset/recovery. | Root-path replacement under #739 / #723; actual gameplay-wide timing remains a pending user acceptance item. |

The numeric multipliers are 0.1–100; additional dashes are 0–20. Values cards follow the Hades II order. The Hades II cards with no Hades I owner are left out: Magick, Magick regeneration, Magick cost, Primed Magick, Armor, Sprint speed, Hex charge (God Gauge is the counterpart) and Grasp. There is no invented stat behind these controls.

## Boons and effects

| Visible journey | Implementation and native owner | Coverage |
| --- | --- | --- |
| Source-grouped exact acquisition | `LootData` Olympian/Hermes pools, linked upgrades (duos/legendaries), weapon upgrades, Trial permanent traits and `GiftOrdering`; processed traits through `GetProcessedTraitData` / `AddTraitToHero`. Hammer weapon legality and occupied slots remain checked. | Existing acquisition, official bilingual search, Heroic default and exact native rarity/level options retained. |
| Temporary and NPC effects | Native `StoreData` trait entries / trait lists, `BouldyBlessing` inheritance and `NPCData.lua:909–943` Patroclus choices drive extraction. Patroclus acquisitions use `PatroclusBuff`'s synchronous `AddTraitToHero({ TraitData = TraitData[name] })` owner (`Interactables.lua:638–646`), retaining raw native charge/property initialization. | Includes `TemporaryDoorHealTrait_Patroclus` (5 rooms), `TemporaryImprovedWeaponTrait_Patroclus` (10 encounters) and `UpgradedTemporaryLastStandHealTrait` (15 encounters), with official bilingual identity and source search. Trainer acquisition invokes the synchronous body directly, omitting the NPC presentation's pre-mutation wait. Item actions that are not traits are in the [rooms and resources map](rooms_resources.md). |
| Future offer rarity | Existing `SetTraitsOnLoot` owner now applies the selected Common/Rare/Epic/Heroic minimum to newly generated/rerolled Olympian and Hermes offers, restores original odds after synchronous success/error, and preserves higher native/eligible Legendary rolls, native trait availability and `ForceCommon`. | Direct acquisition rarity and future native offers remain separate controls. Common preserves native rarity; Chaos generation and Hammers retain their native rarity rules. |
| Acquire Chaos curse and blessing | Choose a native Trial curse, a native permanent blessing, blessing rarity and encounter duration. Build the same processed `OnExpire.TraitData`, pair names and composite title as `UpgradeChoice.lua`. | Implemented pair acquisition plus existing direct blessing acquisition. A raw curse is excluded from ordinary acquisition. |
| Chaos activation, cancellation and duration | Selected instance token; `RemoveTraitData` with intact `OnExpire` activates its pending blessing. Cancel clears that selected curse's `OnExpire` before native removal. `TraitScripts.lua:1180,1250`. | Implemented immediate activation, cancellation without blessing and remaining encounter editing. A stale selected token fails before mutation. |
| Current boon level / rarity / removal | Native `AreTraitsIdentical` groups and stable physical-member tokens; `RemoveWeaponTrait` only when the entire name belongs to that selected ordinary group, retaining native weapon rebuild. Processed reapplication preserves native duration/charge metadata. | Existing ordinary/Hermes/Chaos-blessing/Hammer/duo/legendary journeys retained. Same-name separately owned temporary groups use selected `RemoveTraitData`, preserving siblings. |
| Remaining uses, expiration and cooldown | Expose native `RemainingUses` and `Uses`. Edit one selected physical effect, update its native text, expire consumed temporary traits, or finish cooldown through `IncrementTraitCooldown` (including `ReactivateFunction`). `TraitScripts.lua:1288–1360`, `AssistScripts.lua`. | Implemented. Zero `Uses` disables an effect without deleting it. Zero Companion charges retains the equipped Companion. Zero expiring temporary uses follows native expiry. |
| Keepsake / Companion acquire, rank, replace and remove | `EquipKeepsake` / `EquipAssist` and `EquipLastAwardTrait` own equip/teardown. Same-Keepsake rank changes follow `AdvanceKeepsake` (`KeepsakeScripts.lua:135–179`): restore earned dodge with native DodgeChance/Speed reapplication, earned damage, consumed `Uses` and `CurrentRoom`, then refresh native counts/life pips. Same-Companion changes retain consumed charges and apply the native one-charge-per-added-rank difference (`AwardMenuScripts.lua:850–858`), clamping a rank decrease at zero. Removal uses native unequip and clears only the matching remembered selection. | Rank selection deliberately changes lasting `KeepsakeChambers` / `AssistUnlocks`; unequipping retains that progress. Replacing a different item starts its native defaults. Story-requirement ranks require their native progression and are not fabricated. |
| Apply an Aspect for this run | `WeaponUpgradeData.lua` lists the four Aspects of each weapon (`GetWeaponUpgradeTrait`, `WeaponUpgradeScripts.lua:770`). The run's Aspect is the one in `Hero.Traits`; `RemoveTraitData` and `AddTraitToHero` replace it, and the weapons it touches are equipped afresh as `SelectWeaponUpgrade` does (`WeaponUpgradeScripts.lua:582`). | All 24 Aspects at all five ranks, for the equipped weapon, in a run room. See [Apply an Aspect for this run](#apply-an-aspect-for-this-run). |

Native limitations remain visible on the current effect row. A mixed-rarity group, or separately owned same-name groups whose damage/slot/weapon overrides are keyed only by name, cannot be rewritten without crossing another owner: `RemoveTraitData` itself removes these modifiers by name. Those specific edit/removal actions stay unavailable. A setup function, weapon enchantment or pending expiry is managed through its supported lifecycle actions; generic level/rarity rewriting is unavailable when it would discard that lifecycle. Unknown native effects can be displayed using the terminology registry but cannot be acquired or rewritten merely because they have a localized name.

Hades II's Selene/Hex, Arcana, Arachne, Echo and Familiar mechanics have no matching Hades I native pools/owners in the inspected `LootData`, `TraitData`, `GiftData`, `StoreData` and `NPCData`. They are inapplicable. Their Hades I counterparts are represented by God Gauge/Aid, Mirror-derived game rules, native NPC rewards, Keepsakes and Companions rather than copied labels.

## State, recovery and evidence

Durable desired combat settings live in Hades preferences and are replayable at reconnect/hero setup. `activeFeatures` separately reports a live hero and native applicability; movement and Aid can be temporarily unavailable while desired intent remains enabled. Live life, meter, resources, selected trait tokens, uses and cooldown are observed from the current native owner. Native one-shots use captured hero ownership and the existing unknown-outcome non-replay transport contract. Profiles must replay only durable settings, never acquisitions, expiration, charge changes or rank mutations.

Trainer flags/modifiers and forced door permissions are stripped during native `Save` and restored after its synchronous success or error. Forced exit leases include current run, room and actual target-room identity, so changing a door target cannot restore an obsolete permission. Saved gameplay effects and deliberate progression edits remain native game state. Resident revision 4 requires restarting a game that still hosts an older revision. Persisted schema 1 migrates only the three exact shipped historical preference key sets, adding neutral defaults for new settings.

Owning contracts are in `Modules/hades/tests/test_hades_combat_parity.py`, `test_hades_effect_corrections.py`, `test_hades_runtime.py`, `test_hades_worker_catalog.py`, `test_hades_module_contracts.py` and `test_hades_direct_session.py`. The correction contract covers earned Feather/Butterfly bonuses, consumed force-boon uses, room state, repeated rank changes with mounted movement, Companion consumed charges and exact Patroclus acquisition/initial counts/removal. Catalog extraction loads only NPCData's `PresetEventArgs` data chunk before actor initialization.

Executed automation evidence belongs to each exact-source PR. Native gameplay, rendered UI, timing and save/load acceptance belong to the owner (see `AGENTS.md`); source inspection and fixture coverage do not establish those outcomes.

## Run-only toggles in the House and Courtyard

`moneyNoDecrease`, `rerollsNoDecrease`, `forceRerolls`, `boonRarityEnabled` and `moneyMultiplierEnabled` act on a run room's loot, shops, money and rerolls. Their hooks act only while `activeRunRoom()` returns a room, so in the House and the Courtyard status reports them dormant, not active (hard rule 6), and they resume in the next run. Hero-owned controls follow the playable Hero there, and `resourceMultiplierEnabled` stays active because it multiplies `GameState.Resources`.

### Fishing and Tight Deadline

- Auto Fishing waits for the player's cast. In `FishingScripts.lua:1–58`, the
  native input listener starts before the fake dunks; only the real bite sets
  `FishingState` to `Perfect`. The Trainer wakes the existing listener at that
  point, without queuing input. `Main.lua:611–636` invokes the timer callback
  before resuming any timed threads; that boundary leaves the Perfect state
  visible even after a frame stalls past the end of the native window. The native ending still chooses
  the catch and records it (`RoomPresentation.lua:6060`). Manual input, a
  cancelled cast or leaving the original room stops the helper. Fishing point
  generation is independent.
- Tight Deadline is a value, as Vow of Time is in Hades II: the card shows and
  edits `CurrentRun.BiomeTime`, and its lock freezes it. There is a reading only
  in a run room with `CurrentRun.ActiveBiomeTimer` (`RunManager.lua:281–282`).
  Without the Pact condition the card says why instead of showing zero.
- The lock uses the native `IsBiomeTimerPaused` condition shared by the
  countdown and its penalty loop (`RunManager.lua:5614–5622`,
  `MetaUpgrades.lua:2001–2034`). It does not pause gameplay time, change the
  Pact or replace the added time at a region transition.
- The native countdown continues below zero while the penalty runs. An expired
  countdown can be refilled, but the lock holds only a positive one: a saved
  lock waits at or below zero and with no countdown, and can always be released.
  A frozen countdown cannot be set to zero.
- The lock keeps the saved key `freezeTightDeadline` from its time as a switch
  (schema 7), so older settings and profiles carry over. Its shortcut is retired.
  Schema 12 adds Charge Speed, Cast Area and Dash Speed at 100 % and unlocked,
  and Infinite Cast switched off.
- `test_hades_fishing_deadline.py` exercises both controls offline, and
  `hades_hero_values_case.py` the edits through the worker.

### Apply an Aspect for this run

The counterpart of Hades II's "Apply Equipment for This Run". Exact Boons lists
the Aspects under their weapons, and the button replaces Acquire for them.

- **Only the run changes.** `GameState.WeaponUnlocks` (unlocked ranks),
  `LastWeaponUpgradeData` (what the next run equips) and
  `LastInteractedWeaponUpgrade` are not written. `AddTraitToHero` counts
  `GameState.TraitsTaken`, which the quest `WeaponAspects` reads
  (`QuestData.lua:1119`), so that count is put back.
- **What the switch rebuilds.** `RemoveTraitData` cannot reverse absolute
  property changes, so the weapons that the old and new Aspect touch are
  unequipped and equipped, and `ApplyMetaUpgrades`, `ApplyTraitUpgrade` and
  `ApplyMetaModifierHeroUpgrades` run again for those weapons only, in the order
  of `SetupHeroObject` (`RoomManager.lua:2239`). Unit and Lua properties are
  already in place and are not applied twice. The new Aspect takes the place of
  the old one in `Hero.Traits`, because that order decides which absolute change
  wins in the next room. A charge in progress ends first, `SetupFunction` runs
  for the new Aspect and for `PermanentSwitchWeapon` (`UpgradeManager.lua:622`,
  the World Splitter Hammer), and the dash that a charging Bull Rush disables
  (`Combat.lua:2206`) is enabled again.
- **The Cast.** Changing to or from an Aspect that replaces the Cast (Hera,
  Beowulf) refills it and removes Bloodstones on the ground. Bloodstones still
  lodged in foes then count as surplus for the rest of the map, as with Infinite
  Cast, so the Cast never holds more than its capacity.
- **Warnings, not refusals.** Boons and Daedalus Hammer upgrades stay. The game
  never offers some of them with some Aspects (`RequiredTrait`,
  `RequiredOneOfTraits`, `RequiredFalseTrait`, `RequiredFalseTraits`, recorded as
  `unsuitedTraits` in `catalog.json`). An Aspect that does not suit what the Hero
  holds is marked, and can still be applied. Refused are only a place without a
  run room and an Aspect of a weapon that is not equipped. Unlike Hades II, the
  switch is also allowed in combat.
- **One combination the game itself cannot load.** With the Aspect of Gilgamesh,
  Kinetic Launcher and any Special boon, the three wait for each other in
  `ApplyTraitUpgrade`, so the game leaves all three without their property
  changes at every room load. It never offers that Hammer with that Aspect. The
  Aspect is marked while Kinetic Launcher is held. After leaving that
  combination, some boon values return only in the next room.
- **Side effects that follow from the run having the Aspect.** Run history shows
  it, and clearing the run with a hidden Aspect meets `AchClearRun4thAspect`
  (`AchievementData.lua:60`).
- **Left out: another weapon.** `EquipPlayerWeapon` (`Combat.lua:3726`) writes
  the permanent `WeaponsUnlocked` and `WeaponsTouched`, reapplies only some
  Mirror upgrades and no boons, and the Hammer upgrades of the old weapon would
  stay. Hades II has no such action either.
- **Left out: Mirror of Night talents.** Ranks are read from
  `CurrentRun.MetaUpgradeCache`, which `BuildMetaupgradeCache`
  (`RunManager.lua:2301`) fills when the run starts, and the chosen side from the
  permanent `GameState.MetaUpgradesSelected`. No script changes a talent during
  a run, so nothing in the scripts proves that one would take effect.

`test_hades_run_aspect.py` compares each switch with a room load on the same
traits, and proves that 13 plausible wrong versions fail. `test_hades_resident_scene.py`
checks which replies prove the change. Offline, 4,608 random switches on the
game's own scripts with a stand-in engine ended in the state of a fresh room
load, apart from the Gilgamesh combination above.

Not tried in the real game: switching in combat or in the middle of an attack,
whether the engine resets a weapon completely when it is equipped again, the
weapon model in hand until the next move, a thrown spear or shield, and the
loading of the new attack animations.

### #2272 debit-path source witness

The native-script checks used the historical [Hades script mirror commit 723373cd](https://github.com/zhang-wen-guang/Hades/tree/723373cd58c8cb3b85a0061b82822367fab970a8). The copies of `Combat.lua`, `RoomManager.lua`, `UpgradeChoice.lua`, `Interactables.lua`, `ShoutScripts.lua`, `TraitData.lua`, and `UIScripts.lua` were byte-for-byte SHA-256 matched against this build’s `catalog.json.sourceEvidence`, rather than assuming a newer mirror head or a modded file was original. `ShoutScripts.lua:242` and `RoomManager.lua:5051` prove that Aid waits can be canceled on room exit; no temporary native-table metatable is installed. Source review and Lua 5.2 fixture execution do not establish supported-build real-game acceptance.
