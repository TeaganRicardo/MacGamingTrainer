# Supported Steam build — Lies of P

This reference directory intentionally contains only lawful, human-readable build evidence. It is declared by [module.json](../../module.json) so a source checkout can verify and build the independent pack without requiring a local commercial-game executable, proprietary assets, symbol dumps or actual saves.

## Pinned local image

| Field | Verified identity |
| --- | --- |
| Steam app | 1627720 |
| Steam build | 25227444 |
| Bundle | com.neowiz.game.lop.steam |
| Game version | 1.14.0 |
| Architecture | arm64 |
| Mach-O UUID | 0F3CE7C1-0CBC-371B-99D6-28656270D8D7 |
| Historical original stock executable SHA-256 (static reproduction only) | aaf6739841305bd2193beeaa58d26734454b0e71d546510cb52f1a9a8d6f21b9 |

Verified 2026-12-26 on the locally installed native Steam copy, matching the historical manifest evidence. This is identity evidence for static reproduction, not proof of an actual game effect, live session/Save Editor qualification, or a supported alternate build. Runtime attachment aligns with other modules: supported build/arm64/live UUID, canonical process and debug eligibility, exact resident identity; not matching full-stock SHA or prior MGT preparation.

## Optional local-only stock verification

On a Mac with the legitimately installed matching Steam game, set `STEAMAPPS` to its Steam library's `steamapps` directory and run from the pack directory:

```sh
APP="$STEAMAPPS/common/Lies of P/LiesofP.app"
EXE="$APP/Contents/MacOS/LiesofP"
grep -E '"(appid|buildid)"' "$STEAMAPPS/appmanifest_1627720.acf"
/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist"
file "$EXE"
shasum -a 256 "$EXE"
xcrun dwarfdump --uuid "$EXE"
PYTHONDONTWRITEBYTECODE=1 python3 tools/symbols.py "$EXE"
```

The last command checks the original stock digest for **static binding reproduction**, along with the existing generated native identity/symbol headers. Use it without `--write`; verification does not launch the game. A hash mismatch on a debug-signed or otherwise modified executable is not by itself a runtime attach refusal: retain the historical original digest, do not regenerate offsets to silence the stock reproduction oracle. Under the [Direct-alignment contract](../direct-runtime.md), compatible externally debug-signed copies may attach without an MGT preparation receipt or required whole-game SHA match, subject to supported build/architecture/live UUID, canonical process/OS eligibility and exact resident identity. Optional Prepare/Restore requires its own validated local pre-preparation/installed backup records for safe file mutation. A new/unqualified or incompatible modified build requires independent qualification; this is the supported native Steam scope only, not a promise for other stores or arbitrary mods.

Do not add Steam binaries, game assets, full disassembly/symbol archives, personal Steam account/install data, or real saves to this directory or pack. Keep native fixture, authorized real effect, save reload and release evidence separate.
