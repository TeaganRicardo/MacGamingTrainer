# Official picker description coverage

This records the catalog-to-picker reconciliation for #1132. Source identity is the
supported Steam build in each module manifest. No raw game localization files are
bundled by this change. Hades generates selected bilingual records; Hades II
resolves the installed source alongside its existing display-name lookup.

## Hades I

Verified against the pinned English and Simplified Chinese HelpText/MiscText
source hashes for Steam build 10929685 (the supported build at implementation).

| Selector or record family | Description source and verified coverage |
| --- | --- |
| Exact acquisition, including Chaos and grouped/nested trait choices | 325 bilingual native trait records |
| Resource editor | Seven bilingual native resources |
| Mounted effect and Save Editor weapon/aspect choices | 68 further bilingual trait records, including all 24 selectable weapon aspects |
| Native encounter/reward/door and chamber generation options | 30 bilingual world description IDs; shared IDs are resolved once |
| No matching player-facing description | StackUpgrade, WeaponUpgrade, Well and Pool of Purging remain selectable; these Hades I leaves do not borrow unrelated flavor text or effects |

The catalog regeneration checks retain the previous IDs, names, ranks,
ordering and world runtime definitions. Optional descriptions never gate
a management action or supply a missing current-run state.

## Hades II

Audited the captured supported source (game 1.143476, Steam build 25481925;
snapshot 2026-09-30) without starting the game. The English and Simplified
Chinese text trees and source scripts were checked against the archive's
SHA-256 manifest. The exact source hashes used for the resource inventory are
recorded in [`resource_picker_coverage.json`](../../Modules/hades2/evidence/1.143476-25481925/resource_picker_coverage.json), kept with that build's evidence snapshot.

Verified both languages for all 25 native Arcana cards, 24 weapon aspects,
five primary familiar traits, and six chamber facilities with a matching
approved official text record (TraitText or HelpText, according to the
native content family). The inventory is reconciled against the four native
InventoryScreen.ItemCategories arrays (defined in the captured ResourceData.lua source): 97 distinct resource leaves across
Resources (32), Garden (27), Gifts (11), and Fish (27). 96/97 have official
descriptions in both languages; MysteryResource is the sole confirmed
no-description exception. No resource leaf has only one language available.
The full ID-by-ID inventory, exact source hashes, and fixed seed growth values
are recorded in `resource_picker_coverage.json`. Money is handled by the
dedicated currency control rather than the material selector, so it is outside
the 97 inventory leaves.

| Selector family | Leaf inventory in the supported source | English | Simplified Chinese | Exact identity rule |
| --- | --- | --- | --- | --- |
| Exact acquisition: boons, Chaos, Arcana, keepsakes, temporary and other reward choices | Runtime-dynamic RewardStoreData/catalog leaves; 25 Arcana cards are independently reconciled | Resolve each emitted leaf by its native trait/display ID; explicit fallback only when the English record is absent | Same source identity; explicit English fallback only when the Chinese record is absent | Trait/display ID; documented aliases for reward variants; Arcana uses its owning card ID |
| Mounted current-run effects | Runtime-dynamic CurrentRunTraits leaves | Resolve each emitted mounted trait; absent official text remains absent | Same trait identity and fallback rule | Exact mounted trait ID; Arcana owner ID and familiar-derived effect mapping where the native owner supplies the actual card/pet description |
| Nested current-exit reward choices | Runtime-dynamic reward leaves per exit | Same reward catalog lookup | Same reward catalog lookup | Exact reward leaf ID; room-route and character labels do not inherit reward text |
| Chamber-facility selector | 6 strategies: Well, Shrine, Purging Pool, Trove, Sigil and Monument | 6 official descriptions | 6 official descriptions | Exact native placement-strategy HelpText IDs |
| Materials, resources, plants/seeds, gifts and fish | 97 leaves: Resources 32, Garden 27, Gifts 11, Fish 27 | 96 descriptions; MysteryResource has no official description | 96 descriptions; MysteryResource has no official description | ResourceData displayId/stable ID; full per-ID list and source hashes in `resource_picker_coverage.json` |
| Save Editor weapon-aspect selection | 24 aspects | 24 official descriptions | 24 official descriptions | Exact aspect ID |
| Save Editor familiar selection | 5 familiars | 5 primary familiar descriptions | 5 primary familiar descriptions | Exact primary familiar trait ID; no NPC introduction substituted |
| Non-content rows | Category headers, rarity, search/filter options, save paths, profiles, placeholders, route categories and application settings | Excluded by design | Excluded by design | No content identity; no tooltip invented |

