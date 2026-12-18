# Backend test dependencies before the Hades switch

Inventory for #1526 under #1525, at `f0d98b09573ea218ac5c67546fc6c29582ff373d`.
A Swift test can still require the old Python implementation before its first
assertion. Start with Hades and its shared helpers, not a rewrite of the Python
test drivers. No test or product selection changes here.

## Phase 5.3 closeout (#1729)

The following hosted evidence is pinned through `145d25fc`. The shipped Swift Apps and the Swift Reference
template do not include a Python worker or an LLDB payload. The Reference C
mailbox is synthetic; these checks are not a real-game qualification.

| Landed work | Evidence |
| --- | --- |
| Swift product signing and runtime asset ownership | [#1854](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1854) (`6c30074c`); [macOS App check](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50323812218). |
| Swift-only Reference, Headless Host tooling and strict delivered ZIP verification | [#1855](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1855) (`2406bc82`); [Linux](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50325796821) and [macOS, including Core/Reference and the signed archive](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50325796804). |
| Independent Hades I/II Save and connected-state fixtures; Dead Cells offline and Swift host-flow fixtures | [#1856](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1856) (`48daaed6`) and [#1857](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1857) (`145d25fc`); [Hades macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50326359598) and [Dead Cells macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50337647707). |

At integration revision `9178836d`, all three shipping modules declare their
commands in `commands.json`; none declares a Python adapter, backend source
directory or Save provider. Packaging stages declared resources and does not
create the old `Contents/Resources/Backend/MODULE_LAYOUT` marker. The local
staging comparison covered all eight module selections without the old Python
trees. The unified selection preserved bytes and permissions for its 28
non-manifest resources. This is staging evidence, not a new signed-App run.

The top-level `Backend/` and three game `backend/` source trees still
contain historical Python implementation used by comparison tests. No
non-Python assets remain under `Modules/*/backend/`. The Hades Lua scripts
and symbol tables are sourced from each module's `runtime/` directory;
their `backend/…` destinations are paths inside the built App, not source
paths. The Reference module has no Python backend. `Sources/Backend/` is
the active Swift worker.

[#1727](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1727)
tracks the manifest and packaging changes; [#1728](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1728)
tracks the remaining callers, assets and physical source deletion. The CI
planner already routes active source and fixture paths.
[#1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) is
complete for the [historical measured baseline](../../development/worker-loop.md).
Shard weights are estimates, not pass criteria; refresh them from
representative successful post-cleanup shards, not from queue or cancellation
times. The hosted checks above establish behavior, not new timing baselines.

Of the predecessor trackers listed in #1729, #1499, #1509 and #1530 remain
open. The merged fixture replacements do not close their remaining scope.
[#1729](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1729) and
its parent [#1718](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1718)
stay open while the remaining cleanup is tracked. The inventory below is
historical where it cites earlier revisions or superseded controls.

## Active removal inventory at `716b7da3` (#1728)

This is a source inventory, not a hosted-run receipt or a deletion list. In
`tests/`, `Tools/`, and each module's `tests/` and `tools/`, the tracked Python
files have **49 absolute AST imports** of `core`, `games` or `debugger`, counted
once per importing file, plus **one additional executable embedded import**
in `Modules/deadcells/tests/test_deadcells_live_lifecycle_macos.py`. The old
checkout comparison is already inside the 49, not a fifty-first file.

| Owner | AST + embedded only | Directly discovered Linux / macOS entries |
| --- | ---: | ---: |
| Core tests | 4 + 0 | 0 / 1 |
| Hades | 10 + 0 | 3 / 3 |
| Hades II | 27 + 0 | 11 / 3 |
| Dead Cells | 8 + 1 | 3 / 1 |
| Total | **49 + 1** | **17 / 8** |

The 25 direct entries use the existing `Tools/test_platform.py` tracked-name
discovery and literal `MGT_PLATFORM` declarations. The other 25 are helpers,
tools or opt-in evidence, not 25 additional CI entries. At least one more
macOS CI entry reaches this set indirectly; its own file is not in the 50.

### Keep until equivalent, independent evidence exists

- **Core:** `test_mailbox_rendezvous_macos.py` still owns accepted-versus-unknown
  receipts, late receipts and restart isolation. `lua_recovery_contract_helper.py`
  still has the Hades II recovery-contract caller. Neither is replaced by
  Reference transport success alone.
- **Hades:** keep the boon and occurrence controls, the rendezvous, Rosetta
  and worker-catalog entries, and the separate Direct session entry. The
  legacy `test_hades_save_workspace.py` still deliberately exercises an
  unconfigured adapter's unavailable refusal with no arguments and a diagnostic;
  a configured Swift Save fixture is not that case.
- **Hades II:** retain worker reads, Direct attach/time-warp and the action, cast,
  combat, mutation-outcome, nullable, content-identity, recovery, scene-owner,
  schema, vital-lock and non-durable-world entries. Their owner transitions,
  omitted-versus-null fields, localized rejections, recovery/readback and durable
  state need their own replacement receipts, not the offline Save matrix.
- **Dead Cells:** keep Direct consumer, receipt and overlay checks and the
  lifecycle entry. The latter still has an adapter comparison branch alongside
  the independent Host branch. Keep unique receipt/owner assertions and the
  fixture/tool users until that branch is replaced or explicitly retired.

### Indirect, opt-in and non-dependency paths

- **CI via helper:** `test_hades_direct_session.py` imports
  `fixtures/hades_direct.py`, which imports `hades_lua_fixture.py`. The
  macOS entrypoint remains dependent even though it has no direct legacy
  import. `test_hades_worker_catalog.py` also calls `hades_worker_recovery.py`.
- **CI via child or lazy branch:** `test_hades2_worker_reads.py` runs
  `hades2_session_contract.py`; its Python comparison mode starts
  `fixtures/hades2_recorded_reads.py`. The same entry calls the scan, owned
  mailbox and recovery oracle helpers. Keep the differential's read,
  scene and refusal assertions; the separate Swift mode does not prove that
  deleting the Python branch preserves them. The Dead Cells lifecycle's
  embedded comparison reaches both its live and transitions fixtures.
  The portable [Hades II observation entry](../../../Modules/hades2/tests/test_hades2_worker_observation.py)
  now checks the independent read-only subset with the shipping receipt
  router, observation and text projection: byte-identical replay, conflicting
  ID refusal, inherited bilingual names and descriptions, retained rows,
  explicit null and new-generation refresh. The main RecordedReads matrix
  shares the independent replay/conflict assertions. Python no longer receives
  the stateless conflict request; it still receives the replay to preserve the
  following observation's baseline. The other 18 replies, scene comparison
  and recovery/owner cases keep their existing oracle. The text inputs and
  scope in the portable entry are authored fixtures, not evidence for live
  owner lookup, installed-source watching or lost transport acknowledgements.
- **Opt-in, not CI discovery:** `Tools/run_backend.py` selects the offline
  registry lazily; `Tools/offline_replay.py` routes its Hades II replay to
  `replay_journey.py`. Ordinary Reference smoke/Save scenarios do not use
  that branch. Keep the Hades II profiling and speed/prewarm script paths,
  the historical `measure.py` → `survival.py` journey, and the overlay
  validator/tool chain as separately owned evidence. `hades2_offline_rollback.py`
  uses the explicit pre-switch checkout, not this tree's `Backend/`, for its
  old worker. Keep that comparison even when this tree's legacy code goes.
- **Dormant at this pin, since removed:** [#1802](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1802)
  removed both Hades games' control-publication failure entrypoints, the only
  callers of the shared legacy control fixture. The helper cleanup removes
  no discovered entrypoint and does not claim replacement of those assertions.
- **Not legacy imports:** the `games` strings in `test_cross_game_isolation.py`
  are source text for deliberately rejected synthetic modules, not a load of
  the retired tree. Packaging/layout checks that mention `Backend` or a
  staged `backend/` destination are separate contracts; preserve required
  Lua/data assets and archive checks without treating path text as an import.

The older snapshot follows unchanged.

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
| The former `hades_worker_saves.py` checks independently drive the real Swift Save codec and Host in `test_hades_worker_save_replay.py`. | The codec, ordinary and Advanced editing, archived source selection, historical snapshot format, hot restore, detached corruption recovery and exact byte/inventory checks no longer need a legacy backend or a game install. |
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

The Hades I catch/objective record case executes 36 Save requests and checks
the checkpoint inventory's bytes, sizes and hashes plus the full decompressed
edited Lua. The ordinary-page case compares 22 complete English/Chinese query
results against a fixed historical workspace, including all 236 rows and pages
extended to preserve an owner's group. Both fixtures run without importing
the retired implementation; other Hades I Save comparisons still use it.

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
- The former Hades recovery and control-failure entrypoints are historical.
  Current recovery coverage must still distinguish durable unknown outcomes
  after restart, explicit clears and no resend.
- `hades_worker_profiles` drives the Swift worker through historical schemas
  and checks each reply and on-disk document against independent fixed data.
  Invalid-version requests must leave the original bytes unchanged. Hades II
  uses the same receipt checker with its own expected data.
  The Swift Save replay checks interrupted Apply and verified recovery copies,
  including non-replay after a failed rollback in a fresh worker.
- Hades module contracts test the active Swift command flags and timeouts,
  every offline Save Editor route, supported-image metadata, and the staged
  Swift-only App. The retired adapter import and sidecar budget formulas are
  no longer Hades acceptance criteria. Other legacy contract comparisons are
  still tracked separately.
- Hades's catalog and combat contracts use the active Swift catalog, grant
  planner and preferences worker. The existing macOS Host entry checks the
  detached catalog, large reply replay, reused request ID, explicit nulls and
  the moved package in an isolated interpreter without the Python adapter.
  Successful catalog reads and the profile roster in mixed batches also use
  fixed expectations. Nine no-owner diagnostic/observation batches now check
  complete Host replies and unchanged settings against passive historical
  vectors. Independent no-target recovery keeps the absent, pending, confirmed
  and invalid journal states, immutable disk bytes, and restart/replay semantics.
  Selected-target diagnostics and session recovery retain their own differential
  checks. Fixed vectors preserve the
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
| Explicit null vs omission, unresolved receipt after replacement, one restore per new owner, no duplicate effect | `test_development_worker_restart.py` → `worker_recovery.py` checks exact replies, journal bytes and synthetic effect counts across fresh workers; it also covers a late receipt in the original worker, a normal refusal without a disk write, and an independent live peer root. Keep `reference_replay.py` and the headless runner as differential tooling, not as the oracle. |
| Versioned preferences, interrupted Save, refusal to overwrite unresolved data | `test_swift_backend_state.py` and `test_swift_backend_save.py` → `worker_storage.py` seed independent v1/v3 documents and assert upgrade, preservation, recovery marker, original backup and untouched sibling bytes after both abrupt loss and rollback failure. |
| Automatic backup retention | The same portable Save probe checks future-policy refusal and unchanged policy bytes, the verified floor with a staged restore pin, and a failed edit that must not evict older backups. The next verified edit prunes only the eligible older copy. The Python retention and fault-injection cases remain. |
| Generic Save Editor refusal, recovery and stale replies | `test_core_save_editor_offline_macos.py` drives the SwiftUI editor with a stdlib-only peer. A changed target retains the draft; unresolved recovery blocks Apply but not editing or retargeting. Check the localized notices, discarded query, request sequence and verified readback. Keep `test_core_generic_save_editor_macos.py` for the real codec, disk and broader UI comparisons. |

The three prebuilt Python drivers above live in `tests/fixtures/reference_fixture/`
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

Among the comparison helpers, `lua_recovery_contract_helper.py` is still used
by `test_hades2_runtime_recovery_contract.py`. The declared Core macOS
`test_mailbox_rendezvous_macos.py` remains independently scheduled.
The Hades I Save runner now verifies workspace, pinned
source, recovery and actual file transactions in Swift against disposable slots.
The old workspace entry retains only the unavailable error from opening an
unbound Python adapter. That is not a Swift wire contract: Swift requires a
configured Save service before it starts the request router.
The three module contract tests check generated command contracts
without a historical module adapter, and the Reference command-budget audit
uses independent expected metadata. Static consumers use
`module_contract_helpers` without loading a retired backend.

### Passive module validation (#1728)

`test_passive_module_validation.py` copies the module declarations and build
inputs with only the passive validation tools. The validator runs under
`-I -B -S` without the top-level Backend, any game backend directory, or
any module test fixture. An invalid protocol declaration is still refused. `test_core_module_packaging_contract.py` checks the generated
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

**Hades II (#1529).** Preserve the scripted cases from #1483/#1519 and
scoped #1521 recovery evidence: generation and bilingual page invalidation,
confirmed receipt vs failed readback, lost acknowledgement and speed cleanup.
At `716b7da3`, `test_offline_replay`, `test_hades2_feature_identity_parity`
and `test_hades2_stat_rule_parity` are historical names, not scheduled paths.
`hades2_worker_connect` uses scripted Swift replies without the old adapter
fixture. `test_hades2_live_trait_management` remains a discovered entry and reads
Swift catalog and Lua sources, not the old Python catalog. The speed-worker comparison is
still opt-in through `prewarm_worker`; see the active inventory above.

**Hades II physical Save codec (#1728).** `hades2_raw_corpus.py` is a stdlib-only fixture. The macOS test copies it
beside the compiled Swift codec and runs with `-I -S`. Seven hand-built
valid containers cover both header versions, named header fields and the
version-specific cosmetics slot, an empty root, 255 roots, and the exact
decoded-size limit. Twenty-three named refusals cover the
signature, checksum, size, LZ4, and Lua structure boundaries. The v17/v18
physical edit changes one number while preserving duplicate keys, binary
strings, negative zero, NaN payload bytes, other roots and unrelated header
fields. At `716b7da3`, `test_hades2_worker_save_replay.py` compiles the
Swift codec, runs the independent corpus against it, and separately checks
installed-source evidence. It no longer loads the retired Python adapter;
the earlier legacy differential is historical.

**Hades II Save requests and player journeys (#1728).** The macOS
[Save journeys](../../../Modules/hades2/tests/test_hades2_save_journeys_macos.py)
exercise the shipping Swift Save router, codec and file transactions against
authored slots, not a running game. Independent checks cover all 13 Save
commands, pinned sources, pending edits, hot/cold Apply, recovery backups
and source-verified dialogue reset. The original four AppKit journeys still
exercise editor, advanced, record and container actions and inspect on-disk
results. The [entity workspace](../../../Modules/hades2/tests/hades2_save_entity_workspace.py)
checks paging, per-entity edits, bilingual queries and verified NPC grouping.
[Field meanings](../../../Modules/hades2/tests/hades2_save_field_meanings.py)
exercise localized interaction and objective labels, physical write identity,
and unknown fields that must remain available only in Advanced.
The [history projection](../../../Modules/hades2/tests/hades2_save_history.py)
checks owner-local pages, bilingual history search, stored zero versus absence,
malformed and duplicate owners, and unchanged slot bytes after cancelling.
A compiled History probe counts physical TraitCache visits for a selected
Run Result across both fixture sizes. It stays at zero; a mixed selection
visits only the explicitly requested trait owner. The
[history scaling fixture](../../../Modules/hades2/tests/hades2_save_history_scaling.py)
counts physical Lua visits for rows, entity query, exact lookup, Detail, Stage
and Review across both size axes, with the former 2.2x + 100 bounds. It also
checks literal bilingual identities, ambiguous owners and reopened sources.
The [last legacy history case](https://github.com/TeaganRicardo/MacGamingTrainer/blob/048c1d8343f37e9a22c307e480e17099f733e47c/tests/test_hades2_save_history_scaling.py#L142-L158)
mutated the same internal Python Lua table after staging. That assertion is
retired: [#551](https://github.com/TeaganRicardo/MacGamingTrainer/pull/551)
defined a fixed source, and [#1466](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1466)
explicitly preserves the captured source after disk replacement. Swift
checks that an existing Review remains pinned, reopening refuses newly
ambiguous owners, and successful Apply preserves the newer target bytes in
its backup, rotates the baseline, rejects the old generation and reviews
subsequent edits against the committed value. The independent
[history mutations](../../../Modules/hades2/tests/hades2_save_history_mutations.py)
exercise typed current and lifetime changes and verify the complete saved
Lua payload and header. The
[quest lifecycle](../../../Modules/hades2/tests/hades2_save_quest_workflow.py)
checks source conditions, duplicate record owners and the stored completion
flag linked to a quest status change; it does not infer future game eligibility.
The [reward transactions](../../../Modules/hades2/tests/hades2_save_quest_rewards.py)
verify the grant, its linked balances, refusal of overlapping edits, the chosen
target and its displaced bytes. One authored-source capture serves all rewards
in a query; reward labels are requested once, in the displayed language.
[Gift transactions](../../../Modules/hades2/tests/hades2_save_gift_transactions.py)
keep item quantities, per-resource totals, ordered events and the current run
separate, including duplicate owners and missing-total reconstruction.
The [portable Swift provider](../../../Modules/hades2/tests/test_hades2_worker_save_provider.py)
keeps the 112-field pagination case in the Linux lane.
The [native-source refresh](../../../Modules/hades2/tests/hades2_save_native_source_refresh.py)
fixture counts actual file reads: unchanged typeahead reuses the parsed sources,
file replacement or membership changes refresh them, and each explicit Detail
rereads the sources. The index is independent of the selected save workspace.
The [investigation journey](../../../Modules/hades2/tests/hades2_save_investigation.py)
checks bilingual source evidence, page output and projection counts, refusal
reasons from the write owner, and recorded-to-absent state after a real Apply.

**Dead Cells (#1530, deferred).** `test_deadcells_{air_jump,legendary,traversal}`
borrow a builder from `test_deadcells_head_selector`, which no longer imports
runtime fields. Keep independent test data builders. The extra embedded match is
`test_deadcells_live_lifecycle_macos`; keep #1518's late refresh and run
ownership assertions, not obsolete transport details. Compare connected cases
against post-#1359 behavior. #1522 covers corrupt members, not disappearing
sources, hot retarget or interrupted transactions. Carry those, account choice,
Workshop output ownership and exact large integers into #1517's evidence.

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

`test_deadcells_head_selector` and `test_deadcells_equipment_quality` now
state the wire inputs their patchers take (wardrobe operations 141 and 145, a
20-byte request header and the slot order). They and the three tests that
borrow the head-selector builder load no backend module.

The detached contract no longer needs the Python adapter. The ranged-weapon
and blueprint discovery cases run against the Swift catalog, and the standalone
Swift Workshop fixture covers collision and NaN refusals. The old implementation
could not produce the post-decode profile-listing error, so it has no parity vector.

Module command checks use `commands.json` and verify the generated Swift
bindings, admission flags and timeouts. The detached model-flow journey compares
the compiled Swift catalog with 38 independently stored UI rows. It verifies
all 25 defaults and the three aliased keys in profiles written by the shipping worker.

Remaining backend imports include the connected lifecycle fixture and its
transition model, command-mailbox and Direct receipt/overlay cases, and host
tools that still consume the runtime field definitions.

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
