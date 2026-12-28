# Release checklist

Use this for a release, not for every fix. The Core App contains no games; each game is a separate pack with its own version. [Release](../../.github/workflows/release.yml) stops on purpose until the owner decides how packs are published and how downloads are signed, in [#2267](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2267). Until then you can build, test and hand over candidates, but not publish.

## 1. Set the version

- **Core:** raise the version and build number in [Info.plist](../../Info.plist). A larger feature is a minor bump, a fix a patch. The build number must exceed that of every released tag.
- **Pack:** raise `packVersion` in the game's `module.json`.
- **Notes:** take the macOS version and architectures from `app.json` and the pack's `module.json`, not from the last release.

The plan command prints the resulting tag and refuses a build number or pack version that isn't higher than the released ones:

```bash
git fetch --tags origin
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" plan-independent-release core
"$tool" plan-independent-release pack GAME_ID
```

## 2. Get the candidate

After the version change is on `main`, run [Build 2 macOS](../../.github/workflows/build2-macos.yml) by hand there. A manual run builds and uploads everything for that commit; an ordinary push uploads only what it affects, and a pull request run is stamped with GitHub's temporary merge commit. Artifacts are kept for 14 days.

| Artifact | Contains |
| --- | --- |
| `MacGamingTrainer-<commit>` | `MacGamingTrainer.zip`; its SHA-256 is in the App job summary |
| `MGT-pack-candidates-<commit>` | One ZIP per game, each with a `.sha256` file |

Record the commit, run and SHA-256 of each inner ZIP. The digest GitHub shows belongs to its own wrapper. Test these files: another local build with the same version is a different file.

### Build a candidate locally

On a Mac, this builds and verifies one product and leaves its ZIP and checksum in the output directory:

```bash
bash Tools/prepare_release_artifact.sh core /tmp/mgt-candidates
bash Tools/prepare_release_artifact.sh pack Modules/GAME_ID /tmp/mgt-candidates
```

## 3. Test the candidate

Use the App and packs extracted from those ZIPs. Record the macOS version; a newer one does not test the declared minimum.

1. **First start.** With no earlier data, start the App, add every pack and open each page in English and Chinese at the smallest window size. Look for clipped text and raw localization keys. Open Search, Shortcuts, Save Management and Diagnostics, switch games with an unfinished edit, then quit.
2. **Upgrade.** Start from a copy of the previous release's data. With the packs installed, settings, presets, shortcuts and backups must still be there.
3. **Each game, running.** Connect, change one number and see it read back, turn one lock on and off, run one action, switch presets with an unfinished edit, use a shortcut while the game is in front, use Disable All, restart the game and reconnect, then quit while connected. Type once with a Chinese input method and cancel; nothing may be sent. Connecting to a running game needs the owner's OK.
4. **Saves.** Edit a backed-up save in each Save Editor and load it in the game.

[#2267](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2267) lists further checks for the first pack release.

To confirm which build produced a log or diagnostics export, compare its `appIdentity` with `codesign --display --verbose=4` on the App.

## 4. Hand over

From a checkout that has the tested commit, check the App ZIP against the recorded values, not against a checksum you just computed from it:

```bash
bash Tools/verify_release_handoff.sh "$ZIP" --revision "$TESTED_COMMIT" --sha256 "$TESTED_SHA256"
```

It takes only a ZIP built by CI, and fails if the bytes, version, commit, architectures or minimum macOS differ. `$TESTED_COMMIT` is the full hash. For a pack, run `shasum -a 256 -c` on its `.sha256` file and compare that value with your record. Repacking or re-signing makes a new file that needs testing again.

## Independent publication (ready for the final release switch)

Nothing calls these commands yet. In a manual Release run on `main`, one of them would build one product, verify it, claim its tag and publish the ZIP with its checksum:

```bash
"$tool" publish-independent-release core OUTPUT_DIR
"$tool" publish-independent-release pack GAME_ID OUTPUT_DIR
```

Core tags are `vX.Y.Z`, or `vX.Y.Z+bN` for a later build of the same version. Pack tags are `pack-GAME_ID-vX.Y.Z` and never become the repository's latest release. [ReleasePublication.swift](../../Tools/BuildSupport/ReleasePublication.swift) holds the checks.

Before connecting them to the workflow:

- Get the owner's decision on publishing and signing.
- Extend the `release-tag-immutability` ruleset to `pack-*-v*`. Today it covers only Core tags.
- Keep the workflow's `release` concurrency group, so that only one release runs at a time.
- Upload the ZIP and checksum as workflow artifacts even if the job fails, so the same file can still be published by hand.

If a run fails after claiming a tag, inspect the tag and any draft release, then finish by hand with the same ZIP. Never delete, move or reuse the tag. The published ZIP comes from its own build, so verify and test it again if it differs from the one you tested.

### Signing and downloads

Everything is signed ad hoc today, without Hardened Runtime, a secure timestamp or notarization. The App and native libraries have no entitlements. Each Worker has only `com.apple.security.cs.debugger`, from its module's `signing/trainer-entitlements.plist`, because it attaches to the game. The archive check refuses anything else. Preparing a game changes that game's own signature, not ours.

If the owner chooses Developer ID, every executable and library in the App and the packs needs [Apple's notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), and the current signature checks must change with it.

Don't say downloads are supported until this passes on a Mac that never had the App, with Gatekeeper on and the declared minimum macOS:

1. Download the App and every pack ZIP with a browser and compare the checksums. Extract them in Finder. Don't remove quarantine or re-sign anything: a file copied locally doesn't test this.
2. Open the App from Finder and record every macOS prompt or refusal, with:

   ```bash
   xattr -l "$APP"
   codesign --verify --deep --strict --all-architectures "$APP"
   spctl --assess --type exec -vv "$APP"
   ```

3. Drop each extracted pack on the App. Its page must open and its Worker must answer while the game is closed. Run the first two commands on the Worker, both in the downloaded pack and in the installed copy.
4. Quit, reopen and check every page again. If macOS needs a manual approval, record it; that is not a clean first start.
