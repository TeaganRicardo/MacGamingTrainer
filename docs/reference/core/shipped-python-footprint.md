# Shipped Python footprint before the last worker switch

**Dead Cells is the only remaining product consumer of Python** at [`5b4491cd`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/5b4491cd8e9a5f6ed10fe99165bfd2185bcc0141).
Even with no game running, the shipped [adapter](../../../Modules/deadcells/backend/adapter.py)
handles Save Editor queries, Workshop catalog reads and exports; the [Save provider](../../../Modules/deadcells/backend/save_provider.py)
selects backup members. Passing offline Swift tests is not a shipping switch.
Keep the interpreter until the selected worker replaces these routes as well as the other adapter operations.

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
