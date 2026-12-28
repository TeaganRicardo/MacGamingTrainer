# Lies of P — localization audit and namespace follow-up

2026-12-26, scope limited to presentation text and evidence. The standard namespaces in [game-module-standard.md §3.4](../../../../docs/development/game-module-standard.md) are a release review rule. Stable game ID, command names, shortcut identity and persisted storage semantics are not localization keys.

## Confirmed copy changes

- The official English and Simplified Chinese [1.2.0.0 English patch notes](https://www.liesofp.com/en-us/news/patch-notes-version-1-2-0-0) and [Simplified Chinese patch notes](https://www.liesofp.com/zh-hans/news/patch-notes-version-1-2-0-0) independently agree on Capacity → 负重 in the character investment context. Use 负重 for both temporary attribute and read-only Save investment display, not a different label that might imply a direct weight-limit control.
- Keep Vigor → 持久力 in both workbench and Save, distinct from actual Stamina gauge → 精力. This reuses the existing workbench term and contemporary in-game-description guide terminology; the exact current first-party Simplified Chinese Vigor string remains **unverified**, so this is provisional consistent terminology, not a claim of official current-game UI identity. Vigor search alias contains 持久力 and 精力上限 rather than calling the investment itself 精力. Use an approved local UI/localization witness later to confirm. Do not invent item translations.
- Removed only the four unused locale keys `liesOfP.error.refillFailed`, `settingsFailed`, `disconnectFailed`, `ergoFailed` (same prefix). Exact whole-pack search before removal found both locale declarations only, no source/fixture/manifest callers. The dynamic constructors are Save (`liesOfP.save.`), diagnostics, status/detail, not these error suffixes. Narrow shared Core/Backend/Tools/test checks found no exact or prefix-derived uses. Existing explicit refused/unknown-outcome keys remain. CountWarning/invalidCount copy is maintained by the Save owner and was preserved.

Read-only source verification at this checkpoint found 109 identical nonempty keys, matching placeholder multisets, complete literal+known dynamic reference domains, no four retired keys and consistent Vigor/Capacity labels. Save progression/read-only/item/selected-file messages describe actual player scope without internal object-ID or fixture jargon; CountWarning/invalidCount remain untouched by this lane.

**Durable check:** [tests/fixtures/localization_contract.py](../../tests/fixtures/localization_contract.py) (pure Python standard library; SHA-256 `a97a167905dcfb17c7ff20a9f94ab3226c5698c7843dbb88f05bf2cd3365495b`) validates duplicate detection, schema/nonempty/exact keyset, indexed placeholder multisets, direct production and explicitly enumerated dynamic references, term identity and retired-error absence. Standalone `python3 tests/fixtures/localization_contract.py` passed with 109 matching keys and 109 required distinct references. Eight disposable synthetic locale negative controls correctly refused empty value, keyset difference, placeholder mismatch, missing dynamic key, missing direct key, Vigor/Stamina conflation, reintroduced retired error, duplicate JSON key. The existing [Workbench fixture suite](../../tests/test_lies_of_p_workbench.py) invokes it via `LocalizationContract.test_bilingual_pack_contract` (owner's integrated test file SHA-256 `b2c339cb8e56183001fda16ec88c9ac1263712ad27e3d97fc63565fdbb0d24ce`); targeted no-pack-build run passed 1/1. No new CI workflow or extra Worker build, and no claim of new mounted UI execution for these source edits.

## Single coordinated namespace cleanup before release (not applied here)

Existing nonstandard key families must move together with all callers, tests and complete language entries. No broad rename of concurrently owned native/Save/Worker source in this audit. Owner split:

| Existing key family | Target standard namespace | Coordinated owner |
| --- | --- | --- |
| health, stamina, fable/help, legion | `liesOfP.vital.<name>[.help]` | Workbench |
| durability, ergo/help, level, nextLevelErgo, humanity, humanityLevel | `liesOfP.metric.<name>[.help]` | Workbench |
| vitality, vigor, capacity, motivity, technique, advance; boost.* | `liesOfP.stat.<name>`, `liesOfP.stat.boost.*` | Workbench/Worker |
| keepHealth/keepStamina/keepFable/keepLegion/keepDurability + help; refill/help/button; speed | `liesOfP.feature.<name>[.help/.button]`, `liesOfP.feature.gameSpeed` | Workbench |
| search.health/stamina/fable/legion, search.durability/ergo, search.* attributes | `liesOfP.vital.<name>.search`, `liesOfP.metric.<name>.search`, `liesOfP.stat.<name>.search` | Workbench |
| profiles.help | `liesOfP.profile.help` | Workbench/Profile |
| detail.* / issue.unavailable | `liesOfP.status.detail.*` / `liesOfP.workbench.issue.unavailable` | Worker (dynamic detail constructor) |
| save.* | `liesOfP.saveEditor.*` | Save owner (dynamic Save keys and strings) |

Keep existing valid `section.*`, `status.*`, `diagnostics.*` and `error.*` namespaces; use existing host.* wording when appropriate. Migration in one owner-coordinated follow-up: (1) build complete one-to-one key/reference map including dynamic status, detail, diagnostics and Save suffix domains; (2) migrate both locales plus declared workbench search/title/action text and literal/dynamic Worker callsites, without changing stable command/feature/profile/shortcut IDs; (3) remove old aliases only once there are no remaining literal/dynamic callers, check duplicate/nonempty/missing keys and exact placeholder parity for every locale; (4) run existing portable/mounted pack checks in both locales, with unchanged Core, valid and unavailable states, errors, profile and Save flow. Do not create another CI job for namespace changes. No release claim until this coordinated gate is satisfied.

## Coordinated namespace and receipt cleanup (2026-12-27)

The earlier section is the historical 109-key witness. The later Direct-alignment source had 119 entries; the current coordinated change moves all current labels and literal/dynamic callers into the [standard namespaces](../../../../docs/development/game-module-standard.md#3-naming-file-layout--identifier-conventions) and retains the same stable module, command, action, metric, profile and shortcut IDs and numeric bounds. Values, Common Controls and Game Management keep the shared Core keys. The game-specific attribute section is **Character Attributes / 角色属性**. Common controls describe actual player effects (automatic recovery, current-weapon repair, one-shot refill); their help explains the single lethal hit, current equipped weapon, exact four-gauge refill, temporary attribute total and game-speed limits. There are no additional gameplay controls in this presentation change.

The developer's corresponding [English 1.2.0.0 notes](https://www.liesofp.com/en-us/news/patch-notes-version-1-2-0-0) and [Simplified Chinese notes](https://www.liesofp.com/zh-hans/news/patch-notes-version-1-2-0-0) corroborate Ergo → 自我素, Capacity → 负重, Fable and Fable Arts → 虚构/虚构之技, and Legion Arms → 军团义手. Use the owner's chosen canonical gauge terms Stamina → 精力, Legion → 军团 and Humanity → 人性; these exact current in-game Simplified Chinese strings have not separately been read from a game UI or localization resource. At this historical source checkpoint Vigor → 持久力 was still provisional, consistently distinct from the 精力 gauge and identical in workbench and Save display. The later stock archive witness below resolves that uncertainty. These are wording choices, not proof of an in-game localized item catalog. Unknown stored items use a localized generic label, not their raw identifier; the Save owner must admit an exact bilingual item or weapon name only with matching code/name evidence. No item translation is inferred from a raw code, and read-only reinforcement/progression labels are not a claim of editable support.

Connection signature labels match the current Hades II pack terminology (see its [English](../../../../Modules/hades2/presentation/Localization/hades2.en.json) and [Simplified Chinese](../../../../Modules/hades2/presentation/Localization/hades2.zh-CN.json) management entries): `Prepare Connection Signature` / `准备连接签名` and `Restore Original Signature` / `恢复原始签名`. The status says `Connection Signature Required` / `需要连接签名`; the detail permits a compatible independently prepared signature as well as the Trainer's optional stopped-game maintenance. It does not suggest repeating preparation before every connection.

The Workbench projection now constructs the receipt's `BackendFields` directly, using the same typed numeric/binding values, optional text arguments, omitted unavailable readings, per-request shortcut feedback, profiles and shortcuts, and explicit error notice. It no longer encodes and immediately decodes an entire `WorkbenchState`; the existing typed reply does the single final wire encoding. No new general-purpose serializer, Core extension, routing or save mutation behavior is introduced. The existing `test_lies_of_p_workbench.py` entry exercises the real fixture Worker, including exact omitted fields, negative stamina, target binding, reading/state equivalence, request-local shortcut feedback and error notice. The localization witness checks standard namespaces, retired prefix constructors, exact bilingual keys and placeholder multisets, known dynamic key domains, and the chosen canonical terms. A fixture result is not real-game or current installed UI qualification.

Local isolated fixture receipt: the retained aligned base and 71-input source manifest were verified before copying only the scoped presentation files. With a temporary Save namespace-only bridge to the previous codec (not a change to the Save owner’s source), the actual signed 32-command mock pack built and verified; all 23 Workbench tests passed in 45.216 s, including the new direct-receipt omission/metadata witness and existing structured Save Worker chain. `liesOfP.error.launchFailed` had no production caller (Steam launch uses the existing shared host error) and was removed. Final full integration with the independently changed Save/transport lanes remains separate qualification.


## Exact installed stock bilingual identity (2026-12-27)

Stock Lies of P 1.14.0, Steam build 25227444, arm64 executable UUID
`0F3CE7C1-0CBC-371B-99D6-28656270D8D7`: a read-only archive check
validated all 20 installed unencrypted version-11 PAKs and their primary/full
directory index SHA-1 values. This is static evidence for the stock build,
not a runtime-compatibility requirement for externally modified or separately
debug-signed installations.

Both `Content/Localization/LOP_Game/{en,zh-Hans}/LOP_Game.locres` entries
come from `pakchunk0-MacNoEditor.pak`; the compressed entry and unpacked
payload hashes were independently checked:

| Culture | PAK entry offset | Compressed SHA-1 | Payload SHA-256 |
|---|---:|---|---|
| en | 13631488 | `f700ebef6dee9bc3e74c6b2dddec9aedccd81530` | `fc1c1adaa82344de77b18a6cbc94bffd55b105c7485027fca92115ebd57a6f88` |
| zh-Hans | 3220176896 | `7e1034217e765bd95865dea32bf6aad58fb7c764` | `62f1c98d9e87e955357da48bf083352a719f9d845f07f980d3400d60ccd43580` |

Version-3 localization payloads contain 9,596 English and 9,612 Simplified
Chinese entries. All 9,595 shared namespace/key identities agree on source
hash. The `LocalDataInfo` game strings confirm the previously provisional
Vigor term and other selected names, without guessing from internal stat IDs:

| Game-string name (full FText key `$*LocalDataInfo-GameString_<name>_game_string-korean`) | English | Simplified Chinese | Source hash |
|---|---|---|---:|
| Vigor | Vigor | 持久力 | 202177396 |
| StaminaPoint | Stamina | 精力 | 3121420324 |
| Capacity | Capacity | 负重 | 1407444055 |
| FrenzyPoint | Fable | 虚构 | 3063976330 |
| SlaveMagazinePoint | Legion | 军团 | 1039366006 |
| Humanity | Humanity | 人性 | 230350021 |
| Ergo | Ergo | 自我素 | 1820132244 |
| Vitality | Vitality | 生命力 | 1619133039 |
| Motivity | Motivity | 动力 | 827070407 |
| Technique | Technique | 技术 | 3311585591 |
| Advance | Advance | 进步 | 253795723 |
| Durability | Weapon Durability | 武器耐久度 | 1201933644 |

In particular Vigor and the Stamina gauge have distinct official strings.
The game's separate Upgrade Blade (升级刃部) and Alter Handle (变更手柄)
terms do not by themselves prove the meanings of both stored reinforcement
fields. Keep the latter field read-only. The previously labeled Tenacity
field is preserved in the Save codec but not displayed as an inferred
player-editable stat.

The matching ItemInfo table payloads are `.uasset` SHA-256
`9b6fe3d52f27ed1874be687c85b66697f5cbaa56b93d479a1cbeded8c32494ef`
and `.uexp` SHA-256
`21148366b97a2e98fa73cf8a7654946f6c18e7d00908bc93e1ee64025efdf5fa`.
Use the exact inherited `_local_text_item_name` FText key
`$*LocalDataInfo-ItemCommon_<code>_local_text_item_name-korean`
and namespace `LocalDataInfo`, not an inferred translation from the code.
Of 846 common item records, 767 yield a nonempty single-line name matching
the same identity and source hash in both cultures; 79 have no matching
name in either. All 89 items with an evidenced base stack cap above one
have both names. Of 56 handle and 56 blade records, only 16 original heroic
pairs meet both exact original-blade relationship and same bilingual name
criteria; e.g. the stock DragonGlaive handle/blade pair is Azure Dragon
Crescent Glaive / 青龙偃月刀 (source hash 3365241200). Other assemblies
may display the two individually verified part labels, never a fabricated
full name. Unmatched items or part identities use a localized Unknown Item
label and are not editable.

The shipped [derived name catalog](../../data/item_names.json) contains only
those short names and exact pair maps: schema 1, 91,943 bytes, SHA-256
`46a728a30e15417cb2a6dcbab9c99e5fa4a67e0380e53307c43a46a09d23626f`.
No whole localization resources, raw ItemInfo assets, or game dialogue are
included. The source-extraction checks deliberately keep the 767/16 count
separate from the actual Save admission/stock rules and their fixture tests.
The existing localization witness checks exact namespaces, 133 bilingual
referenced UI keys, placeholder parity, verified stock terms, full catalog
pair integrity, and known name/absent-name oracles. Save warnings distinguish
stored invested points and derived Character Level/next-level Ergo, bounded
stock stack counts, verified Humanity bands, and stock blade upgrades;
none claims an edited save was reloaded by the real game.

The current live Workbench also distinguishes desired preferences from
runtime-supported persistent events. Until a native observation advertises
a qualified capability for the current lease, the matching controls carry
an unavailable issue and never show active or dormant success. Historically
stored intentions remain intact; direct commands cannot activate unproved
effects. The existing fake Worker receipt suite uses an expressly synthetic
capability set to test generic projection behavior and a separate empty
capability case to test refusals, preserved intent, native-apply absence and
independent one-shot ownership. Neither fixture is a real-game event-hook
qualification.
