# Shipped Python footprint before the last worker switch

**Dead Cells is the only remaining product consumer of Python** at [`5b4491cd`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/5b4491cd8e9a5f6ed10fe99165bfd2185bcc0141).
In that historical build, the [adapter at that revision](https://github.com/TeaganRicardo/MacGamingTrainer/blob/5b4491cd8e9a5f6ed10fe99165bfd2185bcc0141/Modules/deadcells/backend/adapter.py)
handled Save Editor queries, Workshop catalog reads and exports; its [Save provider](https://github.com/TeaganRicardo/MacGamingTrainer/blob/5b4491cd8e9a5f6ed10fe99165bfd2185bcc0141/Modules/deadcells/backend/save_provider.py)
selected backup members. The selection table and archive measurements below apply
to those revisions, not current product dependencies. The legacy Python backend itself was subsequently retired in #1728 / #1944.

## Which builds need it?

These are **selection results**, not seven measured archives. On arm64, run
`python3 Tools/product_support.py SELECTION` and inspect `swiftWorkerIDs`, `pythonModuleIDs`
and `modules[].backend.files`. The product and three standalone selections give:

| Selection | Swift workers | Python modules |
| --- | --- | --- |
| `all` | hades2, hades | deadcells |
| `hades` | hades | none |
| `hades2` | hades2 | none |
| `deadcells` | none | deadcells |

The three pair selections give the same rule: `hades,hades2` needs no Python;
`hades,deadcells` and `hades2,deadcells` each need it once. None selects `lldbPython`.
[Selection](../../../Tools/product_support.py) filters the Hades modules to data and declared scripts.
The [packager](../../../Tools/package_app.py) includes the shared Python backend only for a nonempty
`pythonModuleIDs`. An adapter name in a manifest is not proof of a packaged Python adapter:
build-time command generation and the [test inventory](backend-test-inventory.md) are separate.

## Measured unified archives

On 2026-12-15 the GitHub SHA-256 digests matched both downloads. Both extracted arm64 Apps
passed `codesign --verify --deep --strict` (ad hoc). ZIP integrity and every non-directory member
were checked against the extracted bytes or symlink target. The candidate uses the same selection
and staging inputs as `5b4491cd`, **not** the same Host binary.

| Source | Included games | App payload (bytes) | Delivered ZIP (bytes) | Python payload (bytes) | Python compressed (bytes) |
| --- | --- | ---: | ---: | ---: | ---: |
| [v0.5.1](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.5.1) · `808ca4a4` | Hades I, II | 91,899,140 | 34,175,280 | 74,980,035 | 28,416,419 |
| [CI candidate](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934) · `bb2fbf5a` | Hades I, II, Dead Cells | 105,029,617 | 38,964,076 | 75,285,902 | 28,552,764 |

The candidate's Python directory accounts for **73.3% of the download**, not predicted savings.
The release has a different game set. Neither archive is the historical 385 MiB build from
[#1373](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1373). Do not subtract that older debugger
footprint again or infer memory use from these bytes.

| Candidate component under `Contents/` | Payload (bytes) | Compressed members (bytes) |
| --- | ---: | ---: |
| `Resources/Python/arm64/bin/python3.15` | 20,422,768 | 8,400,121 |
| `Resources/Python/arm64/lib/libpython3.15.dylib` | 20,340,592 | 8,379,413 |
| `Resources/Python/arm64/lib/python3.15/`, including site-packages | 24,101,581 | 8,383,844 |
| Tcl/Tk families under `Resources/Python/arm64/lib/` | 7,841,638 | 2,831,795 |
| Remaining `Resources/Python/` | 2,579,323 | 557,591 |
| `MacOS/` | 14,928,416 | 4,143,755 |
| `Helpers/hades-worker` | 2,063,840 | 795,865 |
| `Helpers/hades2-worker` | 3,242,944 | 1,286,060 |
| `Resources/Backend/` | 993,678 | 338,317 |
| `Resources/Modules/hades/` | 4,828,774 | 1,189,481 |
| `Resources/Modules/hades2/` | 1,209,446 | 347,823 |
| `Resources/Modules/deadcells/` | 546,866 | 227,142 |
| Remaining App files | 1,929,751 | 1,396,225 |

Outside `Resources/Python/`, count 35 source and 24 bytecode files in `Backend/` and 19 source
and 14 bytecode files in the Dead Cells module. Neither Hades module contains either kind.
Do not classify all of `Backend/` as Python: it also contains a shared native library and its license.

### Relocated Hades II diagnostic archive

On 2026-12-15, a clean local build of [`993fa2a3`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/993fa2a3ab1d89c9a8ddc9b8798c13871a8060ee)
on arm64 macOS 27.0.1 (26A434), Swift 6.4.2 and SDK 27.2 produced this **ad-hoc signed
diagnostic build, not a release or notarized build**. Its `hades2-signed.zip` was
5,846,286 bytes with SHA-256 `6e3dc3ff9980720e82590282eee2e107fede4ff0d5c70fd1a56d2a011adb9dce`.
No hosted runner was used. This identifies the measured archive; a new build need not produce
the same ZIP bytes.

Build with `MGT_BUILD_OUTPUT_DIR="$scratch/dist" ./build.sh hades2` in a clean checkout, then run
`python3 Tools/verify_module_build.py hades2 --dist-dir "$scratch/dist" --archive "$scratch/hades2-signed.zip" --probe-local-workers`.
Extract the ZIP again with `ditto -x -k`, move the extracted directory to a path with spaces and
non-ASCII characters outside the checkout, and run `codesign --verify --deep --strict` on the moved App.
The archive had 22 payload files matching the extracted tree and bytes, and 37 separate
AppleDouble metadata members. The packaged selection and active game were both `hades2`;
its manifest matched the source, and its only worker was `Contents/Helpers/hades2-worker`.
There was no `Resources/Python/`, `Backend/core/server.py`, `libpython`, `.py` or `.pyc` in that App.

The [Save fixture generator](../../../Modules/hades2/tests/fixtures/hades2_save.py) supplied
`document(20, "main")` and `document(30, "checkpoint")` as `Profile2.sav` and `Profile2_Temp.sav`,
respectively, in the Hades II Save root under a disposable home. The `activeProfile` marker
named `Profile2`; its version marker `Profile2.v.sav` was newer than `Profile2.sav`.
A third slot was generated with `document(91, "checksum")` and the first checksum byte
at offset 4 flipped. [The local JSONL harness](../../../Tools/headless_worker.py) ran
only the packaged worker and passed it the packaged module manifest. The sandbox explicitly
denied reads from the build checkout and original output directory, denied network access,
and allowed only that worker executable. With the same rules and only the executable
exception changed, a separate read probe was denied access to the checkout's `AGENTS.md`
but could read the relocated manifest. The full Save sequence then passed in the worker
sandbox. Python generated the input and drove the test **outside** the App.

| Offline receipt | Verified result |
| --- | --- |
| `hello` | Hades II, Host protocol 6 and module protocol 25. |
| Inventory, default open, resources query | `Profile2_Temp.sav` selected, source hash matched that file; `resource:MetaCurrency` was 30. |
| Explicit main open and resources query | `Profile2.sav` selected, source hash matched that file; the same field was 20. |
| Explicit missing slot or bad checksum | Both refused with `invalid_request`, presentation key `host.backend.error.invalidRequest`, diagnostic “Missing or unsupported source.” These two causes are not distinguished. |
| Reopen the valid checkpoint and close | Same source hash and value 30; clean close and worker exit. All five input files were byte-identical. |

This proves a signed, relocated standalone **worker** can read Save data without bundled Python.
It does not cover the Host UI, Apply/restore, Dead Cells Workshop, or a separate Mac without Xcode.

### Relocated Hades I diagnostic archive

A separate Hades-only build from [`946c3a34`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/946c3a34ecb1ce2ac6e01a03c6252cfe21fc92d7)
on the same arm64 build Mac produced this **local ad-hoc signed diagnostic ZIP, not a release
or notarized build**. `hades-signed.zip` was 5,963,119 bytes with SHA-256
`25cc9c5e23ed04aedfe2ef90123d01e87136d2a3889ae475bc44611908df25a5`.

Repeat the archive and relocation steps above with selection `hades`. On two fresh relocations,
strict signature verification passed and the 22 payload entries matched the extracted paths and
bytes; the ZIP also included 33 AppleDouble metadata entries. The selected and active module was
`hades` only. The copied module manifest matched source, and `Contents/Helpers/hades-worker` was
the only worker. The App contained no `Resources/Python/`, `Backend/core/server.py`, `libpython`,
`.py` or `.pyc`. Under the same restricted read probe, the checkout's `AGENTS.md` was denied
and the relocated manifest was readable.

Use [`hades_save.build_save`](../../../Modules/hades/tests/fixtures/hades_save.py) to create
`Profile1.sav` with Darkness 43 and `Profile1_Temp.sav` with 53. In the disposable Hades Save root,
write `activeProfile` as `SGB1` plus `sized("Profile1")`, give `Profile1.v.sav` a timestamp one
nanosecond newer than the main save, and add synthetic `.ctrls` and `.sjson` companions. Generate
`Profile3.sav` with Darkness 91 and flip the checksum byte at offset 4. Use the same JSONL harness
but read Darkness with `save_editor_detail` and entry ID `resource:MetaPoints`.

| Offline receipt | Verified result |
| --- | --- |
| `hello` | Hades I, Host protocol 6 and module protocol 10. |
| Inventory, default open, detail | Selected `Profile1_Temp.sav`; its SHA-256 matched and the typed number was 53. |
| Explicit main open and detail | `Profile1.sav` SHA-256 matched and the typed number was 43. |
| Open nonexistent `Profile99.sav` | `save_editor_invalid`; `hades.saveEditor.error.operationFailed`; “Missing or unsupported source.” |
| Open bad-checksum `Profile3.sav` | `save_editor_invalid`; `hades.saveEditor.error.checksumMismatch`; “Checksum mismatch”. |
| Reopen checkpoint and close | Same hash and 53; clean close and worker exit. All seven input files were byte-identical. |

This checks the standalone Hades I worker and read-only Save path; it does not cover Host UI,
Apply/restore, installed games, or a separate Mac without Xcode. Python ran only as the external
fixture generator and harness. No hosted runner was used for these measurements.

### Repeat on the next signed build

1. Compare the ZIP hashes below with `shasum -a 256`. For Actions, extract the outer artifact first;
   measure the enclosed `MacGamingTrainer.zip`, not the transport wrapper.
2. Sum `zipfile.ZipInfo.file_size` and `compress_size` for non-directory entries by the paths above,
   including stored symlink targets once. For Tcl/Tk take immediate names starting with
   `tcl`, `tk`, `itcl`, `thread` or `libtcl`. This measures logical bytes, not allocated blocks.
   Headers, directories and other ZIP overhead add 686,644 bytes to the candidate's compressed sum.
3. After [the Dead Cells switch](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1517),
   compare the **same selections** and count the replacement worker. On a trusted local build of
   each selection, run `python3 Tools/verify_module_build.py SELECTION --archive /tmp/SELECTION.zip --probe-local-workers`.
   This writes a new archive from `dist/`; it is not a probe for downloaded Apps.
   Recheck offline Save and Workshop, [Hades I](../../../Modules/hades/evidence/management-parity.md)
   and [Hades II](../../../Modules/hades2/evidence/offline-release-rollback.md) rollback, clean-machine
   dependencies, startup, memory and latency separately. This inventory does not qualify those checks.

| File | SHA-256 |
| --- | --- |
| v0.5.1 release ZIP | `2f7bc8ada7571b4b44394364afa4a044ff5fc3656f75a904a22b4d9fd8f807f0` |
| Actions artifact 16908807934 | `86f96afd192fcd0bcce67398842fe09e05c2776ab5628885092869f762252f66` |
| Candidate App ZIP inside the artifact | `2f6dadd185d4a69510d92fb157c104683bdb2d0841c9af40971192f8e07d1502` |
