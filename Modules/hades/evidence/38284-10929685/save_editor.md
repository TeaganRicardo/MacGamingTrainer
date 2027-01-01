# Hades I Save Editor

The Hades I editor shipped under [#584](https://github.com/TeaganRicardo/MacGamingTrainer/issues/584). Compatibility comes from `Modules/hades/module.json.supportedBuild`; native semantic rows and official bilingual identities come from `save_catalog.json`.

## Static artifact evidence

The investigation inspected the declared supported x86_64 `Game.macOS` executable and its bundled `Content/Scripts` and `Content/Game/Text` files. The executable SHA-256 was `f69aab08ba6d12da66252a198d3c6c6606fc9de2e1b277458fae442526a75279`, matching the module's supported artifact. Addresses below are absolute unslid addresses in that artifact; they are research anchors, never feature offsets.

REA opened an immutable copy with Ghidra 12.1.4, profile digest `c027fac311b23874c52441ed55610273dff33987b0370a0589c90be8f6d72b7a`, run `6e04b10d-9d2e-4674-be8f-b8b5f2555af3`. Full procedure discovery timed out and supplied no decompilation evidence. The session was closed. Targeted, symbol-resolved Apple LLVM 21.0.0 static disassembly supplied the native format evidence. No game process or real save tree was involved.

| Native owner | Observed representation |
| --- | --- |
| `sgg::BinaryLoadData::fromStream(FileStream*)`, `0x100061870` | Checks `SGB1` at `0x1000619f8`; computes Adler-32 over bytes after offset 8 at `0x100061a8c`. |
| `sgg::ProgressManager::Save(...)`, `0x1003d0b90` | Writes version literal 16 as four bytes at `0x1003d2ab1..0x1003d2adc`, then the fields below. Calls raw `LZ4_compress_default` at `0x1003d3189`, writes compressed length at `0x1003d31c1`, and checksum at `0x1003d342a`. |
| `sgg::ProgressManager::Load(...)`, `0x1003cdd70` | Reads a uint32 version at `0x1003cdfe8..0x1003ce003`; recognizes 1..16. Historical field layouts remain unproven, so the editor explicitly supports version 16. |
| `sgg::ProgressManager::PreScriptLoad()`, `0x1003d6570` | Versions at least 15 use raw LZ4. `LZ4_decompress_safe` at `0x1003d6656` receives the native Lua buffer; Lua `Load` receives the decompressed length. |
| `sgg::adler32`, `0x100148510` | Initial a=1, b=0, modulo 65521. |

All numeric fields are little-endian. `bytes32` means uint32 length followed by raw bytes, with no terminator or UTF-8 requirement.

```
SGB1                         4 bytes
Adler32(file[8:])             uint32
version = 0x10               uint32
timestamp                    uint64
location                     bytes32
completed_runs               uint32
accumulated_meta_points      uint32
active_shrine_points         uint32
easy_mode, hard_mode         uint8 each
notable_count                uint32
notable_strings              notable_count × bytes32
map_name, next_map_name      bytes32 each
compressed_luabins           bytes32, one raw LZ4 block
```

The header before the compressed field is below `0x4000`. Uncompressed Lua is below `0x8f4000` bytes; the native destination buffer is `0x8f4000`. Compressed output is 1..`0x2fc000` bytes. The codec validates checksum, version, each length, these bounds and the absence of trailing bytes. Header byte strings stay raw bytes in the Worker and use typed base64 at the JSON boundary when required.

The separate `activeProfile` naming file also begins `SGB1`, followed immediately by a uint32 string length. It selects the inventory default and the save that a backup name describes; it establishes no `.sav` codec validity. Validation marker `.v.sav` files are excluded from editable documents. Other declared profile variants remain explicit physical choices.

The editor follows the same default-selection rule as Hades II. Within the active profile’s root, choose `ProfileN_Temp.sav` only when it exists and `ProfileN.v.sav` is strictly newer than `ProfileN.sav` (integer nanoseconds). The checkpoint’s own timestamp is not the signal. Otherwise prefer the main save; if the main save is absent or the comparison fails, require manual selection. This is an opening default, not a rule for redirecting an existing draft or writing both files.

Backup names use the same selection on the captured copies, whose modification times are preserved, and read only the header of the selected save (`HadesSaveHeader.swift`): escapes attempted from `completed_runs`, Heat from `active_shrine_points`, and the region. The region is the one named by a known `Location_*` text id in `location`; otherwise `map_name` and `next_map_name` must lie in the same region. Region names are the game's own Codex titles in `save_catalog.json`. An unreadable, damaged or newer save, or one between two regions, is named by its slot alone. Real saves were not read for this: the synthetic headers in `hades_save_provider_contract.py` cover the rules, not which ids the game writes.

## Lossless luabins and reuse boundary

`luabins_load` is at `0x10000220c`, recursive `load_value` at `0x10000236f`; `luabins_save` is at `0x100014430`, recursive `save_value` at `0x1000145bc`. The first byte counts 1..250 top-level values. Native `Main.lua` writes one root table; additional encoded values are retained.

| Tag | Payload |
| --- | --- |
| `-`, `0`, `1` | nil, false, true |
| `N` | Eight original IEEE-754 double bytes |
| `S` | uint32 length and arbitrary Lua string bytes |
| `T` | uint32 array count, int32 hash count, then their sum of ordered physical key/value pairs |

`lbs_writeNumber` (`0x10000d711`) and `lbs_writeString` (`0x10000d75d`) copy raw representations. `save_value` permits table depths 0..249 at `0x100014686`, and serializes keys and values recursively at `0x100014722` and `0x10001473a`. Native `load_value` rejects nil and NaN keys at `0x1000024d6..0x100002502`, accepts table-valued keys and applies `lua_rawset` at `0x100002523`.

`HadesLuaValue` retains allocation counts and every physical entry. Bool and number keys remain distinct; numeric aliases and duplicate entries remain separate occurrences. Unmodified doubles retain their original bytes, including negative zero and NaN payloads. Unchanged documents retain their original compressed block. Edits preserve unmodified encoded values; recompression can change compressed bytes after a Lua edit. The format provides no shared-reference or cycle representation.

Opaque paths identify a workspace's document baseline, the top-level occurrence and each physical entry's key or value. A verified Apply rotates that baseline generation; an old occurrence ID cannot resolve against a shifted or replaced table. Every edit, basket mutation, target selection and Apply also requires its captured generation, including semantic/header operations. Semantic helpers require one matching native key; ambiguity leaves the occurrences editable through Advanced. Advanced supports typed set, unset, append, key edits and whole-subtree replacement, including table keys, raw byte strings and explicit IEEE-754 values. Invalid nil/NaN keys, an invalid main root, an unavailable occurrence or native size/depth limits produce a concrete error. Unknown gameplay impact produces an editable warning.

Both supported containers use raw LZ4 blocks with the same token/offset/extension representation. The Swift codecs in `HadesSaveDocument.swift` and `Hades2SaveDocument.swift` each use Apple’s Compression framework, supply their own byte limits and translate primitive errors. The save-format attribution is shipped in `data/SAVE_FORMAT_NOTICE.md` in each module. The existing Hades II codec remains the owner of its version 17/18 container and luabins policy. Its uint16 version/flags, extra header fields, smaller Lua bound, UTF-8 header policy, table-key policy and depth limit differ from Hades I. No Hades II domain schema or UI was copied into the Hades I editor.

## Persistent owners and edit meaning

`Main.lua:1008..1035` strips transient rooms, applies `RunSaveWhitelist` to older history and serializes eligible globals outside `SaveIgnores`, functions, userdata and threads. `Main.lua:1071..1081` restores saved globals while protecting ignored globals and existing functions. The editor retains the encoded state rather than reconstructing stripped runtime owners.

`HadesLuaBrowser` and its extensions (`HadesSaveRelationships.swift`, `HadesSaveNarrative.swift`, `HadesSaveRuns.swift`) own the native saved-global paths, ordinary-purpose labels and physical entity boundaries. They distinguish globals from fields under `GameState` or `CurrentRun`; fixtures author the independently evidenced native shape and exercise every registered root. Ordinary traversal accepts described paths and source-proven entity collections, rather than inheriting arbitrary children from an otherwise known owner. Supported run summaries follow `Main.lua:933..956`; Hero fields, weapons and traits follow `RunManager.lua:1..15,1918..1931` and `TraitScripts.lua:239..267`. Known collection identities come from supported native data tables recorded in `save_catalog.json.nativeIds`; a native identity may label its own entity. Indexed run, trait and unlock records receive bilingual purpose labels. Unresolved fields, including `RoomHistory` runtime detail and unknown nested Hero fields, remain editable through Advanced with their exact typed occurrence paths.

`Modules/hades/tools/generate_hades_save_catalog.py` reads native text statically. It extracts the 12 paired Mirror rows, six weapons' four aspect definitions/rank bounds and official same-ID bilingual terms. Native language-independent localization aliases resolve against each language's keyword text. It also reads literal scene/line/choice tables from supported `*TextLineSets` owners in NPC, loot, room and other native data, with `TextLineSets.lua` as source evidence. English comes from displayed line `Text`; other languages use the cue ID's native dialogue localization, following `Narrative.lua:454..470` and its English fallback. Speaker identity follows explicit line/source speaker or source name; the hero's `CharProtag` maps to the native `PlayerUnit` label. Ordinary scene rows show the localized speaker/content directly. Only those visible bilingual strings enter content search; prerequisite tables and callback metadata do not. `save_catalog.json.sourceEvidence` owns the source hashes; the generator executes no game Lua.

Native identity files and full IDs enter discovery before label extraction. Structural English `InheritFrom` records without an English title remain available to each locale, so variant prophecies use their translated parent titles. Codex chapter titles follow the native `TitleText` ID. The supported-source audit resolves bilingual titles for 58/59 prophecies, 152/157 renovations, 31/40 character identities, 44/55 Mirror identities, 395/487 trait identities and all nine Codex chapters. The untitled prophecy is `DefaultQuestItem`; untitled renovation identities are `DefaultCosmeticItem`, `DefaultCriticalItem`, `GiftRack`, `LoungeItem` and `NorthHallItem`. Ordinary user-facing collections require a resolved bilingual title; the exact remaining untitled character/Mirror/trait IDs are the corresponding `nativeIds` list minus `names` keys in the generated catalog. These remain typed editable in Advanced. `nativeIds.diagnostics` records exact source declarations with `DebugOnly=true` and excludes them from ordinary traversal even when they have text. Room/encounter counter keys retain source-proven native identity labels within their purpose-described diagnostic count collections; four story flags have explicit bilingual purpose labels and seven resources use the owning resource terminology registry. Missing titles are never invented.

The active-player-facing audit finds titles for all 58 `QuestOrderData` entries, all 24 Mirror-pair members, all 24 weapon aspects and every reward in the owning Hades catalog. `GiftData`'s only untitled IDs are `DefaultGiftData` and `DefaultGodGiftData`. The wider NPC table additionally contains untitled `NPC_3DGhostAlt`, `NPC_Cerberus_Field_01`, `NPC_FurySister_Story_01`, `NPC_Giftable`, `NPC_Neutral`, `NPC_Thanatos_Field_01` and `NPC_Thanatos_Story_01`; these variants/templates retain Advanced access. Untitled Mirror data IDs are `BaseMetaUpgrade`, `ExtraChanceWrathMetaUpgrade`, `HardEncounterShrineUpgrade`, `HarpyDifficultyShrineUpgrade`, `HealthDropMetaUpgrade`, `HealthEncounterEndRegenMetaUpgrade`, `HydraDifficultyShrineUpgrade`, `LimitMetaUpgrade`, `RallyMetaUpgrade`, `SpeedMetaUpgrade` and `WeaponDamageMetaUpgrade`; none is a paired Mirror choice. The wider trait table's 92 untitled identities likewise use Advanced; this does not remove an entry from the player-facing reward catalog.

| Ordinary domain | Native owner and implemented behavior |
| --- | --- |
| Resources | `RunManager.lua:157` and `RoomManager.lua:3384,3419` distinguish balance, lifetime gains, spending and native event hooks. Seven direct balance setters edit `GameState.Resources`; lifetime ledgers remain separately editable. A direct setter does not simulate a grant, spend or gift event. |
| Progression | `RunManager.lua:175..202` owns Mirror active/stored ranks, unlocks, stages and selection. `MetaUpgrades.lua:1631..1637` unlocks both members of one `MetaUpgradeOrder` row. The linked paired-unlock operation previews both booleans. Active/stored ranks and selection remain directly typed editable. Native live-Hero swapping at `:1704..1723` is distinct from these stored edits. |
| Equipment | `WeaponUpgradeScripts.lua:514..528` owns aspect rank increments and newly unlocked selection; `:582..615` writes `LastWeaponUpgradeData` and `LastInteractedWeaponUpgrade` and applies live weapons/traits. Rank and explicit **next-equip** selection update their proven persistent records. Creating a positive previously absent rank also selects it. `AwardMenuScripts.lua:752..756` and `RunManager.lua:251..252` own next-equip `GameState.LastAwardTrait`/`LastAssistTrait`; those values and current-run Hero weapons/traits are separately editable. No live equip callback is implied. Locked next-equip selection requires a positive rank in the completed candidate unless native data declares it initially unlocked. |
| Relationships | `GiftScripts.lua:1..5,190..220` owns Gift values, progression, spending and recorded gift events. Gift values, trait records, NPC interactions and companion ownership are editable under their character/table owners. A direct value change remains separate from the complete native gift event. |
| Narrative | `Narrative.lua:4,128` owns global `TextLinesRecord`; `CodexScripts.lua:2` owns global `CodexStatus`. `RunManager.lua:128..132`, `QuestLogScreen.lua:812..826` and `GhostAdminScreen.lua:633..635` own `GameState.QuestStatus`, `Cosmetics` and `CosmeticsAdded`. Scene flags, prophecies, renovations and Codex records expose direct typed edits at those actual locations, with visible native dialogue on scene rows. Unknown effects are labelled. |
| Statistics and history | `RunManager.lua:167,1724..1958` owns `GameState.RoomCountCache`, run caches, history and clear/weapon records. Gameplay time belongs to `CurrentRun.GameplayTime` and each saved history run. Direct counters and history entries are independently editable. Editing a counter creates no fabricated run. A later native recalculation can replace a directly edited cache or derived counter. |
| Advanced/header | All encoded top-level values, physical keys/values and container header projections remain typed editable. Header timestamp uses a decimal uint64 string to avoid JSON floating-point loss. Summary labels use an ordered 1-based string table. |

### Explicit prophecy reward

A separate claim row is available for a native Fated List quest saved as `Complete`. It is a staged edit, not a live action: it previews the `QuestStatus` transition to `CashedOut` and increments both `Resources` (inventory) and `LifetimeResourcesGained` for the catalogued resource in the same Apply. Editing the status alone does not grant inventory. Withdrawing a claim recalculates the combined totals from the pinned original; an already-claimed source refuses it. Direct or Advanced edits of the same physical owners conflict rather than overriding a claim.

`QuestLogScreen.lua:223..235` supplies the cash-out order and calls `AddResource`. `RoomManager.lua:3384..3413` owns the two saved counters and optional `OnAddedFunctionName`. The generated reward catalog takes literal amounts only from ordered player-facing quests in `QuestData.lua` and the four verified callback-free resources in `ConsumableData.lua`: Gems, Ambrosia, Titan Blood and Diamonds. Darkness, Chthonic Keys and Nectar have callbacks and remain outside this action; direct resource and status edits still work. The offline claim does not reevaluate live quest requirements, simulate presentations, or update unrelated saved owners.
### Boon collection and prophecy progress

`TraitScripts.lua:844` records acquisitions in `GameState.TraitsTaken`; `QuestLogScreen.lua` reads that permanent collection for prophecy requirements. Its edit is a collected flag for the named native trait. A collected trait stores true, as the game does; clearing it removes the key. It does not change the active `CurrentRun.Hero.Traits`, rewrite past run records, or complete a prophecy.

`QuestLogScreen.lua:334` marks `GameState.QuestsViewed`; `:812..826` and `:223..235` use the same `GameState.QuestStatus` lifecycle: no entry, Unlocked, Complete, CashedOut. The editor exposes these independently with direct saved-value semantics. Unrecorded and not viewed remove their keys. Editing a status, including setting Claimed, does not grant rewards or run game eligibility checks. Present native entries are browsable and known unrecorded entries are available through bilingual search. Unknown IDs and incompatible types keep their exact Advanced paths.

### Companion levels

`GiftData.lua::AssistUpgradeData` lists the six upgradable companions. `AwardMenuScripts.lua:769..803` reads their displayed levels as 1 plus `GameState.AssistUnlocks[traitId]`, defaults to level 1, and caps upgrades at level 5. The Equipment editor presents levels 1–5: it clears the saved key for level 1 and stores 1–4 for levels 2–5. It operates on the already-initialized `AssistUnlocks` table and refuses ambiguous or noninteger entries. Changing this record does not grant the companion, spend Ambrosia, select the companion for the next run, or alter its current run state.

Native Save reads `GameState.CompletedRunsCache` at `0x1003d1106`, `AccumulatedMetaPointsCache` at `0x1003d1161`, `SpentShrinePointsCache` at `0x1003d11b8`, `GameState.Flags.HardMode` at `0x1003d1258`, and `ConfigOptions.EasyMode` at `0x1003d127d`. Changing the three proven caches also previews/writes their header projection for finite integral nonnegative int32 values, including edits through a parent subtree. A changed boolean HardMode likewise projects to its header byte. Other encoded types remain writable with an impact warning. Explicit contradictory header actions are rejected. EasyMode's configuration owner is outside this saved-global contract, so its header byte is directly editable without an invented Lua link.

Rows carry separate physical `ownerId`/`groupId` and localized labels. A character/entity's collection row and nested fields share its physical occurrence owner; different characters or same-named duplicate objects retain separate IDs. Bilingual search checks native keys, official terms, owner paths and displayed content; a matching field returns its whole owner card. Pagination preserves whole owners. Unknown encoded fields remain reachable in Advanced. The Changes basket revises/removes one user action and recomputes its links against the original in-memory baseline; conflicting overlapping actions are rejected before the basket changes.

### Fishing and objective records (Swift)

`FishingScripts.lua:81..88,134..181` distinguishes held (`GameState.CaughtFish`), lifetime (`GameState.TotalCaughtFish`) and this run (`CurrentRun.CaughtFish`) for each of the 18 species in `FishingData.FishValues`. Statistics groups these independent counters; Resources also exposes the same held entry. Setting a count to zero removes its key because `RunManager.lua:4710..4757` tests presence and table emptiness. A stored zero can also be cleared using the editor’s Remove This Field action. An edit does not turn in fish or replay rewards.

`Objectives.lua:213..235` records completion and failure counts and the last run for each outcome separately. Statistics exposes 70 bilingual entries from `ObjectiveData.lua` and the weapon-generated objectives in `RunData.lua:339,380`. These are objective records, not Fated List quest status. Missing values read as zero (`RunManager.lua:4600..4630`). Each family is available when a native ledger exists, including empty tables initialized by the game. Unknown, duplicate and malformed entries remain physical Advanced edits; a missing run is never created.

## Workspace and transaction ownership

Core's `CoreSaveEditor` owns the workspaces. A secure Core read pins source kind, snapshot ID where applicable, root ID, relative path, original hash and document bytes. Inventory refresh and active-profile changes cannot retarget an opened document. Targets are explicit declared physical identities, resolved independently of the source. Verified backups use Core's contained manifest reads and independent editor workspaces.

`CoreSaveEditor` encodes and reparses a complete candidate with the Hades codec, then replaces the selected file at its captured target path. It captures the complete pre-write save set, creates a recoverable automatic pre-edit snapshot, detects target races, atomically installs only the selected file and checks its hash. It then decodes the installed bytes again and compares them with the exact candidate, and checks once more during hot replacement. Unrelated files retain independent mutation ownership. A verified rollback preserves the basket. Incomplete rollback retains Core recovery evidence and permanently blocks Apply in that workspace.

On success the workspace adopts **its own verified candidate** as the in-memory baseline for successive edits, rotates `baselineGeneration` and clears the basket. The originally read source/hash remain fixed; Apply never reopens or rebases from a later external target. The receipt names the new generation, actual target, installed hash and pre-edit snapshot. Old-generation controls and queued edits are rejected before ID resolution or candidate mutation. A verified rollback retains the existing generation; an independent workspace has its own generation even over identical bytes. A deliberate Read selects a new document ownership session; replacing a document with pending changes asks to discard them. Hot disk replacement reports `runtimeReloaded=false`; a running game can retain its own state and later overwrite the file.

Core opens the editor in its own tool windows (`TrainerToolWindowStore`). Reopening one tool focuses its existing model/drafts; different managed backups have different window IDs/workspaces. Native controls commit completed valid drafts; focused or rejected drafts remain visible and block Apply until completed, corrected or discarded. Requests retain their session lifecycle, workspace, document baseline and query/detail authority. Apply disables the old controls through the verified receipt and replacement with matching-generation rows; the new baseline starts on its first page. Close/quit waits for pending writes and releases only the affected workspace.

## Verification coverage and acceptance

`Modules/hades/tests/fixtures/hades_save.py` independently writes synthetic version-16 headers, literal LZ4 and luabins bytes from this evidence. It contains no captured user/game save data. `test_hades_worker_save_replay.py` builds one Save-only Worker and runs the cases below against it; Hades II's own save tests cover its differing representation.

- `hades_save_provider_contract.py`: no-op bytes, unrelated-edit raw-bit/string preservation, duplicate/typed/table keys, extra top-level values, malformed input and native depth.
- `hades_save_host_receipts.py` and the `hades_save_*.py` cases it imports: read/edit/revise/remove/Apply/reread journeys for resources, paired Mirror links, aspects, relationships, narrative, statistics, header projections and typed Advanced data, plus backups, slot recovery and interrupted writes.
- `hades_save_workspace_native.py`: pinned sources while the active slot or target changes, generations after Apply, capture races, rollback and unrelated-file preservation.
- `hades_save_readonly_scope.py` and `hades_save_deep_details.py`: what ordinary domains show, whole-entity pagination, visible dialogue search, and deep Advanced paths.
- `hades_worker_save_reward.py` and `hades_worker_save_progress.py`: prophecy rewards, collections and quest status.

Core draws the editor's window: `tests/test_core_save_editor_offline_macos.py` covers refusal, recovery and stale replies, and `Modules/hades/tests/pack_parity/` drives the editor with the built Hades pack. Files loaded and later written by the real game stay with the owner's acceptance in [#2078](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2078).
