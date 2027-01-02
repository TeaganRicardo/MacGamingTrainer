# Mac Gaming Trainer 中文说明

[English](../README.md)

Mac Gaming Trainer 是一款 Mac 应用，为单机游戏提供实时修改、存档编辑和存档备份。应用只需下载一次，再为你想玩的每个游戏添加对应的游戏模块。

你需要：搭载 Apple 芯片的 Mac、macOS 26 或更高版本，以及该游戏的 Steam Mac 版。

## 下载

**1. 应用：**[下载 Mac Gaming Trainer 0.7.2](https://github.com/TeaganRicardo/MacGamingTrainer/releases/latest)

**2. 你要玩的游戏的模块：**

| 游戏 | 模块 | 支持的游戏版本 |
| --- | --- | --- |
| Hades II | [1.0.2 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades2-v1.0.2) | 143476 (Steam 构建 25481925) |
| Hades | [1.0.2 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-hades-v1.0.2) | Steam 构建 10929685 |
| Dead Cells | [1.0.2 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-deadcells-v1.0.2) | Steam 构建 23762174 |
| DAVE THE DIVER | [1.0.2 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-dave_the_diver-v1.0.2) | v1.0.6.790.mac (Steam 构建 27054572) |
| Lies of P | [1.1.2 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-lies_of_p-v1.1.2) | 1.14.0 (Steam 构建 25227444) |
| Demonic Mahjong | [1.0.1 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-demonic_mahjong-v1.0.1) | 0.2.75 (Steam 构建 26865333) |
| Vampire Survivors | [1.0.0 版](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/pack-vampire_survivors-v1.0.0) | 1.17.129 (Steam 构建 27500607) |

每个链接会打开一个页面。请在 Assets 下选择以 `.zip` 结尾的文件，不需要下载 `.sha256` 文件。

模块只能连接表中列出的游戏版本。查看你的版本：在 Steam 中右键点击游戏，选择“属性”，再选择“更新”，查看版本 ID（Build ID）。存档备份不需要连接，所以其他版本也可以创建备份，但存档编辑器可能无法打开该版本的存档。

## 安装

1. 打开应用的 ZIP，将 **Mac Gaming Trainer** 移到“应用程序”文件夹。
2. 打开应用。macOS 第一次会阻止它，请看[如果 macOS 阻止打开](#如果-macos-阻止打开)。
3. 打开模块的 ZIP，将解压出的文件夹（例如 `hades2.pack`）拖到应用窗口。不要直接拖 ZIP。
4. 在侧边栏选择游戏，启动游戏并连接。

有些游戏还需要一步：

- **Hades II、DAVE THE DIVER、Lies of P、Demonic Mahjong 和 Vampire Survivors：**如果应用提示需要准备游戏，请先退出游戏，再在“游戏管理”中选择**准备调试签名**。这会为游戏的程序文件重新签名，使应用可以连接，并保留原文件的备份。游戏更新后可能需要重新操作。
- **Hades 和 Dead Cells：**这两款是 Intel 游戏，需要 Rosetta。首次打开这类游戏时，macOS 会提示安装。

## 如果 macOS 阻止打开

本应用没有在 Apple 注册，macOS 无法检查它，所以第一次会阻止打开。请只在确认应用下载自本仓库的[发布页面](https://github.com/TeaganRicardo/MacGamingTrainer/releases)时继续。

1. 打开一次应用，然后关闭警告。不要将应用移到废纸篓。
2. 在一小时内打开“系统设置”，选择“隐私与安全性”，向下滚动到“安全性”。
3. 点按“打开”，再点按“仍要打开”，然后输入密码。

Apple 的说明见[打开来自未知开发者的 Mac App](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

每个模块都带有一个小程序，macOS 也可能阻止它，它的名称以 `-worker` 结尾。请用同样的方法允许它，然后退出并重新打开应用。我们还没有在全新的 Mac 上确认过这一步。如果不起作用，请[提交问题](https://github.com/TeaganRicardo/MacGamingTrainer/issues)。

## 更新

- **应用：**退出应用，然后用新版本替换“应用程序”中的旧版本。
- **模块：**将新的文件夹拖到应用窗口。如果游戏仍在使用旧模块，应用会说明正在等待什么。

你的设置、配置和备份都会保留。如果模块需要更新的应用，请先更新应用。

## 检查下载的文件（可选）

每个 ZIP 旁边都有一个 `.sha256` 文件。将两者放在同一文件夹中，在“终端”中进入该文件夹，然后运行下面的命令（请换成实际的文件名）：

```bash
shasum -a 256 -c NAME.zip.sha256
```

显示 `OK` 表示文件完整且没有被改动。
