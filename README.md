# MacGamingTrainer

[中文说明](docs/README.zh-CN.md)

Mac Gaming Trainer is a Mac app with live cheats, a save editor and save backups for single-player games. You download the App once, then add a module for each game you want.

You need a Mac with Apple silicon, macOS 26 or later, and the game's Mac version from Steam.

## Download

**1. The App:** [download Mac Gaming Trainer 0.7.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/latest)

**2. A module for each game you play:**

| Game | Module | Game version it supports |
| --- | --- | --- |
| Hades II | [Version 1.0.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades2-v1.0.2) | 143476 (Steam build 25481925) |
| Hades | [Version 1.0.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades-v1.0.2) | Steam build 10929685 |
| Dead Cells | [Version 1.0.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-deadcells-v1.0.2) | Steam build 23762174 |
| DAVE THE DIVER | [Version 1.0.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-dave_the_diver-v1.0.2) | v1.0.6.790.mac (Steam build 27054572) |
| Lies of P | [Version 1.1.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-lies_of_p-v1.1.2) | 1.14.0 (Steam build 25227444) |
| Demonic Mahjong | [Version 1.0.1](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-demonic_mahjong-v1.0.1) | 0.2.75 (Steam build 26865333) |
| Vampire Survivors | [Version 1.0.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-vampire_survivors-v1.0.0) | 1.17.129 (Steam build 27500607) |

Each link opens a page. Under Assets, take the file that ends in `.zip`. You do not need the `.sha256` file.

A module can only connect to the game version in the table. To see yours, right-click the game in Steam, choose Properties, then Updates, and look for the Build ID. Save backups need no connection, so you can still make them with another version. The save editor may not open that version's saves.

## Install

