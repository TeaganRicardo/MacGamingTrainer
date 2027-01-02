# Release checklist

Use this for a release, not for every PR. Publish only the selected exact candidates that passed their applicable release acceptance. Core and every game pack have independent versions and immutable tags.

## 1. Set the version

Raise Core's version/build in [Info.plist](../../Info.plist): minor for a larger feature, patch for a fix, build higher than every published Core build. For a pack, raise only its `packVersion` relative to its published tags. Read architectures and minimum macOS from `app.json` and the pack's manifest. To plan a tag:

```sh
git fetch --tags origin
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" plan-independent-release core
"$tool" plan-independent-release pack GAME_ID
```

## 2. Get the candidate

Use successful [Verify](../../.github/workflows/build2-macos.yml) artifacts from the final `main` revision, never a PR merge commit.

| Product | Evidence on that exact run |
| --- | --- |
| Core | `verification=core-release` builds Core without rebuilding unchanged packs. `compatibility (all)` must pass the [immutable pack corpus](../../tests/fixtures/pack_compatibility/releases.json), including the newest stable tag of each published pack and still-supported older tags. Refresh stale pins and reverify. |
| Pack | Main run uploaded the signed candidate and `reverse-core-admission.json` proves admission of its exact bytes by the [pinned published Core](../../tests/fixtures/core_compatibility/release.json), still public stable Latest. A developmental refusal may pass CI but cannot ship. If required, publish a compatible Core, refresh its pin and reverify the pack. |
| All products | `verification=full` supplies all candidates; both acceptance rules above apply. Representative compatibility is not full compatibility. |

Record full commit, successful run ID and **inner ZIP SHA-256** independently from the job summary or sidecar before handoff. The Actions wrapper checksum is different. `MacGamingTrainer-<commit>` contains `MacGamingTrainer.zip`; `MGT-pack-candidates-<commit>` (possibly suffixed by batch IDs) contains the pack ZIPs and checksums.

### Build a candidate locally

On a Mac, for development, not publication:

```sh
bash Tools/prepare_release_artifact.sh core /tmp/mgt-candidates
bash Tools/prepare_release_artifact.sh pack Modules/GAME_ID /tmp/mgt-candidates
```

Verify builds Core from a clean tree without Modules or ContractFixtures. For source enumeration or standalone recipe changes, also exercise the no-Git export with `python3 tests/test_delivered_archive_macos.py --standalone-export`.

## 3. Test the candidate

Use the exact extracted ZIPs. Record actual macOS version and results. A newer development Mac is not evidence for minimum-version or clean-download acceptance.

- **Fresh start:** install selected packs and open pages in both languages at minimum width. Check clipping/raw keys, search, shortcuts, management and diagnostics; switch pages with a draft and quit.
- **Upgrade:** use copied previous-release data. Settings, presets with their shortcuts, backups and installed packs must survive. Shortcuts start at the page's defaults.
- **Live game:** connect, confirm numeric readback, lock on/off, action, preset change with unfinished edit, foreground shortcut, Disable All, restart/reconnect and quit while connected. Cancel a Chinese IME edit without sending a write. Follow [game-attachment authorization](../../AGENTS.md#what-agents-can-do).
- **Saves:** edit a backed-up save through each applicable editor and load it in the actual game.

Distinguish fixtures, mounted UI, clean downloads and retail effects. To identify a tested App compare diagnostics `appIdentity` with `codesign --display --verbose=4`.

## 4. Hand over

Check the CI ZIP against the **previously recorded** digest and revision from the tested checkout:

```sh
bash Tools/verify_release_handoff.sh "$ZIP" --revision "$TESTED_COMMIT" --sha256 "$TESTED_SHA256"
```

For a pack use `shasum -a 256 -c` on its sidecar and compare with your record. Rebuilding, repacking or re-signing changes the candidate and requires new verification.

## 5. Publish the accepted inner ZIPs

Dispatch [Publish](../../.github/workflows/release.yml) on the same final `main` revision. Select `target=core`, `target=pack` with `pack_id`, or `target=all` for a complete set. Leave `pack_id` blank for Core/all; the complete set publishes packs before Core. Supply `candidate_run` and `tested_sha256`, a JSON object keyed by selected product (`core` and/or actual module IDs) with the recorded 64-character inner digests.

[Publication](../../Tools/publish_tested_release.sh) verifies source/tag identity, versions, inner bytes, native signatures, SDK and entitlements before claiming any selected tag. It never rebuilds or re-signs. Core tags are `vX.Y.Z` (or `vX.Y.Z+bN`); `pack-GAME_ID-vX.Y.Z` tags are never repository Latest. Protect both tag formats. On failure inspect the remote tag, release/draft and retained artifacts. Recover with the original accepted bytes; never overwrite or move a tag. A changed candidate needs a new verified version.

Each release page states the supported game version and the App build it was tested with. Then write for players:

- Add a short "What changed" in English and Chinese to the release page with `gh release edit TAG --notes-file FILE`, keeping the published facts. Name what a player sees, not commits.
- Update the versions in [README](../../README.md#download) and its [Chinese page](../README.zh-CN.md).

### Signing and downloads

Distribution uses ad hoc signing, without Hardened Runtime, secure timestamp or notarization. The App and native libraries have no entitlements; Workers have only `com.apple.security.cs.debugger`. Developer ID requires a separate signing/verification policy.

Do not claim download support until the following passes on a fresh Mac with Gatekeeper on and the declared minimum macOS:

1. Download the App and pack ZIPs in a browser, compare checksums and extract in Finder. Do not strip quarantine or re-sign.
2. Open the App from Finder. Record prompts/refusals, quarantine, signature and assessment:

   ```sh
   xattr -l "$APP"
   codesign --verify --deep --strict --all-architectures "$APP"
   spctl --assess --type exec -vv "$APP"
   ```

   Core installs a pack with the download mark still on its Worker, and approving the App does not cover that file. Gatekeeper must be on for this check: `spctl --status`.

3. Install each pack; open its page and get a Worker response with the game closed. Check quarantine and signature on downloaded and installed Workers. Quit, reopen and revisit the pages. A manual approval is not a clean first start.
