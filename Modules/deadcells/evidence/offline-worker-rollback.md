# Dead Cells offline worker rollback

The prior packaged Python worker could reopen a version-1 profile, a Steam
checkpoint edited by Swift, and the pre-edit snapshot written by Swift. No
preference or profile migration was needed in this test. This is **not** a
shipping cutover or a real-game result. [#1517](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1517)
remains open.

## Builds

- **Python:** [unified CI artifact 16908807934](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934)
  at `bb2fbf5ad66ffd6b430f9e183e3a840b8bea1af0`. The downloaded Actions
  archive matched SHA-256 `86f96afd192fcd0bcce67398842fe09e05c2776ab5628885092869f762252f66`.
  It contains Dead Cells with its Python adapter. The published v0.5.1 does
  not contain Dead Cells and is not a rollback package for the module.
- **Swift:** locally packaged Dead Cells-only diagnostic built from
  `f086d5bde32bbe1f1bd11d966011c9b1439608a4`. The sole local source change was
  `buildRequirements.swiftWorker: true` in the diagnostic checkout's module
  manifest, followed by `./build.sh --swift-worker deadcells deadcells`.
  The standard verifier confirmed the package includes the Swift worker and
  no Python runtime. This manifest change is **not** proposed for main.

Both packages passed `codesign --verify --deep --strict` on arm64 macOS
27.0.1. The ad-hoc Host CDHashes were
`0fc2fc360c6e7605ccd54cee03eb328a4bd8f15e` (Python) and
`d54ce2dadb42c0950c24f2469aeea21b20095f5e` (Swift).

## Observed offline behavior

Ran the two packaged workers via the JSONL file channel, sequentially in one
temporary home: Python → Swift → Python, 31 requests. The command list
contained only detached settings, profiles, Save Editor, and Workshop
operations. Game, debugger and Host UI were not launched.

| Surface | Result |
| --- | --- |
| Detached settings | Each freshly started worker showed the default speed (1.0). Explicitly passing the last acknowledged settings to `restore_desired` restored 1.75 on Swift and 2.25 on Python. Neither worker created a `desired-state.json` file. This was explicit handoff, not automatic restoration across App launches. |
| Profiles | Swift listed and loaded the Python-created `旧档 Legacy` profile, including its shortcut. Python later listed both profiles and loaded the Swift-created `新档 Swift` profile with its distinct shortcut and speed. Both files stayed in `deadcells/profiles/` with schema 1 and each stayed byte-identical after cross-reading. |
| Save Editor | Both workers opened the explicitly selected Steam account `003` slot, not the same-basename local slot. Swift staged 875 → 321 Gold without changing disk, then applied it to both copies of that slot's checkpoint. Python reopened the updated slot and returned 321. It also reopened Swift's pre-edit snapshot, matched the original SHA-256 and offered no default write target. The local sibling was unchanged. |
| Workshop | All three export runs produced byte-identical `res.pak` and `settings.json` files in separate directories. Each doubled 9,223,372,036,854,775,809 exactly to 18,446,744,073,709,551,618. The source archive remained byte-identical. |

To repeat the data checks, use
[`deadcells_save_vectors.slot(active_scene=True)`](../tests/deadcells_save_vectors.py)
for the Steam slot, a same-basename local slot with a different checkpoint,
and [`offline_contract.pak(content, 1)`](../tests/fixtures/offline_contract.py)
for a synthetic Workshop archive containing a single `heroLife` field. Use one
worker at a time and hash the input archive, local sibling, profile files and
original Steam slot before cross-reading or writes.

This does not verify a pending receipt, cross-worker live ownership,
reconnect, same-Host coexistence, clean-Mac operation, or parity against the
post-#1359 transport. Do not use this evidence to switch the shipping worker,
retry an uncertain action, or close #1517.

## Package check at 9cdb6150

Two ad-hoc signed arm64 macOS 26.0+ diagnostic ZIPs were built from the same
source revision with SDK 27.2. Neither was published.

| Selection | Download bytes | SHA-256 |
| --- | ---: | --- |
| Declared Dead Cells (Python) | 34,743,728 | `87d561276ac0e8c2acb1269477c438a62f780c41e7d3b96400af02455383c30a` |
| Isolated offline Swift diagnostic | 4,401,268 | `393fc2b6653df5f00a740d64b5e544f9a7f90e43971c8ae9165ddf27d53037ab` |

Both passed verification after extraction and answered `hello` with the
expected identities. The Swift diagnostic also passed `--require-python-free`:
no interpreter, Python adapter sources or bytecode were packaged, and the Host,
worker and declared native library had no Python Mach-O load dependency. The
normal package passed without the flag. With the flag, verification refused it
before overwriting the existing ZIP and the ZIP's SHA-256 was unchanged.
`all` and both pairs that include Dead Cells also still declare Python.

To reproduce, build the normal package with `./build.sh deadcells`. For the
positive control, use a separate disposable checkout, declare `swiftWorker:
true` in the Dead Cells manifest there only, and run
`./build.sh --swift-worker deadcells deadcells`. Use distinct output directories.
Run `python3 Tools/verify_module_build.py deadcells --dist-dir DIST --archive ZIP --linked-sdk 27.2 --probe-local-workers`
with the pinned build interpreter. Add `--require-python-free` to require an
interpreter-free selection, scan the whole extracted bundle for Python files
and check the declared Mach-O load dependencies. A re-signed control ZIP
with a Python script hidden inside a localization folder is refused in this mode.
The flag does not change selection or package contents.

The 31-request offline rollback above passed again using these workers. The
Swift worker was extracted to a path with spaces and Chinese characters and
run in a temporary home, with reads from the checkout and original build
output denied, network denied, and only that worker executable allowed.
This is not a live migration, a clean-Mac test or a size prediction for the
unified release. [#1373](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1373)
and [#1517](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1517) remain open.
