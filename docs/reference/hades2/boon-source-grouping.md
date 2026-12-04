# Boon source presentation

The source selector and the mounted-effect picker use a presentation group identity independent of acquisition strategy, sort rank, and language. A group's title is resolved from the same native localization identity in both languages when verified.

- Olympian and NPC rewards use their native source identity.
- Well of Charon uses `WellShop_Title` for both native shop traits and standalone entries whose explicit source is WellShop. The resident's mounted temporary family already requires native ShopTrait inheritance, so a mounted-only snapshot has the same grouping. A duration/counter alone is not evidence of shop ownership.
- Selene's gifts and Path of Stars, Echo's previous-run choice, Chaos and Hammer retain distinct native screen identities where appropriate.
- Arcana, Keepsakes, Familiar, Weapon Aspect and Biome State are system groups. Their existing Trainer-owned family labels are fallback presentation vocabulary, not verified native screen titles.
- Unknown effects retain an explicit family fallback; internal IDs are never displayed as source names.
- Acquisition IDs, capabilities and eligibility are unchanged.

## Remaining evidence check

The full current-build Text/ and Scripts/ originals were unavailable during this change (RDC Mac offline; Drive contains the reference manifests rather than the native text bytes). The supported-build terminology reference verifies Well of Charon and the documented native choice/character names. Before declaring the entire source taxonomy native-verified, inspect the installed game's bilingual screen titles for the system groups, standalone effects, and mounted rows whose source metadata is missing; check the actual catalog in both UI languages. Do not infer source identity from a temporary lifetime or a substring of a trait name. Hades I's existing world catalog proves `Store_Title`, and the generated trait catalog proves the common Heart of Stone name and native Duo flag.
