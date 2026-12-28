# Release checklist

Use this checklist for release work, not for every fix.

## Version and artifact

- Update the product version and build number in [Info.plist](../../Info.plist). New games are a MINOR bump; fixes are PATCH. The build number must be greater than all existing release builds.
- State the App architecture and minimum macOS version in the release notes, and that the App contains no games. Read them from the packaged App and [app.json](../../app.json), not from the previous tag.
- The Release workflow currently refuses to publish: the Core App contains no games, and how packs are published is [not decided yet](#independent-publication-ready-for-the-final-release-switch). Switch the workflow only after the independent distribution decision.
- When publication is enabled, the Core release builds `main`, publishes the ZIP and its SHA-256, and tags it as `vX.Y.Z` or `vX.Y.Z+bN` for a later build of the same version. Never move or reuse a tag.

The Host session manifest and diagnostics export record `appIdentity`: version/build, the
source revision and clean/dirty state captured when packaging started, the product selection
and module IDs, and the running slice's signed CodeDirectory hash. Match that hash against the
extracted App with `codesign --display --verbose=4` (specify the running architecture for a
universal App). It identifies signed code, not the downloaded ZIP; use the released
SHA-256 for download verification. A dirty build's revision is its base commit, not the
uncommitted changes. Older packages without a stamp report unknown source information.
The Host matches the signed metadata to the running process without network access. If it
cannot verify that the signature still belongs to the process (for example, the App on
disk was replaced while it was running), it reports unknown rather than reading the new App's stamp.
An exported log's session manifest keeps its original App identity even if a newer App
resumes the session; the export's top-level identity identifies the exporter.

## Product checks

For pre-release smoke, download the `MacGamingTrainer-<full-source-SHA>` artifact from the successful [Build 2 macOS](../../.github/workflows/build2-macos.yml) App job for the exact candidate commit. Launch the App extracted from the included `MacGamingTrainer.zip` rather than building another App with the same version and build number. Compare `shasum -a 256 MacGamingTrainer.zip` with the App job summary and record the hash, full source SHA and test OS. This is the hash of the **inner App ZIP**, not the digest of GitHub Actions' artifact wrapper. This check does not publish a release.

Ordinary Linux PRs and main pushes verify the affected scopes in their checked Git range. Shared inputs or a range that cannot be validated select all portable checks. A pushed range has its own Linux run so a newer range cannot replace it. Manual runs and PRs carrying `full-ci` on open, synchronize or ready-for-review still run the full portable suite.

Build 2 separately selects the Core App and independent Pack archives. Ordinary PRs verify the selected archives without uploading them. Main and full runs upload the archives they actually verified; a new waiting Mac push can replace an older one, so not every main SHA has every artifact. Existing macOS nightly and manual runs and `full-ci` PRs verify all packages. To obtain the exact candidate ZIP, apply `full-ci` before pushing or marking ready, or dispatch Build 2 on a branch at that commit. A later SHA's ZIP is not a substitute.

The hosted App job may reuse the compiled application asset catalog within that
job when the inputs, SDK and compilation settings match (#1826). Each selected
App is still built and signed separately and verified from its own extracted ZIP.
This cache is not persisted between jobs or enabled in Release.

The hosted-only CI changes tracked in
[#1835](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1835) landed
in [#1836](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1836)
(hosted-only), [#1837](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1837)
(scope and queue policy), [#1838](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1838)
(Swift cache) and [#1839](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1839)
(portable Linux cases). For [#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770),
historical discovery at `145d25fc` selected 150 unique entrypoints (115 Linux,
35 macOS, no overlap). The #2121 F8 audit found 155 (116 Linux, 66 macOS, 27
shared). Consolidating duplicate Hades II resident and reroll fixture runners
keeps every prior case in an isolated Lua process. Current discovery has 147
unique entries (113 Linux, 66 macOS, 32 shared); add the scheduled foreground
speed preview (one additional independent macOS invocation when selected) for
**148 total scheduled entrypoints**. Its independent result is separate from
the required regular Build 2 gate. Verify the current revision with
`bash Tools/test_platform.sh linux --scope all` and the corresponding `macos`
command, counting the union plus scheduled tests outside discovery.
The count alone does not establish the separate runner-occupancy target;
queue wait and runs cancelled before execution are not runner occupancy.

At handoff, use the **recorded** values, not a checksum computed from the file being checked. From a checkout containing the tested commit, run:

```bash
bash Tools/verify_release_handoff.sh "$ZIP" --revision "$TESTED_COMMIT" --sha256 "$TESTED_INNER_SHA256"
```

Keep the JSON receipt with the Build 2 run and artifact ID. It checks the ZIP bytes, clean Core-only CI stamp, declared version, build, architectures, minimum OS and modules against that commit. Renaming is fine; repacking changes the hash. A mismatch means the earlier smoke result does not cover this file. The command does not build, launch, sign, check tag eligibility or publish anything. Once publication is enabled, any independently rebuilt release ZIP needs its own verification.

Verify the actual release ZIP separately if it differs from the tested ZIP. A strict signature check is not a Gatekeeper or notarization check. Launching on a newer macOS version does not test the declared minimum.

1. Launch the extracted App with a fresh home before testing any game connection. At minimum width (about 760 pt), check Chinese and English layouts: picker lanes, trailing badges, sliders, labels, clipping, and raw localization keys. Switch games with a draft or inactive page open and verify that switching leaves the hidden page untouched. Check that Search, Shortcuts, Save Manager and Diagnostics render and that the App quits cleanly.
2. Upgrade from the previous release using a separate home with a copy of its data. Verify a named profile and its shortcut mappings are still readable, and open an existing managed backup without altering the live save. Record which data and modules were tested.
3. For each game, check launch, connection on a verified compatible build, one setting, IME composition and cancellation, focus moving across a disclosure, profile switching with an open draft, one action, and reconnect after restart. Check that cancelling or changing focus doesn't cause a premature write.
4. Apply one edit to a backed-up save through the Save Editor, then load the result in the game.
5. Check a global hotkey while the App is in the background and quit while connected.

For an example with an exact artifact and a bounded result, see the [2026-12-16 offline smoke](../reference/core/release-candidate-smoke-2026-12-16.md).


## Independent local candidates (#2077)

On macOS, prepare one candidate without tagging, publishing, or rebuilding the
other product type:

```bash
bash Tools/prepare_release_artifact.sh core /tmp/mgt-candidates
bash Tools/prepare_release_artifact.sh pack ContractFixtures/reference_pack /tmp/mgt-candidates
```

The Core candidate uses Info.plist's version/build and the real Core-only
App build. A pack uses its source module's packVersion, worker and declared
resources; the archive has no Core executable or sibling pack. The Reference
pack is only a test fixture. Each verified ZIP has its own SHA-256 sidecar,
byte count and build/verification timings in an `MGT_ARTIFACT_RESULT` receipt.
The optional revision in the name/receipt identifies the build checkout, not
a claim that an external module or local working tree is unchanged.

The existing `verify-pack <directory>` is the portable manifest/hash check.
For a locally built macOS pack, `verify-pack <directory> --module-dir <source>
--archive <zip> --linked-sdk <version> --probe-local-worker` verifies a fresh
ZIP extraction against the declared source, exact file inventory, Worker
architecture, local signatures, entitlements, linked SDK and actual hello/EOF
receipt. The probe never connects to a game. The verified archive replaces
an existing ZIP only after verification succeeds.

An unbundled module with a declared workbench and no legacy frontend is routed
as an independent pack: its own build input change prepares only that pack.
Shared/Core contract changes check all independent packs. The public Release
workflow refuses to publish while `app.json` selects the Core-only App and
independent pack publication is not decided. These candidate checks establish
local integrity, not publisher trust, notarization or Gatekeeper/downloaded
clean-Mac acceptance.

### Signing and downloaded-product acceptance (#2267)

The current build signs the Core App, each independent Worker and every
native library **ad hoc**, without a secure timestamp (`--sign -
--timestamp=none`), and does not enable the Hardened Runtime or notarize
these delivered products. The subject of the signature matters: permissions
for a game executable prepared locally are not permissions carried by the
App or pack. The current inventory is:

| Delivered code | Entitlements | Reason |
| --- | --- | --- |
| Core `Mac Gaming Trainer.app` (`com.gao.macgamingtrainer`) | None | Core owns UI, pack installation and Worker lifecycle, not attachment to game processes. [app.json](../../app.json) selects no bundled game. |
| Hades I `worker/hades-worker` | [`com.apple.security.cs.debugger = true`](../../Modules/hades/signing/trainer-entitlements.plist) | Cold attachment to the supported Intel game through the Worker’s [Rosetta Direct bootstrap](../../Modules/hades/worker/HadesDirect.swift). |
| Hades II `worker/hades2-worker` | [`com.apple.security.cs.debugger = true`](../../Modules/hades2/signing/trainer-entitlements.plist) | Cold attachment to the supported ARM64 game through the Worker’s [Mach bootstrap](../../Modules/hades2/worker/Hades2Direct.swift). |
| Dead Cells `worker/deadcells-worker` | [`com.apple.security.cs.debugger = true`](../../Modules/deadcells/signing/trainer-entitlements.plist) | Cold attachment to the supported Intel game through the Worker’s [Rosetta Direct bootstrap](../../Modules/deadcells/worker/DeadCellsDirect.swift). |
| DAVE THE DIVER `worker/dave_the_diver-worker` | [`com.apple.security.cs.debugger = true`](../../Modules/dave_the_diver/signing/trainer-entitlements.plist) | Cold attachment to the supported ARM64 game through the Worker’s [Mach bootstrap](../../Modules/dave_the_diver/worker/Live/DaveDirectBootstrap.swift). |
| All pack `native/*.dylib` | None | Mailbox, native queries and Time Warp (where declared) execute in the target; they do not own debugger authorization. |

The [debugging-tool entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.debugger)
declares the debugger role. It grants neither blanket access to other
processes nor permission to alter the target's signature. Rosetta authorization
and target debug eligibility still apply. The [native Hades II/Dave Prepare
path](../../Sources/Backend/State/DebugSignaturePreparation.swift) separately
requires `com.apple.security.get-task-allow` and
`com.apple.security.cs.disable-library-validation` on the **stopped game's
executable**. Dave also requires either
`com.apple.security.cs.allow-unsigned-executable-memory` or
`com.apple.security.cs.disable-executable-page-protection`; its preparation
preserves existing entitlements and adds the first adequate one if absent.
Prepare re-signs only the backed-up, supported target executable ad hoc
with Hardened Runtime; this does not change the delivered products. Hades I
and Dead Cells use the Rosetta route without that preparation step.

**Verified inventory:** the [Core App job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52108320810/job/161127274928)
and [all four pack job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52108320810/job/161127274889)
passed for main `3d586aec061fa6bd13dbb327140c75bd85b2330c` on 2026-12-27.
The [App archive verifier](../../Tools/BuildSupport/VerifyArchive.swift)
requires an empty per-slice Core entitlement dictionary on the sealed App.
The [pack archive verifier](../../Tools/BuildSupport/PackArtifact.swift)
verifies each signed Mach-O, exact per-slice Worker entitlement dictionary
and identifier against the selected source manifest, and empty native-library
entitlements. These checks ran on fresh ZIP extractions; Worker hello/EOF and
mounted parity also passed. They establish the signed artifact inventory,
not a Developer ID identity, notarization, or authorization on a clean Mac.
Repeat on the exact eventual release ZIPs; do not rely on this earlier run.

Before switching Release, choose ad-hoc or Developer ID distribution with
Hardened Runtime and notarization. If the latter is chosen, follow Apple's
[notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
for the App and every pack's executable code, including secure timestamps;
record the notarization results and supported ticket validation for the final
code. Re-signing, stapling, or repackaging that changes the recorded download
bytes requires a new checksum and verification receipt. The current ad-hoc verifier cannot
be presented as a Developer ID/notarization check.

**Clean Mac download test (pending):**

1. Use Apple silicon with the declared minimum macOS, a fresh user state (no
   prior MGT/pack approval, installed packs or saved data), Gatekeeper enabled
   and normal system security settings. Record the OS version and selected
   signing strategy. Install ordinary prerequisites where needed for live
   game testing; this first offline download test needs no game attachment.
2. Download the exact Core ZIP and each of the four pack ZIPs through the
   intended download path. Check each inner ZIP's SHA-256 against the recorded
   build/release receipt. For a pre-publication test, keep the CI artifact
   wrapper distinct from its inner ZIP and use browser download and normal
   Finder/Archive Utility extraction. Retain and record download quarantine;
   an unquarantined local copy does not qualify. Do not strip extended
   attributes, re-sign the download or disable Gatekeeper.
3. Record the assessment and first Finder launch of the extracted App,
   including any OS prompt or refusal. The following read-only checks report
   signature and current policy without changing the download:

   ```bash
   spctl --status
   xattr -l "$APP"
   codesign --verify --deep --strict --all-architectures "$APP"
   codesign --display --verbose=4 --entitlements - --xml "$APP"
   spctl --assess --type exec -vv "$APP"
   ```

4. Drop each extracted `.pack` onto the running App and verify it installs,
   mounts its page and shows a real Worker response with the game stopped.
   Record quarantine on the downloaded pack/extracted Worker and its installed
   copy, actual Worker signature and any OS policy prompt or refusal. Inspect
   the Worker at `pack.json`'s `worker.path` (and native libraries) in each
   candidate; repeat for the installed copy. Its hash and signature must agree
   with the verified pack. For each executable/code library, record:

   ```bash
   xattr -l "$CODE"
   shasum -a 256 "$CODE"
   codesign --verify --strict --all-architectures "$CODE"
   codesign --display --verbose=4 --architecture "$ARCH" --entitlements - --xml "$CODE"
   ```

   Use each declared architecture. Do not substitute a fresh locally built
   Worker. Core's manifest/file hashes establish pack integrity, not publisher
   trust.
5. Quit and relaunch the App with all four packs retained; check all four
   pages and record the result for each product. If the OS blocks a download,
   record it as blocked. Any OS-mediated approval required by the chosen
   distribution strategy is a separate recorded outcome, not an unattended
   first-launch pass. Do not claim downloadable-product support before this
   check and the upgrade/real-game checks in [#2267](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2267).

### Independent publication (ready for the final release switch)

The native BuildSupport CLI can plan one product's release using the checked-out
source and local tags. Fetch tags before inspecting a plan:

```bash
git fetch --tags origin
tool="$(bash Tools/BuildSupport/run.sh --tool-path)"
"$tool" plan-independent-release core
"$tool" plan-independent-release pack GAME_ID
```

Core keeps the product's existing `vX.Y.Z` (or `vX.Y.Z+bN`) tag lineage and
strictly increasing Info.plist build number. Each unbundled production pack
has an independent `pack-GAME_ID-vX.Y.Z` lineage and must advance its own
manifest packVersion. Pack releases do not replace the repository's latest
Core release. Bundled modules and the Reference fixture are not eligible.

The Release workflow's explicit main dispatch can later invoke
`publish-independent-release core OUTPUT_DIR` or
`publish-independent-release pack GAME_ID OUTPUT_DIR` on that same native CLI.
It prepares exactly one artifact using `prepare_release_artifact.sh`, rechecks
the dispatched clean commit and immutable version/tag eligibility, and validates
that the one prepared ZIP, its recorded SHA-256, byte count and checksum sidecar
still agree before claiming the tag with a non-force Git push. For Core, the
same revision-pinned ZIP member proof used at release handoff checks its actual
extracted version/build, clean CI identity, full dispatched revision and empty
Core-only module inventory before the claim. Git's expanded fetch and push
URLs must designate the single dispatched GitHub server/repository; GitHub CLI
uses that explicit server/repository. Publication requires the new-tag receipt
and the exact remote ref, and uses GitHub's `--verify-tag` rather than relying on
its automatic tag creation. If the claim
or upload fails, inspect the remote tag and any existing draft before recovering
at the same verified revision; do not delete, move or repurpose the claimed tag.
No sibling pack or Core rebuild is needed for a pack release. Before wiring
this command, retain the global serialized Release concurrency, extend the
existing `release-tag-immutability` ruleset to `pack-*-v*` tags, and keep the exact
verified ZIP and sidecar after any failed runner publication so same-byte
manual recovery remains possible. The command is not connected to any
current workflow; the owner decides when, after the distribution checks in
[#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077). This is publication plumbing,
not an approval of the eventual signing or clean-Mac download path.
