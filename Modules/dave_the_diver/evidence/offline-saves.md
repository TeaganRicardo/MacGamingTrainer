# DAVE THE DIVER on macOS

This standalone Swift module covers save discovery and whole-set backups for Steam.
The first journey is to quit the game, check both file counts, create a named
backup in Save Management, then restore it on a disposable save tree with
**Preserve Current Save Before Restore** enabled. The resulting pre-restore snapshot should recover
the displaced set. Run the executable fixture below to exercise the journey
without a Steam account or a game installation.

## Installation evidence

[The manifest](../module.json) owns the target, Steam app ID, save roots and
reference build. The installation inspected on this Mac is a universal Unity
player. The recorded UUID identifies the arm64 slice of the launcher. Its digest
covers the entire file. The short version string retains the publisher's full
spelling in `buildVersion` because `CFBundleVersion` is zero. The snapshot's
`installed_source_hashes.json` records SHA-256 over the exact bytes of the two
Unity libraries and the IL2CPP metadata, relative to the bundle's `Contents`.
Only fingerprints are stored.

Run `python3 Modules/dave_the_diver/tools/verify_install.py` from the repository
root. Use `--steamapps` to select a different Steam library. Steam's installed
`buildid` determines the comparison. A queued `TargetBuildID` is reported
separately. The tool returns 0 for a match, 1 for changed inputs and 2 if a
comparison cannot be made. It never updates the reference. A match establishes
file identity only. The [ARM64 Direct checks](native-direct.md) are independent
of save discovery and backup. A new build does not block backups. The module
has no save editor codec.

The first comparison after a Steam update reported a changed Steam build,
short version, launcher UUID and digest, both libraries, and metadata. The
new build differed from the one previously queued. The installed bundle
passed strict signature verification. Independent checks with `plutil`,
`dwarfdump --uuid` and `shasum -a 256` agreed with the new capture. Each
snapshot directory retains its own library and metadata digests. The original
launcher identity remains in the corresponding Git revision of the manifest.

## File scope

The local SteamSData tree and Steam's on-disk remote cache had different file
sets on this Mac. The table reflects filenames only. No account identifiers or
save bytes were collected for the fixture.

| Location | Observed names |
| --- | --- |
| Game data | GD, PZ and UO files, including siblings ending in `_o.sav` |
| Steam cache | GD, PZ, UO and UP files |

Within each numeric account folder, the provider selects `GameSave_NN_XX.sav`
and `GameSave_NN_XX_o.sav`, with two decimal digits and two uppercase ASCII
letters. The manifest limits the Steam cache to this game's remote folder.
Account names are independent across the two roots. A file count establishes
neither the number of playable slots nor the state of Steam Cloud.

**Restore replaces the selected file set for every matching account in both
roots.** A matching file added since the backup is removed on restore. Keep the
pre-restore copy to recover it. The game must be closed for backup and restore.
There is no queued restore. Core owns snapshot verification, atomic replacement
and recovery. No operation changes Steam's cloud metadata.

## Reproduce

```sh
python3 Tools/validate_game_module.py --all
python3 Tools/supported_build.py
bash Tools/run_linux_checks.sh --scope dave_the_diver
bash Tools/run_macos_checks.sh --scope dave_the_diver
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" build-pack --module-dir Modules/dave_the_diver --output "$(mktemp -d)/dave_the_diver.mgtpack"
```

The portable fixture covers identity drift, inventory, exclusions and read errors.
The macOS fixture uses an isolated home, the Host model and a real worker to
check offline startup, localized search, running-game refusal, backup, restoration,
recovery, rescan, restart and damaged snapshots. The files contain synthetic
bytes. Game loading, Steam Cloud reconciliation, and the meaning of individual
file suffixes remain unverified. Keep those questions separate from the
filesystem round trip.
