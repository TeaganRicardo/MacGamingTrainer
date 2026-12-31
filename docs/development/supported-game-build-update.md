# Supported game build update

`supportedBuild` in `Modules/<id>/module.json` is the game identity; changing it is not a Core release. Use temporary save trees for writes until the new build is verified.

## Capture the new build

Record the untouched executable's SHA-256, architecture-specific Mach-O UUID, game version and (on Steam) app-manifest build ID. Capture scripts, localization and file hashes in a new build evidence directory; keep earlier evidence with its original build. Verify relevant native interfaces, symbol addresses, signatures and offsets against the new binary. A matching UUID or regenerated header alone proves none of them.

## Update and verify

Record the new architecture, UUID, original executable SHA, version field, Steam build ID if applicable, and evidence directory in `supportedBuild`. Update `runtime/symbols.json` where present; review module-owned layouts and generated catalogs for changed meaning. Regenerate the header and rebuild affected native libraries.

```sh
python3 Tools/supported_build.py --write-native-header GAME_ID
python3 Tools/supported_build.py
bash Tools/validate_game_module.sh --all
```

Run affected Linux/macOS checks and [build and verify the pack](game-pack-workbench.md#try-a-pack). Test changed behavior on the actual supported build under the [local authorization rules](../../AGENTS.md#what-agents-can-do); report identifiers, regenerated inputs, observed results and unverified behavior. Fix stale source data, not its validation.

## Module-specific inputs

**Hades:** regenerate catalogs from captured Content and Lua.

```sh
python3 Modules/hades/tools/generate_hades_catalog.py --content CONTENT --lua LUA
python3 Modules/hades/tools/generate_hades_save_catalog.py --content CONTENT
python3 Modules/hades/tools/generate_hades_world_catalog.py --content CONTENT
```

**Hades II:** update `ui_terminology.json`, both locales and `resource_picker_coverage.json`. Run `Modules/hades2/tools/generate_hades2_save_ids.py CONTENT/Scripts` for `data/save_native_ids.json`; review `data/save_editor_metadata.json`, generate `worker/Hades2Save*.generated.swift` with `--swift-…` options and localization with `--worker-localizations`. Reverify each owner's `verifies` claim in `installed_source_hashes.json` before recording the new target and SHA-256 of each file's exact bytes; otherwise dialogue/quest save operations remain refused.

**DAVE THE DIVER:** regenerate `item_catalog.json` with `uv run --with UnityPy python Modules/dave_the_diver/tools/generate_item_catalog.py`. Review omissions and [module build-update notes](../../Modules/dave_the_diver/evidence/native-direct.md#reusing-the-work-for-new-builds-and-controls).

**Dead Cells:** use the matching installed `hlboot.dat` beside the executable with `Modules/deadcells/tools/build_live_boot.py HLBOOT --direct-manifest Modules/deadcells/data/direct_overlay_patch.json`. Review `native/SupportedRuntimeImages.h` and [overlay evidence](../../Modules/deadcells/evidence/20260616-23762174/direct-overlay-abi.md).

**Lies of P:** verify `native/SupportedLayout.h` before regenerating symbols (`Modules/lies_of_p/tools/symbols.py EXECUTABLE --write`). Reverify `data/save_rules.json` and `data/item_names.json`; set the rule's `steamBuildID` and update both hashes in `worker/Save/LiesOfPSaveRuleData.swift`. Dependent edits remain unavailable until verified.
