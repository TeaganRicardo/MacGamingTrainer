# Release checklist

Use this checklist for release work, not for every fix.

## Version and artifact

- Update the product version and build number in [Info.plist](../../Info.plist). New games are a MINOR bump; fixes are PATCH.
- The manual Release workflow builds `main`, publishes the ZIP and its SHA-256, and tags it as `vX.Y.Z` or `vX.Y.Z+bN` for a later build of the same version. Never move or reuse a tag.

## Product checks

1. Build the release head with `./build.sh` and launch it. At minimum width (about 760 pt), check Chinese and English layouts: picker lanes, trailing badges, sliders, labels, clipping, and raw localization keys. Switch games with a draft or inactive page open and verify that switching leaves the hidden page untouched. Check that Search, Shortcuts, Save Manager and Diagnostics render and that the App quits cleanly.
2. Upgrade from the previous release with backed-up data. Verify profiles, shortcuts and backups survive.
3. For each game, check launch, connection on a verified compatible build, one setting, IME composition and cancellation, focus moving across a disclosure, profile switching with an open draft, one action, and reconnect after restart. Check that cancelling or changing focus doesn't cause a premature write.
4. Apply one edit to a backed-up save through the Save Editor, then load the result in the game.
5. Check a global hotkey while the App is in the background and quit while connected.
