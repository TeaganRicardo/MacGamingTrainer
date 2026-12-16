# Offline smoke: unified candidate c1d6b6f0

On 2026-12-16, the extracted ZIP from [Build 2 run 49725650088](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49725650088) was tested on arm64 macOS 27.0.1. This was a CI artifact, not a published release.

- Source: `c1d6b6f041d8b168222173bd107df67094cddab1`
- SHA-256 of the inner `MacGamingTrainer.zip` (not the GitHub Actions artifact wrapper): `787a511d0f062c62993792e4ecd8155b71cb2ad78a3b60abbf489b008efea8b1`
- Extracted App: version 0.5.1, build 10, deployment target macOS 26.0. The ad hoc signature passed strict local verification.
- Comparison: the published [v0.5.1](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.5.1) ZIP (build 10, macOS 14.0, Hades and Hades II) matched its published checksum. It is a different App from the candidate.

## Observed

- In a fresh isolated home, the candidate rendered the Hades II, Hades and Dead Cells pages. The search field and offline Trainer menu appeared. The App quit normally.
- In a second isolated home, the released worker created a Hades II named profile with a custom chord and a Hades managed backup of synthetic save data. The candidate showed the saved Hades II preference on launch. Its worker listed the profile with the same shortcut chord and preserved the original profile bytes in its migration backup. Its Hades worker listed and opened the old backup, with the expected source digest. The live save and backup bytes remained unchanged.
- This checks the shortcut entry stored in a profile, not global shortcut registration. It does not mean active toggles persist after App quit.

## Not tested

No game was launched or connected. Gatekeeper, notarization, the macOS 26 minimum, gameplay and other revisions still need their own evidence.
