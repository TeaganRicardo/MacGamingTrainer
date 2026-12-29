# Release checklist

Use this for a release, not for every fix. Core contains no games; each game is a separate pack with its own version and release tag. The agreed distribution uses independent GitHub Releases and the existing ad hoc signing policy. [#2267](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2267) tracks first-download/game acceptance; [#2322](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2322) tracks the 0.7.0 blockers. Do not publish until the selected exact candidates have passed their release acceptance.

## 1. Set the version

- **Core:** raise the version and build number in [Info.plist](../../Info.plist). A larger feature is a minor bump, a fix a patch. The build number must exceed that of every released tag.
- **Pack:** raise `packVersion` in the game's `module.json` relative to its own released tags, never reset it or tie it to the Core version. For the first standalone release the four existing Packs are 1.0.0 and Lies of P 1.1.0; Core is 0.7.0/build 13.
- **Notes:** take the macOS version and architectures from `app.json` and the pack's `module.json`, not from the last release.

The plan command prints the resulting tag and refuses a build number or pack version that isn't higher than the released ones:

```bash
git fetch --tags origin
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" plan-independent-release core
"$tool" plan-independent-release pack GAME_ID
```

## 2. Get the candidate

After the version change and release fixes are on `main`, freeze that commit. Run [Build 2 macOS](../../.github/workflows/build2-macos.yml) by hand on main with `verification=full` for the first all-products release. For an independent Core release, `verification=core-release` builds and uploads the Core only, runs its native checks and mounts all pinned supported released Packs without rebuilding them. An ordinary successful main push can be used for an independent Pack release if it uploaded that Pack and its batch's `reverse-core-admission.json` proves admission of the exact candidate by the [pinned published Core](../../tests/fixtures/core_compatibility/release.json). Release verifies that this Core tag is still the repository's public stable Latest. A development candidate proved to require an unreleased Core may pass CI but cannot be published; publish compatible Core independently, refresh the immutable pin and run fresh Pack verification before publishing the Pack. For a Core (or all-products) release, the same successful candidate run must also contain a successful `compatibility (all)` job at that exact main revision. A metadata-only push or representative compatibility result is not enough for publication. Before publication, Release checks that this tested source's [immutable Pack corpus](../../tests/fixtures/pack_compatibility/releases.json) contains the highest stable semantic-version tag published for every Pack. Refresh verified pins after independent Pack releases, retaining any still-supported older tags, and run the Core release verification again at the new main revision. A PR's temporary merge-commit artifact is not a release candidate. Artifacts are kept for 14 days.

| Artifact | Contains |
| --- | --- |
| `MacGamingTrainer-<commit>` | `MacGamingTrainer.zip`; its SHA-256 is in the App job summary |
| `MGT-pack-candidates-<commit>` (single batch), or `MGT-pack-candidates-<commit>-<game IDs joined by +>` (multiple batches) | One ZIP per selected game in that batch, each with a `.sha256` file |

Record the full commit, successful Build 2 run ID and SHA-256 of each inner ZIP from the verified job output/sidecar. The digest of the GitHub Actions wrapper is not the inner ZIP digest. Test these files: another local build with the same version is a different file. Keep the recorded values independently of the downloaded files.

### Build a candidate locally

On a Mac, this builds and verifies one product and leaves its ZIP and checksum in the output directory:

```bash
bash Tools/prepare_release_artifact.sh core /tmp/mgt-candidates
bash Tools/prepare_release_artifact.sh pack Modules/GAME_ID /tmp/mgt-candidates
```

Build 2 builds the Core candidate from a clean checkout with no game or fixture
sources, retaining its exact Git revision. The archive refusal test reuses that
same ZIP. When changing source enumeration or the standalone build recipe,
use the explicit macOS test `python3 tests/test_delivered_archive_macos.py --standalone-export`
to additionally exercise a no-Git export. It is not a release candidate and
does not run on every CI invocation.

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

## 5. Publish the accepted inner ZIPs

Before the first independent release, extend the active `release-tag-immutability` ruleset to include `refs/tags/pack-*-v*`, retaining the existing Core tag rules. Confirm all six candidates' acceptance and the chosen ad hoc signing policy. Do not change or reuse any claimed tag.

Dispatch [Release](../../.github/workflows/release.yml) on the same final `main` revision:

- `target=all` for the first independent set; leave `pack_id` blank. Supply the successful `candidate_run` from step 2 and `tested_sha256` as a JSON object keyed by `core` and the five actual module IDs, each value the independently recorded 64-character inner ZIP checksum.
- Later: `target=core` with only the Core digest, or `target=pack`, its `pack_id`, and only that pack's digest. A Pack version advances independently. If recovering the first cohort with `target=core`, supply the entire originally accepted digest map: Release downloads every previously published Pack ZIP and checksum and matches them against the recorded values and exact source tags before publishing Core.

Release fetches the exact successful main Build 2 artifacts, checks the recorded digests, verifies the same extracted archive against the source and native signature/SDK/entitlements, and plans every selected tag **before** claiming any. It does not build, re-sign or repackage the accepted ZIPs; the generic App artifact is renamed without changing its bytes. The native publication command accepts the verified versioned archive and recorded digest:

```bash
"$tool" verify-tested-independent-release core ARCHIVE TESTED_SHA256
"$tool" verify-tested-independent-release pack GAME_ID ARCHIVE TESTED_SHA256

# Only in the authorized main Release dispatch, after native verification:
"$tool" publish-independent-release core ARCHIVE TESTED_SHA256
"$tool" publish-independent-release pack GAME_ID ARCHIVE TESTED_SHA256
```

Core tags are `vX.Y.Z`, or `vX.Y.Z+bN` for a later build of the same version. Pack tags are `pack-GAME_ID-vX.Y.Z`, never repository latest. During the first cohort, publish the five Packs first and Core last, so players following the latest App have game downloads available. [ReleasePublication.swift](../../Tools/BuildSupport/ReleasePublication.swift) preserves exact tag/repository/source identity and non-force tag claim.

The Release workflow serializes publications in the `release` concurrency group. If any upload/tag claim fails, stop instead of changing/reusing a tag. Inspect the remote tag/release and any draft, recover by hand with the same accepted ZIP and checksum; the original Build 2 artifacts and failed publication's versioned files are retained. If a candidate itself changes, re-test it before publishing a new version. No release is overwritten.

### Signing and downloads

Everything is signed ad hoc today, without Hardened Runtime, a secure timestamp or notarization. The App and native libraries have no entitlements. Each Worker has only `com.apple.security.cs.debugger`, from its module's `signing/trainer-entitlements.plist`, because it attaches to the game. The archive check verifies the exact expected entitlements. Preparing a game changes that game's own signature, not ours.

A future switch to Developer ID would require every executable and library in the App and the packs to meet [Apple's notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), and the current signature checks must change with it.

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
