# MacGamingTrainer

MacGamingTrainer is a native macOS trainer host with game-specific modules. Select **Hades II**, **Hades**, or **Dead Cells** from the left sidebar. Switching games keeps other game contexts connected and preserves their pending operations and tool windows. Global shortcuts apply to the selected trainer.

## Build

Requirements:

- the macOS version declared by `minimumMacOS` in `app.json`;
- the full Xcode toolchain for the game-owned LLDB Python paths;
- Lua 5.2 for checking the bundled runtime scripts;
- Rosetta for the Intel macOS edition of Hades on Apple Silicon.

Build the unified App with:

```bash
chmod +x build.sh
./build.sh
```

If Lua 5.2 is missing, run `bash Tools/ci_prerequisites/lua52.sh` and set `MGT_LUA52` to the resulting `src/lua` executable under `/tmp/ci-prerequisites`.

The bundled module list lives in `app.json`. `Info.plist` owns the product version and build identity. `./build.sh <game-id>` produces an isolated diagnostic App for module verification. Hades includes live combat, resource, trait, effect, and room controls, Profiles, diagnostics, and an offline Save Editor. Dead Cells includes live run controls, a Workshop gameplay mod exporter and a Save Editor for the Steam edition. [Dead Cells controls and supported workflows](docs/reference/deadcells/README.md)

The packaged app is written under `dist/`; the exact path is printed by the build script. For a repository in a cloud-synced directory, use `MGT_BUILD_OUTPUT_DIR=/absolute/local/path ./build.sh` to keep the signed App on a local filesystem.

If the LLDB Python check fails, select the full Xcode toolchain and verify LLDB Python discovery:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
xcrun lldb -P
```

## Repository guide

- `Sources/Core/` — shared Host, runtime, input, UI, and optional Save infrastructure.
- `Sources/Hades/` — Hades frontend and game-owned state/presentation.
- `Sources/Hades2/` — Hades II frontend and game-owned presentation/state.
- `Sources/DeadCells/` — Dead Cells controls and save editing interface.
- `Backend/core/` — shared backend infrastructure.
- `Backend/games/hades/` — Hades x86_64 debugger/Lua bridge, gameplay controls, and native save workspace.
- `Backend/games/hades2/` — Hades II backend, transport, persistence, catalog, and resident runtime.
- `Backend/games/deadcells/` — Dead Cells Workshop exporter and save codec.
- `ContractFixtures/reference_module/` — executable cross-game module contract fixture.
- `docs/reference/hades2/` — versioned Hades II research/reference data.
- `Tools/` and `tests/` — build, validation, and executable contracts.

## Development

See [AGENTS.md](AGENTS.md) for the development guide: layout, build, tests, CI, adding a game, versions and the hard rules.
