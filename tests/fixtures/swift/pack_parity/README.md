# Mounted production pack parity (#2232, part of #2077)

The shared four-pack driver is `tests/stage5_pack_parity.py`. It is not a discovered CI entry. During staged production parity, the existing bundled App and old native test entrances remain in place. A bundled declaration with a workbench also builds its independent verified pack in the existing pack-candidate job. The driver mounts those exact candidates in the Core-only test host, without rebuilding their Workers. Dead Cells runs first in the single-pack scenarios, then the remaining selected packs; a complete selection also mounts all four together. The native completion marker must be present for every actual mounted scope. Only after this proof may the old frontends and equivalent test bodies be retired. The production App and release workflow remain bundled until final cutover.

The candidate job must collect exactly one `MGT_ARTIFACT_RESULT` line per planned module, from the existing `prepare_release_artifact.sh` output, and pass the same native verifier used by that step:

```sh
python3 tests/stage5_pack_parity.py --receipts "$receipt_log" \
  --candidate-dir "$RUNNER_TEMP/pack-candidates" --selected "$PACKS_JSON" --verifier "$verifier"
```

Use the existing native fixture runner profile and Python setup for that job. The receipt, current source version/revision, ZIP byte count, SHA-256 sidecar, extracted pack identity and sealed file hashes must agree before any scenario mounts. This is an actual candidate test, not another build mode.

Each production module owns exactly one `Modules/<id>/tests/pack_parity/<Owner>PackParity.swift` with an `@MainActor enum <Owner>PackParity: MountedPackParityOwner { static func run(_ journey: MountedPackParity) throws }`. The actual production manifest inventory selects the owners and requires at least the four current modules, with no game-name allowlist in a shared Core test. The driver generates the test executable’s registry from those owner types; it does not change the static production build graph. Additional Swift source files in the same owner folder are included once in the shared executable; put relocated legacy journey assertions there so both adapters call the same body until activation. A module may also provide `prepare.py` with `prepare(home: Path, module: Path, pack: Path)` to prepare its actual disposable save/catalog state, not patch the verified pack. A `verify(home: Path, module: Path, pack: Path)` function in the same file runs after native success and quit, allowing the existing independent data/Save byte oracle to remain part of the same job. No owner may import a legacy frontend. The driver accepts the existing verified candidate ZIP receipts from the production build step and compiles real Core exactly once, never a Worker. A full selection mounts each of the four packs alone in a separate isolated HOME, then mounts all four together in a fifth isolated HOME with copies of the same verified signed pack artifacts and the same executable. A scoped candidate selection mounts only the selected packs individually. Every installed copy is verified after fixture preparation; no scenario skips an owner or consumes another scenario’s data. Each owner runs its actual assertions and post-journey byte oracle in both its singleton and combined installation. Distinct provisional watchdog receipts measure the scenarios inside the existing CI job; no additional CI entry or runner is needed. Leave the Worker available and no unconfirmed writes or protected tool windows at the end; shared quit exercises the actual coordinator. The generic native control lookup refuses ambiguous matches instead of operating on the wrong mounted page. The shared journey’s single in-memory defaults owner is exposed; an owner may implement `prepareDefaults(_ defaults: UserDefaults)` to seed its own released namespace before installation begins, otherwise the protocol’s default does nothing. Selection verifies the existing page visibility owners.

## Assertion ownership / relocation

Do not replace a live, delayed, or failure-path assertion with a detached-pack
success case. The four-pack mount can replace the repeated frontend-only
compilation and UI traversal once the same assertions are run against the
declared page. Keep the driver's platform and independent byte/oracle checks.

| Legacy entry/body | Replacement and what remains |
| --- | --- |
| Hades `test_hades_workbench_availability.py` / `HadesWorkbenchAvailability.swift` | The Hades owner mounts the real card inventory, lock placement, scoped readiness/navigation and localized Worker receipts. Keep the exact changing-Hero/read-only-vs-editable readback, rarity/room/boon/resource samples and scoped command admission until the new journey exercises them. |
| Hades `test_hades_frontend.py` / `HadesFrontend.swift` + `HadesSaveEditorUI.swift`; `test_hades_save_error_presentation.py` | Move connection/boot/lifecycle and speed receipt/shortcut cases to mounted declared Core with the same simulated backend. A real Save workspace model/read/apply proof does not replace mouse/focus, typed sheet, close/discard prompt, source/target and localized failure controls. Preserve those native cases through the Core Save window. |
| Hades II `test_hades2_model_flow.py` + panel journeys; `test_hades2_workbench_percent_ui.py` | Mount the declared runtime panels and actual speed/value editing. Keep the stale generation/run/trait/instance and exact action-parameter checks, held read/reply and field rendering/selection/precision assertions; drive them through the declared receipt model before removing old UI. |
| Hades II `test_hades2_save_journeys_macos.py` | The existing entry mixes real native container/replay and mounted Swift player journeys. Preserve the independent Python decoder and all native Save cases; relocate only the old frontend player/advanced/entity interactions to the common UI. Keep `SaveCoreEditorJourney.swift` including typed query redaction, actual detail and source/target stability. |
| Dead Cells `test_deadcells_worker_offline_contract.py` / `DeadCellsPackJourney.swift` | The module's shared `DeadCellsPackAssertions.swift` body is reused by the old adapter and the four-pack owner; after activation remove just the duplicate wrapper/invocation. Keep the original portable Worker and the post-journey independent HXS decoder (`prepare.py.verify`). |
| Dead Cells `test_deadcells_model_flow.py`, `test_deadcells_live_lifecycle_macos.py`, `test_deadcells_save_refresh_macos.py` | Migrate actual linked lock/queued settings, management and Workshop controls. Retain the live owner/held observation/multiplier/exit receipt and two-workspace stale query/no Apply/source-change assertions, plus loaded Workshop, using synthetic process/receipt fixtures against Core; detached Save or Workshop success does not cover them. |
| Dave `test_dave_the_diver_model.py`, `test_dave_the_diver_workbench.py` | Move the native card and shortcut/management cases, including held hidden-page callbacks and item identity/late-update filtering. Keep the real Worker synthetic Steam/runtime process, launch/attach/reconnect and Save ownership contracts. Retain Linux numeric XCTest and readback coverage while migrating the old frontend preference sources. |

