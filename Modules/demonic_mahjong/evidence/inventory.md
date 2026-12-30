# Demonic Mahjong #2329: inventory lane
Approved on 2026-12-29. Reviewed the exact planned page at b41b42f. No item ID, actor type, native interface or production effect is asserted by this note.

| Slice | Player-visible witness for first real build |
| --- | --- |
| acquireSpirit/acquireRelic/acquireOffering | A real, eligible catalog entry appears in the current run once and its normal pickup effect occurs once. Retain existing items; owned catalog/physical inventory are distinct. |
| replace/remove Spirit/Relic/Offering (six actions) | When two same-name items exist, only the selected physical instance changes. Stale selection after a run or item change cannot change the replacement. Observe removal effects rather than silently treating native destruction as equivalent to an editor operation. |
| setSpiritLevel/Growth/Charge | Observe the selected Figurine's actual supported field and its effect; skip unrelated figurines when a field is absent. Qi Lin and the Song Tribute interact through Growth. Printed catalog bonus is not an instance reading. |
| spiritSlots/spiritStorageSlots/offeringSlots | Separate equipped capacity from storage; no accidental removal of occupied items or fabricated bound. |
| keepOfferings | Starting with a real Song Tribute and an eligible Growth Figurine, the normal use effect fires once, the item isn't consumed. Switching OFF restores normal use. A sale (including Auto-Play) should transfer the Tribute normally. Relic destruction is not Tribute consumption. |
| refreshShop | Reroll the current shop exactly once. Preserve its ordinary cost unless separately waived; do not affect another shop, pawnshop or altar. |
| chooseShopStock | The next eligible offer uses the selected catalog entry when the game normally generates stock. The selection itself triggers no additional refresh, charge, purchase or reward. |
| infiniteGold / freeMetaPurchases / Add Tokens | Distinguish run spend, separately earned coins, and profile currency consumption. Validate real token categories and meanings of Merit/Essence before implementing any bulk grant. A purchase still awards once; it is not a bulk unlock. |
| Optional reroll and conditional features | Identify whether the normal shop or altar owns a native reroll. Keep unproven actions recorded; do not represent examples as available. |

Evidence for nontrivial examples: developer's [November 25 notes](https://steamcommunity.com/games/3444020/announcements/detail/693153003656445976) document Song ↔ Growth, Grim Altar's selectable Figurine reduction, and the Emperor's New Clothes relic destruction/replacement interactions. Developer's [August 31 notes](https://steamcommunity.com/ogg/3444020/announcements/detail/668374957802128234) distinguish auto-use from auto-sale of Tributes. These are checks, not implementation symbols. Pawnshop persistence is a player-reported lead, not verified for this install.