The installed index applies one source identity across both locales for each
choice. A missing locale can use an explicitly marked official-language
fallback; missing content stays usable without a tooltip. Resource references
to $ResourceData.*.Name resolve through installed native display names;
$GardenData.Seeds.*.GrowTimeMax resolves from the same build's GardenData.lua.
GardenTimeTick consumes these as native TimeTicks, so the Clock glyph is
preserved as a clock symbol and is never mislabeled as seconds. Unknown or
unavailable contextual values remain explicitly marked with a localized
explanation.

The source-backed selector inventory includes 101 curated Hades II reward
definitions, 10 Olympian sources, 10 special-source families and 38 distinct
RewardStoreData Name IDs; the runtime's additional reward discovery rule is
recorded alongside those exact IDs. Mounted current-run effects are dynamic
active TraitData identities (37 source files in the captured build), and
nested current-exit choices reuse the exact reward-leaf ID. The complete
static inventories and dynamic identity rules are in
`resource_picker_coverage.json`. The remaining fixed selectors are six
chamber-facility strategies, 97 inventory/resource leaves, 24 weapon-aspect
choices and five familiar selections in Save Editor. Room-route kinds and character/shop
occurrence targets are route/owner labels, not individual effect leaves.
Category headers, rarity settings, filters, search options, save paths,
profiles, placeholders and application settings are trainer-owned controls
and are excluded. Route and character labels never inherit a reward or NPC
description by association. The coverage JSON also records all 24 weapon
aspect IDs, five familiar primary-trait IDs, six facility IDs, the 25 Arcana
mounted-trait identities, and the per-language resolution rules for the
runtime-dynamic selectors. Fixture tests cover stable identity, inheritance,
both languages, resource names, static GardenData values, native aliases,
unknown terms and cache invalidation; no live game or real save was used.

## Menu presentation and performance

The app keeps the native menu, uses AppKit's hit-test for the active menu
(including disabled or nested leaves), and starts a single 200 ms dwell. No file
reads, game calls or translation run while hovering. The passive, non-activating
hint clears on departure or dismissal. The panel uses the same text layout for
measurement and drawing, and strips trailing whitespace without collapsing
paragraphs. Core tests check dwell cancellation, native hover-description content,
selection neutrality and layout measurement. The macOS Core UI fixture uses the shared TrainerNestedPopupButton and
compares a 512-row baseline popup with the same popup carrying per-leaf
descriptions. It opens both through the real NSPopUpButton tracking path,
exercises disabled leaves, measures menu-ready time and p95 hit-test latency,
then navigates with native arrow-key events while tracking to verify that the
visible row window advances without selecting a leaf. The description-bearing
case also runs the shared 200 ms hover tracker. Hit-test p95 must remain below
the 16.7 ms 60 Hz frame budget.

Recorded on the macos-26 CI runner, commit 81b522dbb32acd316a43ec31728ad14b755f96db
([run 47513403356](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/47513403356)):
the 512-row baseline popup opened in 95 ms and the description-bearing popup in
37 ms. Hit-test p95 was 0.055875 ms baseline and 0.055917 ms with descriptions
(a 0.000042 ms difference). Native keyboard navigation advanced the first
visible row from 0 to 22, and the test confirmed that browsing invoked no leaf
selection. This is a single sequential sample; the lower second open time is
consistent with warm-up and is not treated as an improvement. Both hit-test
measurements are about 0.34% of a 16.7 ms frame budget.

On macOS 27.0.1 a synthetic menu displayed separate hints on the closed control,
enabled and disabled leaves, and a multiline nested leaf without choosing any
item. The two-language installed Hades II text index loaded in about 1.4 s
cold using the existing names-loading path. When the index is warm, a call
checks installed-source metadata and returns already-rendered text; menu
tracking never accesses that index or any files. The large-menu benchmark is
part of the macOS Core UI test rather than a manually asserted observation.