For Hades I/Hades II/Dead Cells/Dave, the portable workbench-percent/catalog
gates intentionally use legacy frontend declarations or generated bindings
today; point their numeric inventory, value-domain, exact wire/readback and
localized search tests at the real new declarations and Worker-owned metadata.
Keep the native portions on macOS and the portable cases on Linux. The old
Hades II global shortcut migration fixtures
(`test_hades2_shortcut_semantics.py`, `test_hades2_schema_migrations.py`) remain
the proof of a trusted product cutover from supported released layouts; a
third-party Pack must not gain arbitrary global-defaults permissions (#2230).
The Hades I and Dead Cells scoped legacy overrides migrate through the actual
four-pack install. Backend Save replay, native C/Lua, Direct/Rosetta, Worker
cache/transport, source identity and game-specific selection remain independent.

### Shared build and unknown-module contracts

An empty `app.json.modules` must mean the existing default Core-only product,
not no product tests. During final cutover:

- Keep static `Package.swift` Core/Host and independent dev Worker products.
  Remove the obsolete bundled frontend targets; do not reintroduce environment
  or manifest-dependent graph selection. In `test_build_input_contract.py`,
  derive the dev Worker set from actual production manifests, replace the old
  two-bundled-Worker batch check with independently built pack Workers and
  compare each isolated output; keep actual build modes, command/codegen,
  ABI/version and cache negative controls. An empty loop or indexing the old
  first bundled game cannot verify the new product.
- In `test_cross_game_isolation.py`, `test_core_module_packaging_contract.py`,
  `test_host_module_resources.py`, module contract drivers, binding generator
  and localization/numeric validation, replace source-form bundled-frontend
  expectations with Core-only product composition and actual independent Pack
  declaration/Worker/resource identity and ownership. Preserve rejection of
  malformed manifests, duplicate IDs/paths, sibling payload and import/storage
  leaks, exact binding/command metadata and both locales. Test the actual
  installed independent resources, rather than treating zero bundled
  resources as proof of all four.
- Keep `test_delivered_archive_macos.py` malformed, signature, slice and
  verified archive controls; validate the actual Core-only default ZIP and
  each independently produced pack instead of synthesizing a legacy
  single-game App for production. Keep the current native pack archive /
  lifecycle journey for unknown and incompatible pack IDs and releases.
- #2192: the actual Reference pack `DeclaredPackJourney` and
  `PackLifecycleJourney` cover unknown-ID installation, version/update,
  signature/resource admission, localized offline readback, rollback and
  pinned Worker ownership. These replace only corresponding legacy Reference
  frontend assertions. Neither four known games nor a successful pack install
  proves all `test_reference_template.py` portable XCTest/SaveProbe,
  `test_reference_fixture_session_integration.py`, `test_reference_swift_worker.py`,
  `test_reference_module_save_editor.py`, or
  `test_multi_game_context_state.py` behaviors. Keep a minimal executable
  unknown-game Worker, reusable native Save fixtures, independent checkout
  development/cache tests, host session and outcome-recovery tests. Relocate
  hidden-page retained contexts and late callbacks, quit drain/suspend/no new
  requests, activation wakeups and dormant quit-reset to actual Core/Pack
  contexts before retiring the Reference SwiftUI frontend.
- Keep `test_host_presentation_macos.py`, `test_core_host_lifecycle_macos.py`,
  mounted shared Save manager/editor/offline journeys and NativeSpeedPreview
  (bilingual return-to-original zero-write) unless an equivalent real Core
  interaction covers each assertion. No synthetic success status or new
  independent Mac CI entry is an acceptable replacement.

No old frontend fixture is retired by the dormant driver alone; the final
activation change must identify the actual replacement assertion for each
removed entry/body and verify that Linux/Mac coverage and CI budgets are
preserved.

This is an offline native mounted parity test. Signed/downloaded distinct Core application launch, real games/Rosetta, publisher trust and notarization remain separate release or owner evidence.
