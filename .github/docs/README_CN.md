<div align="center">

<img src="../../MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png" width="96" alt="MacBottle 图标" />

# MacBottle 🍾

### 在 Mac 上畅玩 Windows 游戏。就这么简单。

**MacBottle 用 Wine 在 Apple Silicon Mac 上运行 Windows 游戏。选择已有的游戏文件夹、ZIP 或 EXE，或者从内置目录下载公开发布的游戏。游戏库保存在本机，无需注册账号或关联游戏平台。**

[English](https://github.com/shiaho777/MacBottle/blob/main/README.md) · **简体中文**

[![Release](https://img.shields.io/github/v/release/shiaho777/MacBottle?style=for-the-badge&color=brightgreen)](https://github.com/shiaho777/MacBottle/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/shiaho777/MacBottle/Build.yml?style=for-the-badge&label=CI)](https://github.com/shiaho777/MacBottle/actions/workflows/Build.yml)
[![License](https://img.shields.io/badge/License-GPL--3.0-blue?style=for-the-badge)](../../LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black?style=for-the-badge&logo=apple&logoColor=white)](#系统要求)
[![Chip](https://img.shields.io/badge/Apple%20Silicon-Only-red?style=for-the-badge)](#系统要求)
[![Swift](https://img.shields.io/badge/Swift-6-orange?style=for-the-badge&logo=swift&logoColor=white)](#)

</div>

<p align="center">
  <a href="#快速上手">快速上手</a> ·
  <a href="#为什么选择-macbottle">为什么是 MacBottle</a> ·
  <a href="#能力概览">能力概览</a> ·
  <a href="#你能用它做什么">你能用它做什么</a> ·
  <a href="#完整功能地图">功能地图</a> ·
  <a href="#游戏目录">游戏目录</a> ·
  <a href="#架构">架构</a> ·
  <a href="#路线图">路线图</a> ·
  <a href="#如何参与">如何参与</a>
</p>

---

<!-- Hero 截图占位：截好 docs/assets/hero.png 后在此嵌入。 -->

## 快速上手

1. 首次打开 MacBottle，按向导安装或导入 Wine 引擎。需要 Rosetta 的引擎会提示你安装。
2. 在「发现游戏」或「我的游戏」点「添加游戏」，也可以按 ⌘O。选择含有 Windows 游戏主程序的文件夹、ZIP 或 EXE。也可以直接拖进主窗口。
3. 如果有多个 EXE，选中真正的游戏主程序，确认名称，点击「只添加」或「添加并启动」。以后从「我的游戏」直接打开。

想试试内置目录里的游戏，可以在「发现游戏」选择一款，核对项目主页和下载来源，点击「仅下载」或「下载并启动」。

以上步骤适用于当前源码。[已发布的版本](https://github.com/shiaho777/MacBottle/releases/latest)可能仍使用旧界面。

系统要求：Apple Silicon、macOS 14+（[详情](#系统要求)）。

---

## 为什么选择 MacBottle

- **本地游戏由你管理。** 添加自己的游戏不需要公开上传。MacBottle 会记住启动程序和容器。
- **可以离线玩。** 先准备好 Wine、游戏文件和所需运行库。支持离线的游戏以后可直接从本机启动，游戏自身的联网要求仍然有效。
- **自动准备运行环境。** 根据程序、已安装的引擎和本机运行记录选择配置，优先采用手动设置。
- **免费开源。** 项目采用 GPL-3.0 许可。

---

## 能力概览

盒子里有什么,快速扫一眼。

| 领域 | 亮点 |
| --- | --- |
| **瓶子管理** | 创建、配置、重命名、删除;Pin 快捷方式;每个瓶子独立绑定引擎 |
| **游戏库** | 添加本地文件夹、EXE 或 ZIP，从发布方下载游戏，手动更新 GitHub 目录 |
| **渲染方案** | 自动选择 **D3DMetal**(Apple GPTK)、**DXVK**(异步 + HUD)、**DXMT**(D3D11 → Metal)、**vkd3d-proton**(D3D12 → Vulkan)、**MoltenVK** 或 **WineD3D**;Metal HUD/Trace;DXR 开关 |
| **Wine 引擎层** | 签名引擎目录(MetalSharp Wine 11.17 clean + Wine 11.21 后备),支持导入 CrossOver;可插拔的 `WineEngine` 协议 |
| **启动体验** | wineserver 预热、启动状态反馈、每个程序的运行日志、冻结运行时强制停止、陈旧状态对账 |
| **瓶子内部** | Winetricks 分类动词表、环境变量、Windows 版本与增强同步(msync/esync)、AVX 开关 |
| **集成与工具** | CLI 伴生工具(`MacBottleCmd`)、Finder 中 `.exe` 文件的缩略图预览、着色器缓存清理 |

---

## 你能用它做什么

| 来源 | MacBottle 做什么 | 适合 |
| --- | --- | --- |
| 文件夹或 EXE | 在原目录运行，请保留整个目录 | 免安装游戏 |
| 本地 ZIP | 解压到本机，成功添加后可删除原 ZIP | 打包好的游戏 |
| 发现游戏 | 从发布方下载，校验文件大小、SHA-256 和启动程序 | 无需平台账号的公开游戏 |
| 安装包 | 运行安装向导，必要时手动选择主程序 | 其他 Windows 软件 |
| 经典 32 位老游戏 | `classic32` 运行时画像强制走 WineD3D 路径 | 从未出过 64 位移植的老作品 |
| 非游戏 Windows 应用 | 与游戏完全一样——瓶子不挑食 | 办公工具、实用软件、老共享软件 |

---

## 完整功能地图

MacBottle 的开关比表面看起来多得多。下面按使用场景分组,全部可折叠,保证页面顶部保持清爽可扫读。

<details>
<summary><b>🍾 瓶子管理</b></summary>

- **一键创建** —— 起个名字、选个 Windows 版本,完成。不用输入 prefix 路径,不用编辑配置文件。
- **每个瓶子的独立设置** —— 环境变量、Windows 版本(win10/…)、增强同步(**msync** 默认,或 esync)、AVX 开关、Retina 模式、DXR。
- **引擎绑定** —— 把瓶子固定到某个 Wine 引擎,或交给自动选择(`LaunchEnginePolicy` 每次启动决定)。
- **Pin 快捷方式** —— 把已安装的程序钉到瓶子首页,附带独立的启动环境参数。
- **Winetricks 目录** —— 分类动词表,一键安装(vcrun、dotnet 等)。
- **日常维护** —— 从菜单栏重命名、删除、强制停止瓶子内所有进程。

</details>

<details>
<summary><b>🎮 游戏</b></summary>

- 可以从访达选择用 MacBottle 打开游戏 ZIP。
- 「我的游戏」可以切换封面和列表，下次打开时会保留你的选择。默认按最近启动排序，也可以按最近添加或名称排序。点游戏旁的星标，再点「只看收藏」就能快速找到它。
- 右键点游戏可以改名、更换启动程序或在访达中显示文件。移动游戏文件夹后，点「选择游戏主程序」重新指定 EXE，保存后再点游戏启动。
- 改名只改变游戏库里的显示名称。移除条目会保留游戏文件、存档和容器。
- 更新目录只会更新可供下载的游戏信息和封面。已经安装的游戏不会被覆盖。

</details>

<details>
<summary><b>⚙️ Wine 引擎层</b></summary>

- **`WineEngine` 协议** —— 「这个安装用哪个 Wine」的全部逻辑收敛到一个接口后面;将来换引擎是一行注册表改动,而不是全仓库查找替换。
- **`CrossOverEngine`** —— 第一个具体实现,承接 Whisky/CrossOver 系的打包方式。
- **签名清单目录** —— `engine-manifest.json` 由 Ed25519 签名,现在描述引擎包的展示名、能力、归档格式与安装布局。目录为每个引擎选择最新兼容版本,同版本优先原生 arm64,x86_64 经 Rosetta 保留。新增引擎只需一条签名清单条目。
- **清单驱动安装器** —— 校验摘要后按清单的 `install_layout`(`wine-root` 或 `gcenx-app-bundle`)安装;设置页会列出所有尚未安装的签名引擎包。
- **`LaunchEnginePolicy`** —— 每次启动的决策引擎:扫描 PE 导入 + 运行时画像,优先采用手动指定的引擎,D3DMetal 未安装时优雅降级。
- **临时切换引擎** —— 自动选择只对本次启动生效,你保存的选择事后会恢复。

</details>

<details>
<summary><b>🚀 启动体验</b></summary>

- **Wineserver 预热** —— 游戏启动前先暖引擎,第一次点击不再是干等。
- **启动状态反馈** —— UI 反映真实状态,而不是沉默地转圈。
- **运行日志** —— 每次运行都会写日志,可从界面直接打开(`⌘L` 打开日志文件夹);超过 7 天的旧日志自动清理。
- **强制停止** —— 冻结的 Wine 运行时由宿主侧强制停止,`⌘⇧K` 一键杀掉所有瓶子;游戏进程真正死亡后,过期的「运行中」状态会被自动对账清除。

</details>

<details>
<summary><b>🔌 集成与工具</b></summary>

- **CLI 伴生工具** —— `MacBottleCmd` 把瓶子与启动工作流带进终端,从 App 菜单一键安装。
- **Finder 缩略图** —— 扩展为 Windows 可执行文件在 Finder 中渲染预览。
- **着色器缓存管理** —— 图形异常时,一个菜单项即可杀瓶子并清掉 D3DMetal 着色器缓存。
- **首次启动向导** —— 引导安装 Rosetta 2 与 Wine 引擎下载/安装,全新 Mac 一次坐定,从零到能玩。

</details>

---

## 游戏目录

[游戏目录](../../MacBottleKit/Sources/MacBottleKit/Games/catalog.json)和[封面](../../docs/GAME_COVERS.md)随应用一起发布，离线也能浏览。点击「更新游戏目录」才会从 GitHub 检查新版。游戏 ZIP 直接从发布方下载，无需自建服务器、账号服务或游戏文件托管。

在「发现游戏」中按类型筛选，或选「小包优先」先试试体积小的游戏。搜索框支持中文别名、英文名和玩法关键词，例如「太空 贸易」或「DCSS」。

| 类型 | 游戏与原发布页 |
| --- | --- |
| 动作 | [SuperTux](https://github.com/SuperTux/supertux/releases/tag/v0.7.0.1)、[C-Dogs SDL](https://github.com/cxong/cdogs-sdl/releases/tag/2.5.0) |
| 冒险 | [Dungeon Crawl Stone Soup](https://github.com/crawl/crawl/releases/tag/0.35.0)、[Cataclysm: Dark Days Ahead](https://github.com/CleverRaven/Cataclysm-DDA/releases/tag/0.I-1)、[Brogue Community Edition](https://github.com/BrogueCE/BrogueCE/releases/tag/v1.16) |
| 解谜 | [Enigma](https://github.com/Enigma-Game/Enigma/releases/tag/1.30)、[AAAAXY](https://github.com/divVerent/aaaaxy/releases/tag/v1.8.34) |
| 策略 | [Unciv](https://github.com/yairm210/Unciv/releases/tag/5.0.11)、[OpenHV](https://github.com/OpenHV/OpenHV/releases/tag/20250725) |
| 模拟 | [The Powder Toy](https://powdertoy.co.uk/Download/Build.html?ID=400)、[Endless Sky](https://github.com/endless-sky/endless-sky/releases/tag/v0.11.4) |
| 竞速 | [SuperTuxKart](https://github.com/supertuxkart/stk-code/releases/tag/1.5) |

链接指向游戏原发布页。收录时已核对 Windows ZIP、校验值及启动文件。游戏能否正常运行和离线游玩，还取决于具体的 Mac、引擎与游戏版本。

想增加游戏，请看[游戏目录维护指南](../../docs/GAME_CATALOG.md)。

---

## 架构

```
MacBottle/                  macOS App 目标 —— SwiftUI 视图、瓶子/程序交互
MacBottleKit/               核心库(SwiftPM)—— 模型、Wine 调用、游戏库
  ├─ Games/              游戏目录、下载、ZIP 解压和本地记录
  ├─ Recipe/             兼容之前保存的游戏设置
  ├─ WineEngine/         引擎协议、签名包目录、安装器、启动策略
  ├─ Bottle/             Bottle / Program / 设置模型
  ├─ Wine/               启动协调器、运行日志、强制停止、渲染器环境、优化器
  ├─ NativeBridge/       识别 Windows 程序和准备安装包
  ├─ NativeJava/         launch4j JAR 的 macOS JDK 启动器
  └─ PE/                 Windows PE 解析器(导入、架构、图形 API)
MacBottleCmd/               CLI 伴生工具
MacBottleThumbnail/         Finder 缩略图扩展(PE 文件)
```

本地导入和目录下载共用一套启动流程。MacBottle 通过 Wine 打开选中的 EXE，启动设置保存在对应的容器中。已有游戏可以继续使用原有设置。

完整设计思路见 [`docs/ARCHITECTURE.md`](../../docs/ARCHITECTURE.md)。

---

## 路线图

规划按四条并行 Track 推进——**引擎与分发**、**游戏目录**、**发布工程**、**平台与品牌**——版本号只是检查点:

| 版本 | 状态 | 核心交付 |
| -- | -- | -- |
| v0.1 – v0.5 | ✅ 已完成 | 品牌切换、可运行 `.app`、游戏设置、CI、文档和引擎抽象层 |
| v0.6 | ✅ 已完成 | 用户可切换引擎;第二引擎实现移入引擎 Track 单独评估 |
| v0.7 | ✅ 已发布 | 签名清单驱动的引擎分发;打包/签名工具链;源码更名完成并加守护;首个 GitHub Release |
| v1.0 | 目标 | 正式发布,以明确的完成定义为验收标准 |

完整规划——包括四条 Track 的拆解与明确的不做清单(不做虚拟机、不碰 DRM/反作弊、不分发游戏本体)——见 [`PROJECT_PLAN.md`](../../PROJECT_PLAN.md)。

---

## 系统要求

- **CPU:** Apple Silicon(M1 / M2 / M3 / M4 系列)
- **OS:** macOS Sonoma 14.0 或更高版本
- **推荐:** 16 GB 以上内存,macOS 15 Sequoia 或更高版本

项目仓库维护下载信息和封面，游戏文件由原发布方提供或由用户保存在本机。

> **引擎可用性(2026-11):** 已归档上游的下载地址(`data.getwhisky.app`)现已返回 404,
> MacBottle 因此提供自有签名引擎目录:**MetalSharp Wine 11.17(clean,x86_64/Rosetta)**
> ——内置 DXVK、vkd3d-proton 与 MoltenVK——外加 **Wine 11.21(Gcenx)** 后备引擎,
> 均可从安装向导或设置页直接安装。D3DMetal 永不再分发,仅在本机装有
> Game Porting Toolkit 时检测使用。也可以在 **安装向导 → 导入 Wine 引擎** 复用已有的
> Whisky/CrossOver 安装,或用 [`scripts/build-wine-arm64.sh`](../../scripts/build-wine-arm64.sh)
> 构建原生 ARM64 引擎。

---

## 如何参与

| 通道 | 你做什么 | 工作量 |
| --- | --- | --- |
| **游戏目录** | 收录公开发布的 Windows 游戏 ZIP，提供离线验证结果 | 数小时 |
| **Issue** | 报告故障、失效链接或推荐新游戏 | 几分钟 |
| **代码** | 在 Swift App / MacBottleKit 里修 bug 或做功能 | 数天 |
| **翻译** | 帮助界面文案与文档保持双语(中文 / English) | 视情况 |

所有工作遵循同一条交付闭环——**Issue → PR → main → CI → merge**(Issue 仅在合并时通过 `Fixes #N` 关闭)。完整指南,包括必检 CI 与代码风格,见 [`CONTRIBUTING.md`](../../CONTRIBUTING.md)。

---

## Whisky 传承与致谢

MacBottle 衍生自 [Whisky](https://github.com/Whisky-App/Whisky)(Isaac Marovitz 创建,GPL-3.0,2025-05-11 归档),并站在让「Mac 上的 Wine」成为可能的所有项目肩上:CrossOver/WineHQ、Apple 的 D3DMetal(Game Porting Toolkit)、DXVK-macOS、MoltenVK、wine-msync、Sparkle 等。所有原作者的署名与致谢,完整保留在每一个继承的文件与 [`NOTICE`](../../NOTICE) 中。

## 许可证

[GPL-3.0](../../LICENSE),与上游 Whisky 保持一致。

请注意:Apple 的 D3DMetal 为闭源组件,有其独立的许可条款。MacBottle 不分发 D3DMetal 本身。

<div align="center">

**开源 · 为 Apple Silicon 而生 · 少配置,多游玩**

</div>
