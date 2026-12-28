# Native debit owners (#2272)

Source audit: Hades II build 1.143476 / Steam depot 25481925, user-supplied
`hades2-catalog-evidence-1.143476-steam-25481925.tar.gz`, SHA-256
`621b4b7498b7ffd77e08c9b10ef58d743c9a0be1e1abe7c3f625598b21e284bb`.
No game script is packaged or changed. The resident uses local, explicit
accepted-action branches for the direct debit owners, not a table metatable
or a restoration loop.

| Native script / entry | Verified behavior |
| --- | --- |
| ResourceLogic.lua:78–106 | `SpendResource` checks affordability and nonzero cost, debits rounded resource, records per-run/lifetime spend, checks quests and calls presentation/callback. Gold branch omits only direct balance debit; source/args, accounting, and normal gains remain. The distinct BankGold principal transfer (PowersLogic.lua:1717–1721) stays native, so later return does not duplicate principal. |
| InteractLogic.lua:1311–1386 | Panel and door rerolls directly decrement the run balance. Accepted-action branches retain native cost history, input ownership, RNG (logical post-cost operand rather than retained display balance), checkpoint invalidation, callback and yielding presentation. Fixed-value locks are independent. |
| ManaLogic.lua:203–258, 279–303, 365–389 | `ManaDelta(0)` is an early return, not a valid replacement for a real negative spend: spend actions (including Hex charging), regeneration and Chaos reservation still run. Capacity clamps from `ReserveMana`, ordinary gains and native last-moment recovery are retained. |
| WeaponLogic.lua:1206–1218; PowersLogic.lua:3464–3476, 3968–3982; KeepsakeLogic.lua:491–539 | A staged perfect-charge refund and the ClearCast/keepsake refund callbacks repay the same cost. For an actually protected cost only, omit only the paid portion of the pending refund (retain native excess, such as StaffPowershot 20 versus cost 10) or omit same-cost ClearCast/keepsake repayment within the captured protected spend dispatcher; it survives disable during native callback yields. Native recovery before any debit and ordinary positive deltas still pass. |
| AmmoLogic.lua:13–32 | `UpdateWeaponAmmo` uses a delta and independently updates weapon eligibility and HUD. Existing zero-debit argument remains; no mount refill. |
| SpellLogic.lua:334–349, 1690–1743, 2680–2695 | Ordinary SpellFire and potion use own direct charge/use debits. Keep actual fire reactions, waiter/UI, potion healing and cleanup; do not start an imaginary cooldown or play unready UI while charge is retained. |
| SpellLogic.lua:1985–2040, 2284–2302; EffectLogic.lua:286, 400, 558; RoomLogic.lua:2874; EffectData.lua:40 | LaserHoldClear also handles polymorph/grab/encounter cleanup and its ordinary debit cannot be distinguished at that boundary. Laser remains dormant. Moon Beam has deferred EndMoonBeam weapon disable/cooldown tail (SpellLogic.lua:2696–2742), so it also remains dormant; both limitations are explicit in both languages. SpellMultiuseExpire is a native timeout of temporary leap charge, not an ordinary fire debit; leave it untouched. |

SHA-256: ResourceLogic `809bdf80b277179d45c420ec3873eebc36e7aca5f3e30d79ad4df01ddf8f82a0`;
InteractLogic `da50cb72bcf80855de627930a0745f21abca22c4744a5ffb53c21553f9e7b584`;
ManaLogic `4a8c46b75971085c1334957aafe6cc47a123007e29974870058a14944fd83d9a`;
SpellLogic `83892aca4255a8499fb153851fb729568f1554c9d29386ebc05a45afbc0289c3`;
AmmoLogic `83a0aac5c994afe9b338ee9fb5d876436996a7dcf63640a7f11ef2ff90a7482b`;
PowersLogic `285e31da5d73e83a4f2636c9b88ca242f408479fbfb67581d0630f41f73457e0`;
KeepsakeLogic `35137290593556b6a360861ca437f28ad363df59563300519b25c0e082b9790b`;
WeaponLogic `63921ed2c03e169b461b793a553524af1804385c54f783e9a4bfb6ebedfbe6f7`.

Fixed locks beside an infinite control: turning on Infinite Gold or Infinite
Rerolls clears the matching fixed lock and disables its button; turning it off
does not restore the old target. The Health and Magick locks can be on together
with Infinite Life and Infinite Magick. In either order the lock captures the
current value and an edit moves the target. The infinite effect blocks the cost
without refilling, the lock reapplies its target on the timer, and turning one
off leaves the other on.

Validation: the existing non-consuming currency, owner-availability, combat
stats, force-reroll and resident identity fixtures run under Lua 5.2.4.
These are source and synthetic resident evidence, not real-game E4.
