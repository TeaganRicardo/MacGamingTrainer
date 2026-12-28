# Supported game build update

Follow this when a game update changes the build we support. It is about the game's build, not our own version: leave `Info.plist` alone. `supportedBuild` in `Modules/<id>/module.json` is the only place that names the current build. Until the steps below are done, treat the new build as unverified and test writes only on temporary save trees.

## Capture the new build

1. Take the untouched executable, before any preparation by the App. Record its SHA-256, the Mach-O UUID for the game's architecture, the version the game itself reports and, on Steam, the build ID from the app manifest.
2. Save the game's scripts and texts together with a list of file hashes. New research goes into a new directory under `Modules/<id>/evidence/`. Leave the directories of earlier builds as they are, because their findings were only checked against those builds.
3. Compare the native interfaces, symbol addresses and signatures, and C or Lua offsets with the new executable. A matching UUID or a regenerated header doesn't prove any of them.

## Update the module

4. Edit `supportedBuild`: `architecture`, `uuid`, `originalExecutableSHA256`, `referenceDirectory`, `steamBuildID` for a Steam game, and one of `bundleVersion`, `contentBuildInfo` or `buildVersion`. Update the offsets and signatures in `runtime/symbols.json` if the module has one.
5. Regenerate the game's data as listed [below](#data-to-regenerate-for-each-game). Read each diff before you accept it, and check that the fields still mean the same.
6. Run `python3 Tools/supported_build.py --write-native-header <id>`, review the header and rebuild the native libraries.

## Verify

7. Run `python3 Tools/supported_build.py` and `bash Tools/validate_game_module.sh --all`. If they report old data, fix the generator or its source, not the check.
8. Run the Linux and macOS checks, [build and verify the pack](game-pack-workbench.md#try-a-pack), and test the changed behavior in the game. Attaching to a running game needs the owner's OK.
9. In the pull request, record the build's identifiers, what you regenerated, what you checked and what is still open.

## Data to regenerate for each game

**Hades**, from the captured `Content` directory. The first command also writes `resource_catalog.json`.

```bash
python3 Modules/hades/tools/generate_hades_catalog.py --content CONTENT --lua LUA
python3 Modules/hades/tools/generate_hades_save_catalog.py --content CONTENT
python3 Modules/hades/tools/generate_hades_world_catalog.py --content CONTENT
```

**Hades II**

- Rebuild `ui_terminology.json` in the new evidence directory and carry changed official wording into both string tables. Check which picker entries have official descriptions again and write a new `resource_picker_coverage.json`. Check any other data taken from the old snapshot.
- Run `Modules/hades2/tools/generate_hades2_save_ids.py CONTENT/Scripts` and save its output as `data/save_native_ids.json`. Review the hand-kept tables in `data/save_editor_metadata.json`. Then print each `worker/Hades2Save*.generated.swift` with the script's `--swift-…` options, and the matching string table entries with `--worker-localizations`.
- Check every owner in `installed_source_hashes.json` against the new scripts: does the game still behave as its `verifies` text says? Only then write the file for the new build, with the new `target` and the SHA-256 of each file's exact bytes. Until then, dialogue investigation and quest rewards refuse the new installation, which is right: copying the old hashes, or new ones without the check, would let them edit saves by outdated rules.

**DAVE THE DIVER**: run `uv run --with UnityPy python Modules/dave_the_diver/tools/generate_item_catalog.py` for `item_catalog.json` and review the items it skips. Then follow the [module's own steps](../../Modules/dave_the_diver/evidence/native-direct.md#reusing-the-work-for-new-builds-and-controls) for the source hashes and Unity settings.

**Dead Cells**: run `Modules/deadcells/tools/build_live_boot.py HLBOOT --direct-manifest Modules/deadcells/data/direct_overlay_patch.json`, with the installed `hlboot.dat` still beside the game's executable. Its opcode positions are fixed to one build, and `native/SupportedRuntimeImages.h` is kept by hand; see the [overlay notes](../../Modules/deadcells/evidence/20260616-23762174/direct-overlay-abi.md).

**Lies of P**: check `native/SupportedLayout.h` by hand first, then run `Modules/lies_of_p/tools/symbols.py EXECUTABLE --write` for the symbol addresses. Check `data/save_rules.json` and `data/item_names.json` by hand against the new game data, set `steamBuildID` in the rules, and update both hashes in `worker/Save/LiesOfPSaveRuleData.swift`. Until they match, the Save Editor refuses every edit that needs these files.
