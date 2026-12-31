# Installed Steam build identity

Observed on the owner's Mac via read-only inventory, 2026-12-31.
Steam AppID `1794680`; public Steam build `27500607` (depot `1794684`, plus
installed DLC depots `3451103` / app `3451100` and `3929773` / app `3929770`).
`CFBundleShortVersionString` `1.17.129` (`CFBundleVersion` `0`);
`CFBundleIdentifier` `com.poncle.VampireSurvivors`; Steam install folder
`Vampire Survivors`; bundle `Vampire_Survivors.app`; `CFBundleExecutable`
`Vampire Survivors`. Engine: Unity `6000.3.24f1 (4e7b9b5b6244)` IL2CPP
(metadata version `39`).

The untouched executable and framework binaries are universal Mach-O
(`x86_64` and `arm64`) with ad-hoc signing (`CodeDirectory v=20400 flags=0x2(adhoc)`).
Only the native `arm64` slice is targeted for direct attachment. Exact file
hashes are recorded in [installed_source_hashes.json](installed_source_hashes.json).

| Image | ARM64 UUID | x86_64 UUID |
| --- | --- | --- |
| Main executable (`Contents/MacOS/Vampire Survivors`) | `81CD688D-8CAF-3FD5-8203-95FCBB1E6F82` | `B2AF5D8B-0656-3914-B8EE-13BDBC0AB558` |
| `GameAssembly.dylib` | `28A8C66B-AC0A-3C80-A3CF-02D163A9A851` | `F767EB28-3D4F-3C25-80AA-BBF041AF8BB3` |
| `UnityPlayer.dylib` | `3A61919F-A994-3A1D-B4DC-B1628BDE658F` | `1A4A7700-1AFE-3FC3-BB54-F3F9FEEF646C` |

## Save data observations (read-only)

- Steam Cloud / active multi-slot JSON saves observed at
  `~/Library/Application Support/Steam/userdata/<steamId>/1794680/remote/SaveData`
  and `SaveData2` (legacy single-file fallback `~/Library/Application Support/Vampire_Survivors_<steamId>/SaveData.sav`
  and `~/Library/Application Support/Vampire_Survivors/saves/`).
- Checksum verified read-only against the live `SaveData` file:
  `SaveUtils::ComputeHash` / `SaveUtils::GenerateChecksum` (`0x79867d8`, `0x7986864`)
  computes lowercase hex `SHA-256` over the UTF-8 JSON text with the `checksum`
  value replaced by `""`. Confirmed bit-for-bit match against the installed
  `SaveData` checksum (`7b82c6ca0cf89f2f5123cdace0319c5dc61fa16f7b0ac2eefe29ba07be86d2a4`).

This record identifies installed files and static metadata only. No game launch,
process attachment, code injection, or save write has been performed.
