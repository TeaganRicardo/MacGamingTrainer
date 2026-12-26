# MacGamingTrainer

MacGamingTrainer is a native macOS trainer host with game-specific modules. The unified App built from this branch includes **Hades II**, **Hades**, **Dead Cells**, and **DAVE THE DIVER**, selected from the left sidebar. Switching the displayed game keeps other game contexts connected, with their pending operations and tool windows intact. Only the displayed trainer responds to global shortcuts.

## Download and system requirements

Download the App ZIP and its SHA-256 file from [GitHub Releases](https://github.com/TeaganRicardo/MacGamingTrainer/releases). Check the ZIP against that release's checksum before extracting it.

| Package | Mac requirements | Included games |
| --- | --- | --- |
| Published [v0.6.1 (build 12)](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.6.1) | Apple silicon, macOS 26.0 or later | Hades, Hades II, Dead Cells, DAVE THE DIVER |
| Builds from current source | Apple silicon, macOS 26.0 or later ([build manifest](app.json)) | Hades, Hades II, Dead Cells, DAVE THE DIVER |

The module notes below describe the current source build, which can be newer than the published ZIP. CI artifacts are test builds, not Releases, even if they display the same version and build number. Xcode and Lua in the build instructions are for building from source, not for opening an extracted App. Rosetta is needed for Intel game builds, not to open the arm64 App.

## Hades II

Build the standalone App with `./build.sh hades2`. The Hades II module uses the Swift worker and Direct in both the standalone and unified Apps. The standalone App ships no Python runtime or LLDB client. Python remains in test and maintenance tooling only. The unified App also ships no Python runtime or LLDB client.

On Apple silicon, run Prepare once on the supported Hades II build so the game executable permits local Direct attachment, then launch from Steam or the trainer and connect. A new game process needs a first connection; a healthy session reconnects to the existing mailbox. Restart Hades II after an unknown outcome. See the [runtime checks and limitations](Modules/hades2/evidence/direct-runtime.md) for what has been verified on disposable targets.

## Hades I

Build the standalone App with `./build.sh hades`. The Hades module uses the Swift worker and Direct in both the standalone and unified Apps. The standalone App ships no Python runtime or LLDB client. Python remains in test and maintenance tooling only. The unified App also ships no Python runtime or LLDB client.

On Apple silicon the Intel game requires Rosetta. Open Hades from Steam or the trainer and connect to the supported build. A new game process needs a first connection. A healthy session can reconnect to the existing mailbox. Restart Hades after an unknown outcome. See the [runtime checks and limitations](Modules/hades/evidence/direct-runtime.md) for what has been verified on disposable targets.

## Dead Cells

Build the standalone App with `./build.sh deadcells`. The Dead Cells module uses the Swift worker and Direct in both the standalone and unified Apps, so both the standalone App and the unified App ship no Python runtime or LLDB client. Python remains in test and maintenance tooling only.

On Apple silicon the Intel game requires Rosetta. Open Dead Cells from Steam or the trainer and connect to the supported build; once you are in a run, live controls become available. A new game process needs a first connection, and a healthy session can reconnect to the existing mailbox. Restart Dead Cells after an unknown outcome. Before connecting you can configure desired settings, edit saves, and open Workshop Export. The installed game files stay unchanged.

## DAVE THE DIVER

The unified App and the standalone build (`./build.sh dave_the_diver`) use the Swift worker and Direct for the [supported ARM64 Steam build](Modules/dave_the_diver/module.json). Connection requires the game's compatible debug signature, not a previous MGT Prepare action. If the game lacks that signature, use Prepare Debug Signature while it is stopped. An already attachable game can connect regardless of whether Steam, Finder, or MGT launched it. Diving and restaurant controls become available in their respective scenes on the next confirmed observation.

Disable All releases switches and numeric locks. Completed catches and one-time edits may persist in game saves. Close the game before restoring its files or restoring a save. See [connection and recovery](Modules/dave_the_diver/evidence/native-direct.md) and [gameplay checks](Modules/dave_the_diver/evidence/v1.0.6.790.mac-27054572/acceptance.md).

## Build

Requirements:

- the macOS version declared by `minimumMacOS` in `app.json`;
- Xcode or Command Line Tools for Swift/native builds;
- Lua 5.2 for checking the bundled runtime scripts;
- Rosetta for the Intel macOS editions of Hades and Dead Cells on Apple Silicon.

Build the unified App with:

```bash
chmod +x build.sh
./build.sh
```

If Lua 5.2 is missing, run `bash Tools/ci_prerequisites/lua52.sh` and set `MGT_LUA52` to the resulting `src/lua` executable under `/tmp/ci-prerequisites`.

Use `./build.sh --core-only` to build the empty Host without bundled game modules or Workers.

The bundled module list is declared in `app.json`; `Info.plist` owns the product version and build identity. `./build.sh <game-id>` produces an isolated diagnostic App for module verification. Hades includes live combat/resource, trait/effect, room/world and management controls, Profiles, diagnostics, and an offline semantic Save Editor with explicit source/target selection. Automated checks cover the implementation. Each module's `module.json` declares its supported game build.

The packaged app is written under `dist/`; the exact path is printed by the build script. For a repository in a cloud-synced directory, use `MGT_BUILD_OUTPUT_DIR=/absolute/local/path ./build.sh` to keep the signed App on a local filesystem.

### Swift Package Manager

Open the static `Package.swift` in Xcode, or use `swift build` with Swift 6.1 or newer on macOS to build the default Host and game targets for development. The signed product is built by `build.sh`; both unified and diagnostic builds use one compiler path and include only indexed sources from the selected modules. Use `--typecheck` for a check without linking or publishing. No shipping build mode needs Python.

```bash
./build.sh                       # unified signed App
./build.sh hades                 # isolated single-game App
./build.sh --core-only           # no game targets
python3 tests/test_reference_template.py  # independent, offline Linux/macOS Reference XCTest suite
```

For a standalone Worker, use the same native builders without building the Host:

```bash
bash Tools/build_swift_worker.sh hades --output /tmp/hades-worker
bash Tools/build_swift_worker.sh hades --development --output /tmp/hades-dev-worker
```

The ordinary command uses the same native compiler as the packaged Worker, including in a module-only export. The development command keeps per-file incremental objects in the checkout. `./build.sh --development-worker <game-id>` builds the opt-in development Host, which uses the native incremental command and private runtime snapshots. See the [development loop](docs/development/worker-loop.md) and [Reference example](ContractFixtures/reference_module/README.md#rebuild-one-development-worker).


## Repository guide

- `Sources/Core/` — shared Host, runtime, input, UI, and optional Save infrastructure.
- `Modules/<id>/frontend/` — game-owned state and presentation for `hades`, `hades2`, `deadcells`, and `dave_the_diver`.
- `Sources/Backend/` — shared Swift worker, persistence, Save, and Direct infrastructure.
- `Native/CommandMailbox/` — shared native mailbox contract.
- `Modules/hades/runtime/` and `Modules/hades2/runtime/` — module-owned scripts and symbol data mapped to their packaged destinations by each manifest.
- `Modules/<id>/worker/` — each module’s Swift Worker, live controls, and Save capabilities.
- `Modules/<id>/native/` — module-owned native libraries declared by its manifest.
- `ContractFixtures/reference_module/` — Swift starter template and executable offline module contract.
- `ContractFixtures/reference_pack/` — the smallest pack with a [declared workbench](docs/development/game-pack-workbench.md), used to test Core without a game.
- `Modules/<id>/evidence/` — each game’s research, coverage data, incident records and supported-build evidence.
- `Modules/<id>/tools/` — module-owned tools, including catalog and code generators where applicable.
- `Tools/` and `tests/` — build, validation, and executable contracts.
- `docs/` — shared platform standards, the supported-build runbook and Core references.

## Development

See [AGENTS.md](AGENTS.md) for the development guide: what agents can do, ownership, versions, guarantees, and how to verify and merge.