1. Open the App's ZIP and move **Mac Gaming Trainer** to your Applications folder.
2. Open it. macOS stops it the first time: see [If macOS blocks the App](#if-macos-blocks-the-app).
3. Open a module's ZIP. Drop the folder that comes out, such as `hades2.pack`, on the App window. Do not drop the ZIP itself.
4. Choose the game in the sidebar, start the game and connect.

Some games need one more step:

- **Hades II, DAVE THE DIVER, Lies of P, Demonic Mahjong and Vampire Survivors:** if the App asks you to prepare the game, quit the game and choose **Prepare Debug Signature** under Game Management. This re-signs the game's program file so that the App can connect, and keeps a backup of the original. You may have to do it again after a game update.
- **Hades and Dead Cells:** these are Intel games, so your Mac needs Rosetta. macOS offers to install it when you first open such a game.

## If macOS blocks the App

The App is not registered with Apple, so macOS cannot check it and stops it the first time. Continue only if you downloaded it from this repository's [Releases page](https://github.com/TeaganRicardo/MacGamingTrainer/releases).

1. Open the App once and close the warning. Do not move the App to the Trash.
2. Within an hour, open System Settings, choose Privacy & Security and scroll down to Security.
3. Choose Open, then Open Anyway, and enter your password.

Apple explains this in [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).

Each module has its own small program, and macOS may stop that one too. Its name ends in `-worker`. Allow it the same way, then quit and reopen the App. We have not yet confirmed this step on a clean Mac. If it does not work for you, please [open an issue](https://github.com/TeaganRicardo/MacGamingTrainer/issues).

## Update

- **The App:** quit it, then replace it in Applications with the new one.
- **A module:** drop the new folder on the App window. If the game is still using the old one, the App says what it is waiting for.

Your settings, profiles and backups are kept. If a module needs a newer App, update the App first.

## Check a download (optional)

Each ZIP has a `.sha256` file beside it. Put both in the same folder, then run this in Terminal from that folder, with the ZIP's real name:

```bash
shasum -a 256 -c NAME.zip.sha256
```

It prints `OK` when the file is complete and unchanged.

## For developers

Everything below is about building and maintaining the App and its modules. A module is called a pack here, and the App without modules is called Core.

Packs and Core are released independently, and Core stays the repository's latest release. The App and packs are ad-hoc signed, not Developer ID notarized, and locally copied CI artifacts do not prove a clean downloaded first start. For the 0.6.1 migration, keep a copy of your previous data and App before replacing it.

Core and packs ship Swift/native Workers only, with no Python runtime or LLDB client. Python remains in test and maintenance tooling. CI artifacts are test builds, not Releases, even if they display the same version and build number. Xcode and Lua in the build instructions are for building from source, not for opening an extracted App. Rosetta is needed for Intel game builds, not to open the arm64 App.

An unconfirmed game change is never blindly repeated. The trainer retains its original evidence and keeps independently available operations usable. Disconnect and Disable All remain available for local release or clearing enable settings, even if game-side cleanup cannot be confirmed. Restart a game when its actual connection or affected operation requires it, not merely because a previous change is uncertain.

### Release history

The first independent Core and five Pack releases remain available for historical compatibility.

| Product | First independent release tag |
| --- | --- |
| Core App | [v0.7.0 (build 13)](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.7.0) |
| Hades II | [pack-hades2-v1.0.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades2-v1.0.0) |
| Hades | [pack-hades-v1.0.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades-v1.0.0) |
| Dead Cells | [pack-deadcells-v1.0.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-deadcells-v1.0.0) |
| DAVE THE DIVER | [pack-dave_the_diver-v1.0.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-dave_the_diver-v1.0.0) |
| Lies of P | [pack-lies_of_p-v1.1.0](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-lies_of_p-v1.1.0) |

The earlier [v0.6.1 build 12](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.6.1) is a separate historical App with four games bundled and cannot install the new standalone Packs.

## Hades II

Build and install the Hades II pack from `Modules/hades2`. It uses the Swift Worker and Direct.

On Apple silicon, run Prepare once on the supported Hades II build so the game executable permits local Direct attachment, then launch from Steam or the trainer and connect. A new game process needs a first connection; a healthy session reconnects to the existing mailbox. See the [runtime checks and limitations](Modules/hades2/evidence/direct-runtime.md) for what has been verified on disposable targets.

## Hades I

Build and install the Hades pack from `Modules/hades`. It uses the Swift Worker and Direct.

On Apple silicon the Intel game requires Rosetta. Open Hades from Steam or the trainer and connect to the supported build. A new game process needs a first connection. A healthy session can reconnect to the existing mailbox. See the [runtime checks and limitations](Modules/hades/evidence/direct-runtime.md) for what has been verified on disposable targets.

## Dead Cells

Build and install the Dead Cells pack from `Modules/deadcells`. It uses the Swift Worker and Direct.

On Apple silicon the Intel game requires Rosetta. Open Dead Cells from Steam or the trainer and connect to the supported build; once you are in a run, live controls become available. A new game process needs a first connection, and a healthy session can reconnect to the existing mailbox. Before connecting you can configure desired settings and edit saves. The installed game files stay unchanged.

## DAVE THE DIVER

The DAVE THE DIVER pack uses the Swift Worker and Direct for the [supported ARM64 Steam build](Modules/dave_the_diver/module.json). Connection requires the game's compatible debug signature, not a previous MGT Prepare action. If the game lacks that signature, use Prepare Debug Signature while it is stopped. An already attachable game can connect regardless of whether Steam, Finder, or MGT launched it. Diving and restaurant controls become available in their respective scenes on the next confirmed observation.

Disable All releases switches and numeric locks. Completed catches and one-time edits may persist in game saves. Close the game before restoring its files or restoring a save. See [connection and recovery](Modules/dave_the_diver/evidence/native-direct.md) and [gameplay checks](Modules/dave_the_diver/evidence/v1.0.6.790.mac-27054572/acceptance.md).

## Lies of P

The independent Lies of P pack supports the native arm64 Steam build declared in [module.json](Modules/lies_of_p/module.json) (1.14.0, Steam build 25227444). Connect to a compatible game; if its executable signature prevents attachment, use Prepare while the game is stopped. Save editing uses the Pack's own GVAS data and stopped-game ownership. See the [supported-build evidence](Modules/lies_of_p/evidence/1.14.0-25227444/README.md) for what has actually been verified.

## Demonic Mahjong

The independent Demonic Mahjong pack supports the native arm64 Steam build declared in [module.json](Modules/demonic_mahjong/module.json) (0.2.75, Steam build 26865333). Connect to a compatible game; if its executable signature prevents attachment, use Prepare while the game is stopped. Offline Save editing targets the Steam JSON slots with stopped-game ownership, and reusable preferences (guards, multipliers, and game speed) can be configured before connecting. See the [supported-build evidence](Modules/demonic_mahjong/evidence/0.2.75-26865333/identity.md) and [feature inventory](Modules/demonic_mahjong/evidence/functions.md) for scope and verification boundaries.

## Vampire Survivors

The independent Vampire Survivors pack supports the native arm64 Steam build declared in [module.json](Modules/vampire_survivors/module.json) (1.17.129, Steam build 27500607), in local play. Connect to a compatible game; if its executable signature prevents attachment, use Prepare while the game is stopped. Switches, multipliers and Game Speed can be set before connecting, and the Save Editor edits the Steam save slots while the game is stopped. See the [supported-build evidence](Modules/vampire_survivors/evidence/1.17.129-27500607/identity.md) and [feature inventory](Modules/vampire_survivors/evidence/functions.md) for scope and verification boundaries.

## Build

Requirements:

- a macOS build host compatible with the selected toolchain; the delivered Core App supports the `minimumMacOS` in `app.json`;
- full Xcode for the Core App build and typecheck with current macOS SDKs (SwiftUI compiler macros, and `actool` for App packaging); a compatible Swift toolchain and Command Line Tools are sufficient for Worker-only builds;
- Lua 5.2 for checking the module runtime scripts;
- Rosetta for the Intel macOS editions of Hades and Dead Cells on Apple Silicon.

Build the signed Core App and an independent pack with:

```bash
chmod +x build.sh
./build.sh
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir Modules/hades --output /tmp/hades.mgtpack
"$tool" verify-pack /tmp/hades.mgtpack
```

If Command Line Tools are selected but Xcode is installed, select it for the Core build only: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./build.sh` (use the actual Xcode path). This does not change the system's active developer directory.

If Lua 5.2 is missing, run `bash Tools/ci_prerequisites/lua52.sh` and set `MGT_LUA52` to the resulting `src/lua` executable under `/tmp/ci-prerequisites`.

Open the Core App from `dist/` and drop the verified pack directory onto it. Repeat for whichever games you want. `./build.sh --core-only` is an explicit alias for the default App build.

`app.json` declares the Core App with an empty bundled-module list; `Info.plist` owns its product version and build identity. Each pack is built from its own `module.json`, with independent Worker deployment and version. Hades includes live combat/resource, trait/effect, room/world and management controls, Profiles, diagnostics, and an offline semantic Save Editor with explicit source/target selection. Automated checks cover the implementation. Each module's `module.json` declares its supported game build.

The build prints the exact App path and defaults to `dist/`. If your checkout is in a cloud-synced folder, the sync provider can add Finder metadata that breaks strict signature verification. Build into a folder outside sync with `MGT_BUILD_OUTPUT_DIR="$HOME/Library/Developer/MacGamingTrainer/dist" ./build.sh` and open the App from the printed path.

### Swift Package Manager

Open the static `Package.swift` with full Xcode for the Core App and its tests. Independent game Workers use the shared native build tool rather than SwiftPM targets. The signed Core is built by `build.sh` and packs by the same native build tool. Use `--typecheck` for a Core check without linking or publishing. No shipping build mode needs Python, and running the built Core and packs does not need Xcode.

```bash
./build.sh                       # signed Core App
./build.sh --typecheck           # Core typecheck
python3 tests/test_core_backend_swiftpm.py  # macOS Host and reference Worker XCTest suite
```

For a standalone Worker, use the same native builders without building the Host:

```bash
bash Tools/build_swift_worker.sh hades --output /tmp/hades-worker
bash Tools/build_swift_worker.sh hades --debug --output /tmp/hades-debug-worker
```

Both commands use the same native compiler as the packaged Worker, including in a module-only export. To try a changed Worker in Core, rebuild and drop its verified pack again; normal Pack replacement and rollback apply even when a local build retains its pack version. See the [development loop](docs/development/worker-loop.md).


## Repository guide

- `Sources/Core/` — shared Host, runtime, input, UI, and optional Save infrastructure.
- `Modules/<id>/workbench.json` and declared presentation resources — game-owned control, layout, and localized metadata.
- `Sources/Backend/` — shared Swift worker, persistence, Save, and Direct infrastructure.
- `Native/CommandMailbox/` — shared native mailbox contract.
- `Modules/hades/runtime/` and `Modules/hades2/runtime/` — module-owned scripts and symbol data mapped to their packaged destinations by each manifest.
- `Modules/<id>/worker/` — each module’s Swift Worker, live controls, and Save capabilities.
- `Modules/<id>/native/` — module-owned native libraries declared by its manifest.
- `ContractFixtures/reference_module/` — retained offline Worker, Save and protocol fixture; no frontend or production module template.
- `ContractFixtures/reference_pack/` — the smallest pack with a [declared workbench](docs/development/game-pack-workbench.md), used to test Core without a game.
- `Modules/<id>/evidence/` — each game’s research, coverage data, incident records and supported-build evidence.
- `Modules/<id>/tools/` — module-owned tools, including catalog and code generators where applicable.
- `Tools/` and `tests/` — build, validation, and executable contracts.
- `docs/` — shared platform standards, the supported-build runbook and Core references.

## Development

See [AGENTS.md](AGENTS.md) for the development guide: what agents can do, ownership, versions, guarantees, and how to verify and merge.
