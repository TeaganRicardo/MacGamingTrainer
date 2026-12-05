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

Audited the installed supported source (Steam build 25481925) without
starting the game. Verified both languages for all 25 native Arcana cards,
24 weapon aspects, five primary familiar traits, and six chamber facilities
with a matching HelpText record.

| Selector or record family | Description identity and exceptions |
| --- | --- |
| Exact acquisition, including Chaos, Arcana, keepsakes, temporary and other grouped rewards | Stable catalog trait/display ID; named native aliases only; Arcana resolves the owning card and lists the title alone |
| Mounted effects | Native trait identity; Arcana resolves the owning card; familiar-derived effects retain the existing differentiation |
| Olympian, pickup and special reward selectors; nested current-exit rewards | Same native reward catalog identity when the leaf represents a reward; no description for a route or character label by association alone |
| Chamber facilities | Exact native strategy IDs for Well, Shrine, Purging Pool, Trove, Sigil and Monument; no matching gift-effect record |
| Save Editor weapon aspects and familiars | Exact aspect ID or the familiar's primary native trait; no character introduction substituted for a familiar effect |
| Non-content rows | No description for category headers, rarity, search/filter options, save paths, profiles, placeholders or application settings |

The installed index applies one source identity across both locales for each
choice. A missing locale can use an explicitly marked official-language
fallback; missing content stays usable without a tooltip. Unknown contextual
values use an ellipsis with a separate localized explanation. The live
reward/mounted catalogs are context-dependent; the implementation covers their
applicable leaf adapters, not a claim that every possible live game state was
exercised. Fixture tests cover stable identity, inheritance, two languages,
native aliases, unknown terms, and cache invalidation; no game or real save
was used.

## Menu presentation and performance

The app keeps the native menu, uses AppKit's hit-test for the active menu
(including disabled or nested leaves), and starts a single 200 ms dwell. No file
reads, game calls or translation run while hovering. The passive, non-activating
hint clears on departure or dismissal. The panel uses the same text layout for
measurement and drawing, and strips trailing whitespace without collapsing
paragraphs. Core tests check dwell cancellation, native accessibility help,
selection neutrality and layout measurement.

On macOS 27.0.1 a synthetic menu displayed separate hints on the closed control,
enabled and disabled leaves, and a multiline nested leaf without choosing any
item. The two-language installed Hades II text index loaded in about 1.4 s
cold using the existing names-loading path. When the index is warm, a call
checks installed-source metadata and returns already-rendered text; menu
tracking never accesses that index or any files. No menu scroll benchmark
was performed.
