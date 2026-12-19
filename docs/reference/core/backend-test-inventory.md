# Backend test dependencies before the Hades switch

Inventory for #1526 under #1525, at `f0d98b09573ea218ac5c67546fc6c29582ff373d`.
A Swift test can still require the old Python implementation before its first
assertion. Start with Hades and its shared helpers, not a rewrite of the Python
test drivers. No test or product selection changes here.

## Phase 5.3 closeout (#1729)

Hosted evidence through `145d25fc`. The shipped Swift Apps and the Swift Reference
template do not include a Python worker or an LLDB payload. The Reference C
mailbox is synthetic; these checks are not a real-game qualification.

| Landed work | Evidence |
| --- | --- |
| Swift product signing and runtime asset ownership | [#1854](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1854) (`6c30074c`); [macOS App check](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50323812218). |
| Swift-only Reference, Headless Host tooling and strict delivered ZIP verification | [#1855](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1855) (`2406bc82`); [Linux](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50325796821) and [macOS, including Core/Reference and the signed archive](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50325796804). |
| Independent Hades I/II Save and connected-state fixtures; Dead Cells offline and Swift host-flow fixtures | [#1856](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1856) (`48daaed6`) and [#1857](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1857) (`145d25fc`); [Hades macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50326359598) and [Dead Cells macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50337647707). |

**Shipped layout.** [#1869](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1869)
landed at `60d03a3e`. The three shipping manifests and Reference declare Swift
workers and resources, not a Python adapter, provider, or source directory.
The [passive validator](../../../tests/test_passive_module_validation.py)
stages all seven nonempty game selections without the old directories. Those
checks compare file paths and bytes, not signatures. The
[hosted unified App job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50426089296/job/155587985601)
separately verified the signed artifact. `Sources/Backend/` is active Swift;
`backend/runtime.lua` in a package is a resource destination, not a source
directory. On `aba76ec4` the [Linux Core job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000748/job/155672073834)
recorded passes for the Reference template, Swift worker, replay and Save Editor;
the [macOS Core shard](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000801/job/155673111226)
recorded passes for the Reference template and its session fixture.

**Remaining comparison code at [`aba76ec4`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/aba76ec42acd8b30ea9febc84fd8551d6a7c6223) (December 19).** The retired source roots still contain 123 tracked files, all Python: 40 in `Backend/`, 11 in `Modules/deadcells/backend/`, 27 in `Modules/hades/backend/`, and 45 in `Modules/hades2/backend/`. The Reference template's old backend has no tracked files.

An AST scan counts real `import` / `from … import` statements for `core`, `games`, or `debugger` (including submodules) in tracked `Tools/`, `tests/`, and module `tools/` and `tests/`. There are 69 caller files and 273 import sites: shared tests/helpers 4/6; Hades tests 24/114; Hades II tests 33/136; Dead Cells tests 5/14; Dead Cells tools 3/3. The four shared callers are not the full dependency inventory. Embedded source strings, indirect imports and path-only references are outside this count. These are source counts, not scheduled test counts.

**Separate #1728 candidate, not main.** At [`1f3e5389`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/1f3e5389af1f0a5c6d00f00cf509053f06375eba)
the source roots contain 40 / 10 / 26 / 45 files (**121**, down by two).
The same AST scan finds **45 files / 162 imports**: shared 3/5, Hades tests
8/44, Hades II tests 26/96,
Dead Cells tests 5/14 and tools 3/3. One additional Dead Cells entry has seven
imports only in its generated child. Two Hades-family tests already counted
above each have one additional import in a generated child; none of these nine
embedded sites are in the AST total. Three shared callers remain after retiring
the Save transaction fixture: `tests/fixtures/lldb_worker/survival.py`,
`tests/lua_recovery_contract_helper.py` and `tests/test_mailbox_rendezvous_macos.py`.
Linux discovery is 114 after folding two Hades II entries into the existing
offline runner and adding the independent preference entry. All 36 macOS paths
are unchanged.
These counts are not mainline passes or a post-deletion timing baseline.

In #1869, the Hades II offline profile fixture checks 215 frozen historical
reply envelopes and the matching persisted documents without running the retired
peer. The native schema fixture checks retired one-shot fields across eight
versions and reads an old profile without rewriting its bytes. The original connected teardown
and routing checks remain separate. The native Save UI journeys now use the
Swift Save-only worker with a separately authored SGB1 input and reader.

[#1727](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1727) closed
the shipping layout. [#1728](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1728)
tracks remaining callers and physical source deletion.
[#1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) is
complete for the [historical measured baseline](../../development/worker-loop.md).
The [December checkpoint](../../development/worker-loop.md#december-19-checkpoint-before-source-deletion)
refreshes two offline Core Save scheduling estimates from three matched runs.
Refresh changed tests again after deletion; these estimates are not pass criteria.

**Tracker decisions (December 19).** Of the 20 predecessors explicitly listed by [#1729](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1729), 17 are closed, not 17 completed:

| GitHub state | Trackers | Evidence / disposition |
| --- | --- | --- |
| Completed (3) | [#1503](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1503), [#1513](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1513), [#1517](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1517) | #1503 was reclosed after [#1742](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1742); #1513's closing event records no linked commit. [#1717](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1717) closed #1517 at [`77f0799d`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/77f0799d5941bcd128fd7f51a06468fcd006cd4e). These are tracker dispositions, not a new product qualification. |
| Duplicate (5) | #1359, #1369, #1370, #1371, #1372 | Superseded; not independent passes. |
| Not planned (9) | #1360, #1373, #1488, #1489, #1490, #1514, #1515, #1516, #1525 | Retain the recorded closure reason; do not count as acceptance evidence. |
| Open (3) | [#1499](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1499), [#1509](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1509), [#1530](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1530) | See the remaining checks below. |

[#1238](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1238) and [#1647](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1647) are separate open scopes, not predecessor checkboxes. A migration cleanup does not prove their own acceptance. Keep #1729 and its parent [#1718](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1718) open while #1728 and the [final timing baseline](../../development/worker-loop.md#december-19-checkpoint-before-source-deletion) remain outstanding. The snapshot below describes its historical revision; use the pinned counts above for December 19.

### Remaining acceptance for the three open trackers

- **Hades I (#1499).**
  [#1565](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1565) switched the
  default in source builds.
  [#1674](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1674) verified a
  relocated diagnostic worker's read-only Save behavior,
  [#1673](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1673) verified offline
  two-worker isolation in a unified Host, and
  [#1793](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1793) recorded limited
  live behavior from the signed unified candidate on the owner's build Mac, with Game
  Mode Off. [#1668](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1668) and
  [#1685](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1685) establish
  version-specific offline rollback to v0.5.1 with disposable Saves and an unresolved
  receipt, not an App-only downgrade or live recovery. **Still missing:** matching
  diagnostic and unified Host journeys (with a sibling active in the unified App),
  command accounting, and optimized old/new product timings for startup, cold/warm
  connection, action percentiles, pauses and peak memory. The [24-pair Worker launch
  comparison](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1499#issuecomment-7727803315)
  is offline, not that product comparison. [#1524's Hades I
  disposition](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1524#issuecomment-7729581836)
  waived a separate no-Xcode live retest once the signed Swift selection showed no Xcode
  prerequisite. That does not mark a clean Mac as tested.
- **Hades II (#1509).**
  [#1648](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1648) switched the
  default and [#1529](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1529)
  retains synthetic comparison evidence.
  [#1672](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1672) and #1673 cover
  relocated diagnostic Save reads and offline unified co-load. #1793 adds a partial
  in-run check; it does not cover main-menu cold connection, Trait Tray, the skipped
  vital edits or Save write/reload.
  [#1667](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1667) and
  [#1669](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1669) passed source and
  packaged v0.5.1 offline rollback, respectively; Save and unresolved records stayed
  unchanged, and the App swap alone did not work. **Still missing:** equivalent
  standalone and unified Host coverage with a sibling active in the unified App, a
  matched optimized-baseline comparison (startup, cold/warm connection, first ready,
  action percentiles and peak memory), and qualification of the signed selection on a
  separate Mac without full Xcode, recording CLT and applicable Rosetta independently.
  The [reopened release
  gate](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1509#issuecomment-7735090867)
  explicitly does not inherit the Hades I waiver.
  [#1795](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1795) proves LLDB-free
  archive packaging, not that runtime qualification.
- **Dead Cells (#1530).**
  [#1617](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1617),
  [#1762](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1762) and
  [#1857](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1857) cover independent
  slot/account selection, failed Save writes and recovery, Workshop ownership, and
  integer precision.
  [#1639](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1639) and
  [#1671](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1671) cover Host
  ownership transitions and late refresh;
  [#1760](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1760) adds synthetic
  post-migration command and outcome coverage. **Still missing:** an
  assertion-by-assertion independent replacement for the remaining connected lifecycle
  and receipt comparisons. In particular,
  [#1512](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1512) requires the
  lost acknowledgement and matching-readback-but-unknown cases to preserve the original
  outcome and prove no second action. The [green macOS
  shard](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000801/job/155673111204)
  still includes legacy-backed comparisons; it does not settle independence or the
  coverage handoff to #1517.

## Snapshot

The first two numeric columns count tracked Python files and the subset discovered by
`Tools/test_platform.py`. Direct and embedded are disjoint. Lines count **only**
those two sets, including blank lines, fixtures and helpers. Each later column
counts additional files, in order, not additional failing tests.

| Owner | Files | Entries | Direct | Embedded | Lines | Via test | Via tool | Layout candidates |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Core and Reference | 134 | 109 | 60 | 6 | 20,749 | 10 | 9 | 30 |
| Hades | 87 | 71 | 78 | 0 | 24,879 | 1 | 0 | 4 |
| Hades II | 200 | 176 | 134 | 0 | 35,639 | 3 | 1 | 10 |
| Dead Cells | 36 | 35 | 17 | 1 | 6,229 | 3 | 0 | 1 |
| Total | 457 | 391 | 289 | 7 | 87,496 | 17 | 10 | 45 |

Of the 296 direct/embedded files, 258 are entries (Core 59, Hades 63,
Hades II 118, Dead Cells 18) and 38 are support files. #1525's `2cb75af2`
baseline reproduces as 455 files, 287 direct plus 7 embedded, 87,163 lines.
The two new matches are `hades2_worker_scenes.py` (#1519, helper) and
`test_hades_resident_scene.py` (#1523, entry). Changes to matching files
add 333 lines net: Core +6, Hades +132, Hades II +117, Dead Cells +78.
These are not counts of assertions or estimates of porting effort.

## Hades first (#1527), with shared work in #1528

| Existing evidence | What must survive without the old implementation |
| --- | --- |
| `test_hades_resident_scene.py` supersedes the retired `hades_scene_replay.py` adapter-dependent journey. | Fourteen disposable, shipped-Lua observations pass through the Swift Connect/status route. Independently check owner and visible scene, bilingual catalog and diagnostics, no stale chamber on an unnamed House, no effects from polling, and fresh ownership when another slot reuses the object ID. The connected-state fixture checks repeated mutating requests without a second submission. |
| `test_hades_cold_connect.py`, `hades_worker_recovery.py`, `test_hades_worker_mailbox_clock.py` and the embedded child in `test_hades_recovery.py` | Preserve unsupported-build refusal, first ready vs mere reply, confirmed vs unknown, reconnect, stale responses, speed reset and zero duplicate effects after replacement (#1492, #1497). Keep portable replay distinct from owned macOS/Rosetta runs. Retire LLDB-specific discovery assertions only with the corresponding consumer, not the failure behavior. |
| `test_hades_worker_catalog.py` calls `hades_worker_profiles.py` and `hades_worker_saves.py`. The synthetic SGB1 writer in `hades_save.py` is stdlib-only; comparison suites opt into `hades_save_comparison.py` separately. | Separate input construction from interpretation. Keep safe byte generators; verify preference migration, profile selection, hot Apply, interrupted writes, backup/restore and unchanged companion bytes against fixed independent inputs (#1498). Preserve rejected, accepted and uncertain outcomes separately. |
| `test_hades_save_error_presentation.py` passes three real Swift Save decode errors through the Host's Hades resolver in English and Simplified Chinese. The frontend and workbench peers use standalone Python. | Keep the independent localized Save errors and the frontend's sparse late-recovery reply. The macOS time-scale rendezvous still has legacy imports. |

### Hades Save provider and byte fixtures (#1527)

On Linux, `test_hades_worker_save_provider.py` checks eleven active-profile
markers for membership, editor variants and bilingual slot labels. On macOS,
`test_hades_worker_save_replay.py` reuses its native binary for the codec corpus.
Both invoke the independent oracle under `-I -S` with only the copied fixture
driver and synthetic writer. Twenty-two SGB1 inputs cover literal and match-based
LZ4, exact header-only edits, ordered Lua bytes after mutation, raw strings
and numeric bits, depth and size bounds, bad headers and checksums. Malformed
documents must emit their exact refusal and produce no edited copy. Hades
snapshot naming is Swift-only. The same portable provider entry now drives
Swift backup and live restore with the Hades manifest's actual membership rules.
It verifies the restored and previous-snapshot bytes for every owned file,
keeps the log untouched, and confirms no pending restore is left. This replaces
the legacy-only `test_hades_save_provider.py`; the legacy editor transaction
comparisons are separate.

The Swift editor progression and reward cases, run separately by
`test_hades_worker_save_replay.py` after a shared compile, check the written SGB1
header, checksum and complete decompressed Lua bytes without the Python backend (#1728).
The synthetic writer supplies the expected quest status, reward balances,
lifetime totals, permanent traits and companion ranks. The comparison preserves
duplicate and unknown entries and checks the current run stays untouched.

The typed-value and deep-details case now uses a stdlib wire oracle, not a
legacy workspace. The existing Swift Save replay also reads and applies those
same deep values through the worker and checks every decompressed Lua byte.
This retains duplicate physical keys, raw byte strings, negative zero, NaN
payloads, and the untouched source at depths 169 to 249.

Shared Hades consumers for #1528 (names under `tests/` and
`Modules/hades/tests/`, suffix `.py` omitted):

- `test_hades_cold_connect` uses independent receipt scenarios and checks the
  persisted unknown/confirmed journals directly. `test_hades_resident_scene`
  uses native Lua without a Python adapter. The existing Lua-only ownership,
  world, combat, fishing, projectile, effect and runtime cases use passive
  fixtures; the three Patroclus grant arguments are checked by the active
  Swift planner, with the native acquisitions still checked in Lua.
  Trove keeps its native eligibility/effect cases. The cold-connect fixture
  checks correlated chamber refusals and unresolved journals on the active
  Swift receipt path; the retired LLDB expression-text parser is no longer
  exercised.
- At `aba76ec4`, Hades I interrupted Apply and transaction cases used
  [the shared fixture](https://github.com/TeaganRicardo/MacGamingTrainer/blob/aba76ec42acd8b30ea9febc84fd8551d6a7c6223/tests/save_transaction_fixture.py). `test_hades_worker_save_replay.py` now also
  checks independent bilingual read-only scopes; the write, recovery, and
  race cases remain separate.
- The old Python mailbox and persistence helpers had no callers after #1802.
  Their removal does not replace or reschedule any current recovery test.
- Hades module contracts test the active Swift command flags and timeouts,
  every offline Save Editor route, supported-image metadata, and the staged
  Swift-only App. The retired adapter import and sidecar budget formulas are
  no longer Hades acceptance criteria. Other legacy contract comparisons are
  still tracked separately.
- Hades's old catalog and combat request parity checks use the active Swift
  catalog, grant planner and preferences worker. Fixed vectors preserve the
  complete catalog order, all historical preference versions, the original
  minimal v1 format, aliases and shortcuts, future bytes, lock-clearing and the
  valid/invalid Chaos and trait-use arguments. The native Lua combat cases run
  unchanged against the declared resident asset.
- `swift_test_compiler` can start a separate interpreter to derive the layout.
  Check `test_hades_{profile_shortcuts,run_log_watcher,save_editor_frontend,shortcut_semantics}`
  even though none imports a backend directly. Verify which call actually asks
  for layout; a compiler import alone is not evidence it did so.

The portable connected-state entry now constructs its own profile and resident
receipts. It keeps exact command and ACK traces, durable preferences and
shortcut separation, lock reconciliation, localized refusals, and recovery
without importing the retired Python adapters or starting Lua.

## Core and Reference exit checks (#1528)

The original table is historical. The Swift Reference tests now use explicit
wire, state, and byte assertions rather than an executable Python peer. Other
Core and game comparisons remain until their own coverage is migrated.

| Behavior retained | Independent check |
| --- | --- |
| Startup, malformed replies, late and mismatched IDs, missing or incomplete receipts | Run `test_backend_host_lifecycle.py` (client reliability, reply callbacks and session recovery) with just Swift Host sources, descriptor stub, receipt vectors, Reference command binding, compiler helper and `Tools/swift_module_layout.py`. Named cases share one build from `portable_runtime_core_module`, not the product layout subprocess, and launch separate processes with independent temporary roots. A worker exit after a disposable local write leaves an unknown result and does not replay the write or interrupt a held sibling read. |
| Large data, malformed JSONL, numeric types, duplicate request correlation | `test_reference_swift_worker.py` now hands the original raw controls to `worker_framing.py`. Two equal requests must yield separate file frames with identical reply bytes. This retains the transport assertions of `test_backend_file_framing.py` and the large-message case in `test_backend_host_lifecycle.py` independently of Python's file session. |
| Explicit null vs omission, unresolved receipt after replacement, one restore per new owner, no duplicate effect | [`test_reference_swift_worker.py`](../../../tests/test_reference_swift_worker.py) covers null vs omission. Linux Core runs [`test_reference_recovery_replay.py`](../../../tests/test_reference_recovery_replay.py), which reuses the [16-step Reference replay](../../development/headless-backend.md#synthetic-transition-replay) with a real Swift Reference worker and a synthetic target. It checks the lost receipt, unchanged journal and target bytes after a late reply and worker restart, independent peer state, one restore on target replacement and no second write on duplicate delivery. The retired restart test is no longer scheduled. |
| Versioned preferences, interrupted Save, refusal to overwrite unresolved data | [The portable Save test](../../../tests/test_swift_backend_save.py) runs `worker_storage.py` against a Swift probe. It seeds independent v1/v3 documents and checks both previous/future versions, recovery markers, originals and untouched siblings. It also consumes [the frozen Reference Save inputs](../../../tests/fixtures/reference_fixture/historical_reference_save/README.md); no old worker is launched. |
| Automatic backup retention | The same portable Save probe checks future-policy refusal and unchanged policy bytes, the verified floor with a staged restore pin, and a failed edit that must not evict older backups. The next verified edit prunes only the eligible older copy. The row describes the active Swift probe, not the former Python fault-injection harness. |
| Generic Save Editor refusal, recovery and stale replies | `test_core_save_editor_offline_macos.py` drives the SwiftUI editor with a stdlib-only peer. A changed target retains the draft; unresolved recovery blocks Apply but not editing or retargeting. Check the localized notices, discarded query, request sequence and verified readback. Keep `test_core_generic_save_editor_macos.py` for the real codec, disk and broader UI comparisons. |

The active framing and storage drivers live in `tests/fixtures/reference_fixture/`
and run with `-I -S`. The shared `worker_exchange` also runs from a copied
helper set with no Backend available under `-I -S`: the prebuilt Reference
worker round-trips a wide Unicode file payload twice, then returns a small
inline reply. Each response is checked and no payload file remains.
The project helper builds a Swift worker without copying `Backend/`. The
packaging witness removes its source checkout and checks the relocated worker's
hello, command receipts, duplicate responses and profile persistence. The Save
witness rejects a disposable installation after write, verifies rollback to
the original bytes, retries, and checks the checkpoint hash. The Host journey
uses fresh Swift processes to reopen and restore the checkpoint. Keep the
source-layout and static checks for their distinct tooling contracts.
The embedded Core Save manager and generic editor workers remain useful UI
comparisons; the native transaction tests do not replace their visual coverage.

At `aba76ec4`, Hades I’s interrupted Apply and transaction cases and Hades II’s
edit transaction used `save_transaction_fixture`. Hades II’s runtime recovery contract used
`lua_recovery_contract_helper`. The current module contract tests use
`module_contract_helpers` directly; their generated command checks use
`commands.json`. The old standalone helper test is retired.
[Cross-game isolation](../../../tests/test_cross_game_isolation.py) retains the
unscoped Swift storage negative control. The separate passive validator below
checks declared assets without the legacy tree; it is not the old
requested-root helper comparison.

### Passive module validation (#1728)

`test_passive_module_validation.py` copies the module declarations and build
inputs with only the passive validation tools. The validator runs under
`-I -B -S` with no top-level Backend; an invalid protocol declaration is
still refused. `test_core_module_packaging_contract.py` checks the generated
build version and manifest from a staged Swift worker after its source
checkout is removed. The stage holds neither a Python adapter nor a copy of
`Backend/`.

## Remaining handoffs

**Core/Reference (#1528).** The Reference adapter and its direct headless
scenarios no longer depend on the Python backend.
`test_backend_host_lifecycle.py` runs without Backend: the independent stdlib
peer emits the numbered, file-framed or malformed replies, while the Swift
Host owns request timeouts, cancellation, restart isolation and cleanup.
`test_swift_backend_save.py` keeps literal expected results for all 24 paired
draft/review operations. It independently writes a staged restore intent, then
uses the actual Swift worker to claim or cancel it. Recovery tests assert the
original bytes, exact path and hash, and monotonic resolution across restarts.
Localized command refusals run through the real Swift worker; catalog alias,
collision, and shortcut checks run against the Swift catalog. A Swift-only
manifest's localization scan reads its frontend, worker, and declared Lua
sources, not every file under the module root.

The macOS Save Manager retention journey uses the Swift Save worker and
an independent Reference transport fixture. It retains the UI assertions for
localized names, retention, interrupted restores, delayed replies and rename.
The generic macOS Save Editor uses an independent sample JSON codec on the
real Swift worker. Its write-target and rollback cases check the actual disk
contents and Core's retained original/recovery marker. The old mailbox test
still imports legacy Core helpers. Passing portable Core does not cover
these macOS UI or mailbox journeys or the game tests.

**Hades II (#1529, deferred).** The three test-helper-only candidates are
`test_offline_replay` via shared framing, `hades2_worker_connect` via
`hades2_adapter_fixture`, and `fixtures/speed_worker` via `prewarm_worker`.
Retain the scripted cases from #1483/#1519 and scoped #1521 recovery evidence:
generation and bilingual page invalidation, confirmed receipt vs failed readback,
lost acknowledgement and speed cleanup. Move physical Save key order and
unknown-field checks to independent fixtures. `test_hades2_feature_identity_parity`
loads modules dynamically; `test_hades2_stat_rule_parity` reads schema source
and `test_hades2_live_trait_management` reads catalog source. Preserve identity
and range expectations instead of deleting comparisons when files move.
Lua-only drivers can remain. Report gaps before #1509.

**Hades II physical Save codec (#1728).** `hades2_raw_corpus.py` is a stdlib-only fixture. The macOS test copies it
beside the compiled Swift codec and runs with `-I -S`. Seven hand-built
valid containers cover both header versions, named header fields and the
version-specific cosmetics slot, an empty root, 255 roots, and the exact
decoded-size limit. Twenty-three named refusals cover the
signature, checksum, size, LZ4, and Lua structure boundaries. The v17/v18
physical edit changes one number while preserving duplicate keys, binary
strings, negative zero, NaN payload bytes, other roots and unrelated header
fields. The separate legacy pass decodes the same generated corpus and
checks both Swift outputs; Python-authored edit comparisons still run.
This does not remove the Python adapter import from the outer test.

The [native-source refresh fixture](../../../Modules/hades2/tests/hades2_save_native_source_refresh.py)
counts real reads in the Swift Save-only worker. Warm searches reuse parsed
source evidence without reusing another save's observations. In-place edits,
replacement, membership changes and StoryReset verification refresh evidence;
each deliberate Detail still reads and hashes the selected files.

The [quest reward fixture](../../../Modules/hades2/tests/hades2_save_quest_rewards.py)
retains all 15 legacy cases in the same Swift worker. One browse captures the
authored sources once and uses only the requested reward-label language. Each
reward grant still verifies its own installed source bytes and checkpoint.

**Dead Cells (#1530).** Offline Save, settings, profiles, catalog and
Workshop coverage no longer imports the retired Python adapter. See the
[remaining Dead Cells imports](#remaining-dead-cells-legacy-imports-1530)
for the connected lifecycle, native contract tests and active tooling still
using those sources.

### Dead Cells independent offline contract (#1530)

`test_deadcells_worker_offline_contract.py` is a separate macOS entry. It
builds the Swift Host and Worker without top-level `Backend/`, stages declared
`appResources` instead of the Python runtime, and runs the independent
`fixtures/offline_contract.py` with `-I -S`, the binaries, manifest and data.
The build still inventories `Modules/deadcells/backend/` but the driver
receives no backend tree. This independent Host/Worker contract is unchanged
by retiring the Python Save provider. The standalone Save provider case
below verifies Steam Apply, reopened and checkpoint receipts against
independently authored bytes. The scheduled `test_deadcells_worker_offline`
uses the same Swift host and worker, not a Python adapter. Its 120 detached
replies (including one replay) retain the prior comparison for every setting,
boundary, refusal, profile and poll. `fixtures/offline_receipts.json` stores
the expected replies with complete desired states expressed as changes from
the preceding state. Only generated profile timestamps are stripped; the
hello version and metadata are checked against the current manifest.

| Legacy-backed coverage kept | Independent Swift Host assertion |
| --- | --- |
| Same-basename slot selection and automatic checkpoint | Distinguish local and two accounts, edit only the selected slot, verify the physical slot and opaque chunks, and open the pre-edit snapshot. |
| Settings retarget and disappeared account (#1605) | Keep the selected settings destination and draft after a cross-family refusal. Reject explicitly selected missing slot, options and preset, even with a local default. |
| Corrupt members, restore and checkpoint | Truncated members refuse. Denying write access to a later restore root leaves the damaged baseline intact; retry restores exact membership and bytes and preserves the damaged set in its checkpoint. |
| Swift whole-save backup membership | Only live slots, presets and options of this app in numeric Steam accounts are backed up; five lookalikes stay out. Restore rewrites exactly those four members, leaves the lookalikes alone and checkpoints the replaced bytes. |
| Interrupted-transaction ownership | A synthetic unresolved rollback claim survives worker restart, blocks Apply for the claimed Steam slot without replay, and permits writes to equal basenames in the local root and a different Steam account. Reinstating the captured bytes clears the block without deleting the claim or its capture. |
| Workshop ownership and precision (#1602) | Two input archive versions yield exact large integers and output bytes. A replay yields one folder, existing files stay unchanged, and a failed metadata write leaves neither an export nor staging. |
| Workshop rule composition and refusal (#1467, #1602, #1433) | One hand-computed export preserves exact mixed-width array values, adds across Int.max, clears only the selected low bits of both signed wide gates, and distinguishes explicit null, false and absent difficulty fields. Invalid nested null and re-clearing the exported fields refuse without a new folder or source change. |
| Workshop numeric operands (#1602) | With a wide integer first in the array, check both catalog entries and compare whole exports for exact doubling and binary64 halving, ties to even, the positive floor and offsets up to and beyond Int.max. Boolean scaling and fractional addition each refuse the whole request even alongside a valid edit. |
| Detached profile compatibility | Hand-authored historical partial profiles load with the old speed bounds normalized and originals unchanged. Three unknown versions, including versions larger than signed and unsigned machine integers, list their exact version and refuse load, overwrite and deletion. A Unicode schema-1 profile with shortcuts reloads after a fresh worker starts. Diagnostics count valid and future rows without treating a corrupt profile as available. |
| Data item descriptions and corrupt archive refusals | Resolve generated per-ID bilingual text from little- and big-endian MO catalogs. Check markup cleanup and shown-value rules, omit missing translations and excluded IDs, and distinguish missing assets from invalid bytes without writing the source. |
| `test_deadcells_backend` settings and profiles | Hand-written defaults for all 25 settings. A fresh worker accepts only a complete snapshot; partial, one-shot and wrong-type seeds and six bad edits refuse with their own error keys and leave the settings alone. Profiles save, reset, load and refuse a missing name. An unreadable profile refuses without replacing current settings or rewriting the file, then loads after repair. Diagnostics order and warning. |
| Swift Workshop catalog and export parity | The standalone passive case checks 49 results, including 18 complete archive hashes across two PAK layouts, plus exact destination collision and in-memory NaN refusal without a new file or source change. The independent offline Host checks cover request IDs, duplicate replay and interrupted export. |
| Independent Swift archive and catalog readers | `test_deadcells_offline_catalog` covers ranged exclusions, pinned blueprint and outfit rules, and corrupt archive refusal. Both Workshop suites now generate expected archive bytes independently of the backend. |

The independent Save receipt and profile checks remain in place. Item
descriptions, Workshop catalog and Workshop export use the Swift path.
The shared CastleDB parser is retained for other Python data readers.
This does not make the build legacy-free or cover post-#1359 connected
lifecycle and real-game acceptance needed for #1517.

### Dead Cells Save codec vectors (#1530)

`deadcells_save_vectors.py` builds slot and settings inputs with only the
stdlib and states each outcome by hand: exact refusal text, catalog rows, and
the edited chunk bytes or JSON. The `test_codec` case in the existing
`test_deadcells_worker_save_provider.py` entry replays it with `-I -S` against
the Swift codec probe. Tests that need independent slot bytes use this builder.

| Legacy-backed coverage kept | Independent codec assertion |
| --- | --- |
| `test_deadcells_binary_editor` codec cases | Widening keeps unknown chunks. A checkpoint edit rewrites both copies and keeps the scene suffix; profile edits leave both copies alone. Rune and Boss Cell order, hidden tier 0 and duplicate tiers. Refusals for unknown runes, tiers and blueprints, ordered pairs, bounds and checksums. |
| `test_deadcells_settings_codec` codec cases | Saved and current assist paths edit separately; unknown values survive. Type, range and unknown-field refusals. Malformed, duplicate, non-finite and unrecognized documents refuse. Each owned field accepts its upper bound. |
The codec and provider are separate named cases. They share the same
standalone Swift probe and use distinct temporary data. The provider case also
checks hot backup and restore receipts and the replaced bytes using a simulated
running state, without starting a game.

### Dead Cells Save provider (#1530)

The `test_provider` case runs `deadcells_editor_vectors.py` with `-I -S`
against the same Swift probe in a fresh home. Only the slot builder, manifest
and three JSON resources accompany the driver. No expected label or owner
comes from those resources.

| Existing assertion | Independent replay |
| --- | --- |
| Python provider selection and defaults | Exact 15 local and Steam identities, including leading zeros, and four default-source decisions. |
| Slot, options and preset queries in English and Simplified Chinese | Six complete pages, 52 rows: names, owners, values, bounds, operations, order and generation. Also test paging within a blueprint owner and searching a translated name or English alias in one domain. |
| Hot Apply, rollback and draft ownership | Check both checkpoint copies and all other slot bytes after decompression, options and retargeted preset contents. The same probe exercises failed verification recovery, target refusals and mixed-document eviction. |
| Staged Steam preset when the destination disappears | Extend the missing-source and settings-retarget cases to Apply. A missing destination clears the selection, not the draft. Returning the account alone cannot authorize a write. After reselection, Apply checkpoints the original target and preserves the draft’s wide integer without touching the source or same-named local preset. |

### Dead Cells Host ownership (#1518, #1530)

`test_deadcells_live_lifecycle_macos.py` runs the same Swift Host assertions
twice: `transitions` keeps the adapter comparison; `host-transitions` uses
handwritten, delayed replies from an isolated stdlib-only Python worker.
The occupied-admission case uses that same peer and rejects any live request.
The Host sees discovery choices change, retires the replaced slot's action
and keeps the backpack selected. Only the same-owner Gold edit (73) is sent.
Changes of profile, run and process exit discard drafts 74, 75 and 76; the
new run selects the remaining item and exit clears the observation.

Only the synthetic worker is independent of legacy imports. The build still
uses module metadata. Keep the existing receipt-loss tests: these Host
assertions do not cover uncertain delivery or the post-#1359 connected
Worker required for #1517.

### Dead Cells Save Editor refresh ownership (#1530)

`test_deadcells_save_refresh_macos.py` runs the production Save Editor
model with handwritten JSONL replies from isolated Python. Hold each reply
until the Host has queued a newer page or selected a different slot. The
existing draft survives a late refresh and is retired only when the
replacement source opens. The old callback cannot stage into the new slot
even with the same field ID and baseline generation. The fixture sees one
stage, both workspace closes and no Apply. This is a Host assertion, not a
codec, runtime connection or real-game check.

### Dead Cells offline picker catalog (#1723, #1530)

`test_deadcells_offline_catalog.py` projects generated CastleDB tables in
Swift with hand-authored expectations and no legacy imports. It covers
localized exits and repeat-link order, item, mutation, equipment and affix
choices, outfit/head compatibility, and the pinned ordinary blueprint
subset. The Linux fixture reads both PAK variants and both MO byte orders,
and refuses damaged assets. This is a read-only projection; the connected
adapter still owns its legacy catalog and is not replaced by this check.

### Dead Cells full live observation and catalog payload (#1723, #1530)

`test_deadcells_live_observation.py` decodes a complete 82-token Direct
receipt in Swift from hand-transcribed field bounds, kinds and editable
control metadata, then projects the catalog-backed observation with
localized exits, mutations, decorated equipment, compatible affixes, rune
and blueprint choices, spawn choices and wardrobe selections. It checks
the wardrobe owner cache, omitted Malaise and area counters, rejects
incomplete and malformed records, does not publish an unknown outcome as ready,
and verifies that five equipment slots retain the order of bilingual affix
choices while sharing one descriptor per affix. On macOS it also reads the catalog from
both PAK variants. No legacy backend module or live route is involved.

### Dead Cells live commands over Direct (#1723, #1530)

`test_deadcells_live_commands.py` runs the worker's live command controller
against a scripted Direct route with a hand-written overlay model and no
legacy imports. It covers every live command family's request packet,
readback, desired-settings sync and error code: scalar fields, ammunition,
preferences packing, disable, encounter, mutations, shop, runes, collector,
blueprint discovery, equipment level/quality/affix/reforge/legendary/spawn,
wardrobe and stale-run fencing. Synthetic reads also verify that counters are
absent until a profile loads, progression cannot be written, and area kills
stay read-only as rooms and biomes change. `test_deadcells_direct_session.py` drives the
same controller through the worker and the real Direct rendezvous against a
full 82-token receipt fixture on macOS.

### Remaining Dead Cells legacy imports (#1530)

At [`aba76ec4`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/aba76ec42acd8b30ea9febc84fd8551d6a7c6223)
and in the separate #1728 candidate above, five Dead Cells test or helper
files contain 14 direct imports. One more macOS entrypoint has seven imports
inside a generated child. Together these are four scheduled entries and two
support files:

| Coverage | Files with legacy imports |
| --- | --- |
| Connected Host lifecycle and transitions | `test_deadcells_live_lifecycle_macos.py` (embedded), `deadcells_live_fixture.py` and `deadcells_transitions_fixture.py` (helpers) |
| Native command, receipt and overlay contracts | `test_deadcells_direct_consumer.py`, `test_deadcells_direct_receipt.py`, `test_deadcells_direct_overlay.py` |

Three active developer tools also import legacy runtime fields:
`build_live_boot.py`, `collector_progress.py`, and
`discover_blueprint.py`. They are not offline fixtures.

Offline Save, settings, profiles, catalog, and Workshop are independent of
those imports. [#1871](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1871)
also moved both lifecycle recovery snapshots' expected defaults to the
independent fixture and verified them with the detached Swift worker. That
does not replace the connected lifecycle assertions or native contract tests.

## Reproduce the file list

Run from the repository root with Python 3.11 or newer. Replace the revision
with `2cb75af21a632021d540494d0aef8e93e83590af` for the baseline.
Output lists path, role, first matching class, imported backend names and
resolved local edges. Summary columns follow the table.

Direct means absolute AST imports at any depth. Embedded counts additional
files with line-leading import text, including generated fixture source.
The graph follows unique local module stems to a fixed point, first to matching
test files, then to tools importing the backend. Two explicit layout edges
represent possible subprocess paths through `Tools/product_support.py` and
`module_support.py`. This is static triage: branches may be conditional,
dynamic names and source reads need inspection, and `other` is not a clean-run
certificate. Confirm the replacement suite and its children without legacy
imports on Linux and scoped macOS before removing old assertions.

```sh
python3 - f0d98b09573ea218ac5c67546fc6c29582ff373d <<'PY'
import ast, collections, io, re, subprocess, sys, tarfile
from pathlib import PurePosixPath as Path

archive = subprocess.check_output(["git", "archive", sys.argv[1], "Modules", "tests", "Tools"])
with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
    src = {m.name: tar.extractfile(m).read().decode("utf-8") for m in tar
           if m.isfile() and m.name.endswith(".py")
           and {"tests", "tools", "Tools"}.intersection(Path(m.name).parts)}
tests = {p for p in src if "tests" in Path(p).parts}
entries = {p for p in tests if re.fullmatch(r"(Modules/[^/]+/)?tests/test_[^/]+\.py", p)}
index = collections.defaultdict(set)
for p in src:
    index[Path(p).stem].add(p)

roots, edges = {}, {}
for p, source in src.items():
    names = set()
    for n in ast.walk(ast.parse(source, filename=p)):
        if isinstance(n, ast.Import):
            names.update(a.name for a in n.names)
        elif isinstance(n, ast.ImportFrom) and n.module and not n.level:
            names.add(n.module)
    roots[p] = sorted(s for s in names if s.split(".")[0] in {"core", "games", "debugger"})
    edges[p] = set()
    for s in names:
        hits = index[s.split(".")[-1]]
        if len(hits) == 1:
            edges[p].update(hits)

def closure(seeds):
    reached = set(seeds)
    while True:
        more = {p for p in src if edges[p] & reached} - reached
        if not more:
            return reached & tests
        reached.update(more)

direct = {p for p in tests if roots[p]}
embedded = {p for p in tests - direct
            if re.search(r"(?m)^\s*(from|import)\s+(core|games|debugger)\b", src[p])}
base = direct | embedded
tools = {p for p in src.keys() - tests if roots[p]}
via_test = closure(base) - base
via_tool = closure(base | tools) - base - via_test
edges["tests/swift_test_compiler.py"].add("Tools/product_support.py")
edges["tests/reference_module_project.py"].add("Tools/product_support.py")
layout = closure(base | tools) - base - via_test - via_tool
groups = dict(direct=direct, embedded=embedded, helper=via_test, tool=via_tool, layout=layout)
for p in sorted(tests):
    kind = next((k for k, paths in groups.items() if p in paths), "other")
    print(p, "entry" if p in entries else "helper", kind, *roots[p], *sorted(edges[p]))
for name in ("tests/", "Modules/hades/", "Modules/hades2/", "Modules/deadcells/", ""):
    paths = {p for p in tests if p.startswith(name)}
    print(name or "total", len(paths), len(paths & entries),
          len(paths & direct), len(paths & embedded),
          sum(len(src[p].splitlines()) for p in paths & base),
          len(paths & via_test), len(paths & via_tool), len(paths & layout))
PY
```
