# Installed Steam build identity

Observed on the owner's Mac via read-only inventory, 2026-12-29.
Steam AppID 3444020; public build 26865333. Bundle version 0.2.75;
CFBundleIdentifier com.itaotuo.wodima; Steam install folder DemonicMahjong;
bundle Demonic Mahjong.app; CFBundleExecutable Demonic Mahjong.
The separately installed Applications wrapper is not the executable under test.

The original executable and framework files are universal Mach-O. Only the
native arm64 build is being investigated. The recorded original executable
SHA-256 and arm64 UUID are centralized in module.json. Full framework and
metadata file hashes are in installed_source_hashes.json.

| Image | ARM64 UUID | x86_64 UUID |
| --- | --- | --- |
| Main executable | F1FC9A34-6F1D-3D1C-8CF7-19CD6786EC2F | 24072CB7-4BA2-379E-93E8-741773095985 |
| GameAssembly.dylib | C76358F1-2D73-3D47-B37A-3599E8933062 | 924148C8-B324-335A-939F-F3D12981E079 |
| UnityPlayer.dylib | 311D89B8-9D0D-362E-A8DD-E5A04FE8C188 | Not checked |

IL2CPP metadata version 39. This evidence identifies files only. No native
gameplay attachment, owner lifetime, effects, or game-build acceptance is
implied. The discovery route verifies current process architecture, executable
UUID and file hashes without starting, attaching to, or calling the game.
