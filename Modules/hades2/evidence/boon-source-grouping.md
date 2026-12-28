# Boon source presentation

The exact-acquisition selector and mounted-effect picker use one language-neutral presentation group identity. It is independent of acquisition strategy, sort rank, and localized display text. Titles resolve from native localization IDs in both supported languages.

## Native source groups

| Source group | Native text ID | 中文 | English |
|---|---|---|---|
| Well of Charon | `WellShop_Title` | 卡戎之井 | Well of Charon |
| Arcana | `CardPlural` | 阿卡那牌 | Arcana |
| Keepsakes | `Keepsakes` | 信物 | Keepsakes |
| Familiars | `FamiliarPlural` | 魔宠 | Animal Familiars |
| Weapon aspects | `Aspect` | 形态 | Aspect |
| Biome states | `Biome` | 区域 | Region |
| Selene's Hexes | `SpellScreenMenu_Title` | 月之礼赠 | Gifts of the Moon |
| Path of Stars | `TalentScreenMenu_Title` | 繁星之路 | Path of Stars |
| Chaos | `UpgradeChoiceMenu_Chaos` | 卡俄斯的祝福 | Boons of Chaos |
| Daedalus Hammer | `WeaponUpgradeChoiceMenu_Title` | 狄德勒斯之锤 | Daedalus Hammer |
| Echo's previous-run choice | `EchoChoiceMenu_LastRun` | 上局祝福 | Boons from Last Night |

The labels above were checked against the supported 1.143476 / Steam 25481925 bilingual source archive. The HelpText file hashes match the archive's source manifest and the hashes recorded in `ui_terminology.json`.

- Native Well of Charon store traits and standalone effects with `ShopTrait` ownership share `WellShop_Title`. The mounted-only path uses the same inheritance proof; a remaining-use counter alone never establishes Well ownership.
- Arcana, Keepsakes, Familiars, Weapon Aspects, and Biome State entries group by their native system terms, not individual owner names or acquisition modes.
- Selene's Hex screen and Path of Stars remain separate native screens. Echo's previous-run choice and Daedalus Hammer retain their own native screen identities.
- NPC-owned rewards use the native NPC or reward-screen title.
- Unknown ownership falls back to the item's own bilingual native title. If neither source nor item has a native bilingual title, the backend omits the source-group projection and the UI keeps the item as its own row; it does not manufacture an "Other Effects" source heading.
- Acquisition IDs, capabilities, eligibility, and removal semantics are unchanged.

## Minimum rarity

The rarity control acts only on the native offer roll (`SetTraitsOnLoot`), so it affects naturally offered boons. Exact acquisition and `acquire_chaos_pair` never reach that roll and use the caller's `rarity` and `level`. The default minimum is Heroic. The stored `multiplier` field stays at its neutral value for older documents and cannot change native probabilities.
