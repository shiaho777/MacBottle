<div align="center">

<img src="../../MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png" width="96" alt="MacBottle" />

# MacBottle

**用 Wine 在 Apple 芯片 Mac 上运行 Windows 游戏。**

选一个游戏文件夹、ZIP 或 EXE，也可以从游戏发布方直接下载。游戏库保存在本机，无需注册 MacBottle 账号或绑定游戏平台。

[English](../../README.md) · **简体中文**

[首次使用](#首次使用) · [添加游戏](#添加游戏) · [离线游玩](#离线游玩) · [常见问题](#常见问题) · [参与贡献](../../CONTRIBUTING.md#中文贡献指南)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../docs/images/discover-zh-Hans-dark.jpg">
  <img src="../../docs/images/discover-zh-Hans-light.jpg" width="100%" alt="MacBottle 的发现游戏页面，上方是精选游戏 SuperTuxKart 和添加游戏按钮，下方可以按类型筛选游戏">
</picture>

</div>

## 首次使用

需要一台搭载 **Apple 芯片** 的 Mac，系统为 **macOS 14 或更高版本**。MacBottle 通过 Wine 运行 Windows 程序，无需安装 Windows。

1. **获取应用。** 想使用截图中的新版游戏库，可以[从源码构建](#从源码构建)。如果 [Releases](https://github.com/shiaho777/MacBottle/releases) 页面提供了 `MacBottle.zip`，也可以下载解压，把 `MacBottle.app` 拖进「应用程序」。
2. **添加游戏。** 按 **⌘O** 选择本地游戏，或打开「发现游戏」选一款下载。「只添加」和「仅下载」都可以在安装 Wine 前完成。
3. **第一次玩。** 点「我的游戏」里的封面。按提示安装 Rosetta（如需），再下载 Wine 或选择「导入 Wine 引擎…」。MacBottle 默认会为新游戏创建独立的运行环境。也可以提前打开「MacBottle → 安装…」完成准备。

## 添加游戏

只打开来自可信来源的程序。运行环境可以分开管理 Windows 设置，运行的程序仍有可能访问你的文件。详见[游戏下载与本地导入说明](../../SECURITY.md#game-catalog-and-local-imports)。

| 手头有什么 | 怎么添加 | 哪些文件要保留 |
| --- | --- | --- |
| 游戏文件夹或免安装 EXE | 点「添加游戏…」，选文件夹或 EXE，再点「添加并启动」。 | 游戏从原位置运行，请保留整个文件夹，包括数据文件和 DLL。 |
| 解压后就能玩的 ZIP | 直接选 ZIP，确认启动程序，再点「只添加」或「添加并启动」。 | MacBottle 会保留解压后的文件。添加成功后可以删除原 ZIP。 |
| EXE 或 MSI 安装包 | 选安装包，点「开始安装」，在 Windows 安装窗口中完成操作。如果没有自动找到游戏，点「选择游戏主程序…」。 | 安装完成前，把安装包和分卷文件放在一起。以后从「我的游戏」启动已安装的程序。 |
| 还没有游戏文件 | 打开「发现游戏」，点游戏卡片，核对「项目主页」和「下载来源」，选择「仅下载」或「下载并启动」。 | MacBottle 会校验 ZIP 大小、SHA-256 和主程序路径，成功后把游戏加入「我的游戏」。 |

**文件夹里有好几个 EXE？** 在「启动程序」里选真正打开游戏的文件，例如 `bin/Game.exe`。跳过卸载器和配置工具。按住 **Option** 把文件拖到主窗口，可以先检查「启动选项」。如果安装包被当成了普通 EXE，勾选「作为安装程序运行」。

### 先试试小体积游戏

在「发现游戏」里把「推荐顺序」切换到「小包优先」。可以试试 *Brogue Community Edition*（约 1.8 MB）或 *The Powder Toy*（约 4.1 MB）。搜索框支持别名和关键词，输入 `DCSS` 就能找到 *Dungeon Crawl Stone Soup*。

[查看全部游戏、下载大小与封面来源](../../docs/GAME_COVERS.md)。应用自带目录和封面，断网也能浏览。点「更新游戏目录」会从 GitHub 获取新版目录和封面。游戏压缩包由原发布方提供，更新目录不会覆盖本机游戏。

### 整理自己的游戏库

点封面直接启动，点游戏名进入「游戏详情」。在这里可以更换 EXE、查看「游戏设置」和「运行日志」。点星标再打开「只看收藏」，或按最近启动、最近添加和名称排序。

「下载管理」同时处理最多两个任务。下载时可以继续浏览，排队或下载中的任务可以取消。退出应用时未完成的任务会标为中断，点「重试」会从头下载。清空记录会保留游戏文件。

## 离线游玩

在「我的游戏」里右键点游戏，选择「准备离线游玩」。MacBottle 会准备 Wine 环境，按当前自动修复设置检查和安装可识别的运行库。准备过程不会启动游戏。建议联网时先玩一次，再断网从「我的游戏」重新启动，确认游戏本身没有额外下载或登录要求。

MacBottle 会直接打开本机记录的 EXE，启动时无需访问游戏目录。部分游戏本身要求登录、联网或下载额外数据。能否正常运行取决于游戏版本、Wine 引擎和 Mac 的配置。

应用版本检查与游戏目录更新相互独立。如需关闭启动时的版本检查，前往「设置 → 通用 → 更新」，关闭「自动检查MacBottle更新」。

## 常见问题

| 遇到的情况 | 可以这样处理 |
| --- | --- |
| 下载后在「发现游戏」里找不到了 | 去「我的游戏」查看。已添加的游戏会从「发现游戏」中隐藏。若仍找不到，清空搜索框并关闭「只看收藏」。 |
| 移动了游戏目录，或者启动了错误的程序 | 在「我的游戏」中右键点游戏 →「更换启动程序…」→ 选新的 EXE →「保存」。原运行环境会保留，再点游戏即可启动。 |
| 提示「运行环境不可用」 | 重新连接磁盘后重启应用，或到「设置 → 运行环境 → 导入运行环境」选择原来含有 `Metadata.plist` 和 `drive_c` 的目录。 |
| 下载的文件与目录记录不符 | 点「更新游戏目录」后重试。若仍然不符，请[反馈游戏名称和版本](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml)。 |
| ZIP 里只有安装程序 | 先用访达解压，再单独打开安装程序。安装所需的其他文件要放在原目录里。 |
| 游戏启动后没有出现窗口 | 点游戏名查看「运行日志」，也可以在「活动」中按运行环境查看日志和进程。按 **⌘L** 打开日志文件夹。反馈时请隐去个人路径。 |

**想释放磁盘空间？** 在「设置 → 存储」里查看占用。选择「卸载游戏」会把独立的游戏解压目录移到废纸篓，请先备份该目录里的存档。原始 ZIP、运行环境和其他位置的存档会保留。只想隐藏条目时，用「从游戏库移除」。这会保留全部文件，移除后存储页也不会再列出该游戏。

<details>
<summary><strong>启动选项、图形设置与快捷键</strong></summary>

- **调整兼容性。** 点游戏名，再选「游戏设置」，可以设置游戏引擎、图形选项和自动修复。若还没有运行环境，先点「准备离线游玩」。在「设置 → Wine 引擎」中管理可用引擎。
- **切换或重建运行环境。** 免安装游戏可在详情里选择已有环境。共用环境会共享 Windows 设置和运行库。「重建运行环境」只切换当前游戏，原存档仍在旧环境里，可用「切回上一个环境」找回。安装在虚拟 C 盘里的程序需继续使用原环境。
- **管理运行环境。** 旧版的「容器」在「设置 → 运行环境」中，可以打开、重命名、导出或导入。仍有游戏关联的环境会受到保护。
- **对比图形方案。** 可用方案取决于游戏和已安装的组件。[图形后端说明](../../docs/ARCHITECTURE.md#renderer-routing)列出了 D3DMetal、DXVK、DXMT、vkd3d-proton、MoltenVK 和 WineD3D。[本机性能优选](../../docs/RUNTIME_VALIDATION.md#本机性能优选)解释了启动记录和帧时间如何影响选择。
- **试用实验引擎。** 先阅读 [ARM64 Wine 说明](../../docs/RUNTIME_VALIDATION.md#arm64-wine)和 [Mullion v8 安装步骤](../../scripts/benchmarks/README.md#optional-mullion-v8-engine)。实验性的 MetalSharp 方案会使用独立的 Windows 环境，原运行环境中的存档仍留在原处。
- **使用快捷键。** 按 **⌘N** 新建运行环境，按 **⌘O** 添加游戏。**⇧⌘K** 会停止所有运行环境，包括正在运行的其他游戏，使用前请先存档。
- **从终端运行。** 选择菜单栏「MacBottle → 安装 MacBottle CLI…」安装命令行工具。

</details>

## 从源码构建

请使用 **Xcode 16 或更高版本**（含 Swift 6）。打开一次 Xcode，按提示安装所需组件。第一次构建需要联网下载 Swift 依赖。

```sh
git clone --depth 1 https://github.com/shiaho777/MacBottle.git
cd MacBottle
xcodebuild -project MacBottle.xcodeproj -scheme MacBottle -configuration Debug \
  -derivedDataPath .build/xcode CODE_SIGN_IDENTITY="-" build
open .build/xcode/Build/Products/Debug/MacBottle.app
```

这些命令会在本机签名并打开 Debug 版应用。如果已有源码，在仓库根目录执行最后两条命令即可。

## 更多资料

| 我想做什么 | 从这里开始 |
| --- | --- |
| 推荐游戏、反馈失效链接 | [填写游戏反馈](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml) · [维护游戏目录](../../docs/GAME_CATALOG.md) |
| 了解游戏启动过程 | [项目架构](../../docs/ARCHITECTURE.md) · [Wine 引擎分发](../../docs/ENGINE_DISTRIBUTION.md) · [运行验证记录](../../docs/RUNTIME_VALIDATION.md) |
| 对比图形后端或测试 ARM64 Wine | [基准测试指南](../../scripts/benchmarks/README.md) · [ARM64 Wine](../../docs/RUNTIME_VALIDATION.md#arm64-wine) |
| 报告应用故障、参与开发 | [提交故障报告](https://github.com/shiaho777/MacBottle/issues/new?template=bug.yml) · [贡献指南](../../CONTRIBUTING.md#中文贡献指南) · [路线图](../../PROJECT_PLAN.md) · [构建状态](https://github.com/shiaho777/MacBottle/actions/workflows/Build.yml) |

## 许可与致谢

MacBottle 衍生自 Isaac Marovitz 创建的 [Whisky](https://github.com/Whisky-App/Whisky)，采用 [GPL-3.0](../../LICENSE) 许可。上游项目与作者信息见 [NOTICE](../../NOTICE)。应用可检测本机已有的 D3DMetal，安装包不包含该组件。游戏与封面版权归各自权利人所有。
