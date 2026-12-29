# MacBottle 项目路线图

> Fork 自 [Whisky](https://github.com/Whisky-App/Whisky)(GPL-3.0,已归档)。面向 Apple Silicon 的现代 Wine 图形化封装,由社区持续维护。

## 项目信念

**代码即作品,仓库即展品。**

我们不做社区运营、不做独立域名、不做媒体 push、不做 SEO、不做赞助、不做周边。
我们把仓库本身做到工程师看了会尊敬的程度,让开发者自己找上门、自己提 PR、自己把它带到更多地方。

## 唯一的问题

让 Windows 游戏在 Apple Silicon 上跑起来。

## 技术边界

| 做 | 不做 |
| -- | -- |
| Bottle 管理(继承 Whisky) | 虚拟机方案 |
| Wine / CrossOver / GPTK 启动链(继承 Whisky) | 自研 DX→Metal 翻译层 |
| **独立游戏库**，本地文件与公开下载源 | 内核态反作弊 |
| **引擎分发自主权**(不寄生于已归档上游的基础设施) | 分发游戏本体 |
| 发布工程(签名、公证、自动更新) | 云服务、付费功能 |
| Apple Silicon / macOS 15+ 新 API 适配 | |
| 中英双语一等公民的 UI 与文档 | |

## 独立游戏库

- 「我的游戏」保存在本机。用户选择游戏文件夹、ZIP 或 EXE 后，MacBottle 记住主程序和容器。
- 「发现游戏」来自[静态游戏目录](MacBottleKit/Sources/MacBottleKit/Games/catalog.json)。GitHub 保存公开下载源和校验信息，发布方提供游戏文件。无需自建服务器或平台账号。
- 用户手动刷新目录。游戏与运行库准备完成后，支持离线的游戏可从本机打开。
- 旧版游戏关联仅用于现有安装的兼容。新增游戏按[游戏目录维护指南](docs/GAME_CATALOG.md)收录。

## 下一阶段开发顺序

| 阶段 | 核心任务 | 验收重点 |
| --- | --- | --- |
| P0 | 导入游戏、核验下载源、识别目标进程 | 安装与游玩分流，目录条目与启动程序匹配，进程交接不重复启动 |
| P1 | ARM64/FEX 正式集成、Mullion、统一运行记录 | 能区分请求和实际加载的运行库，保留旧容器和可回退配置 |
| P2 | 跨引擎性能对比、真实游戏基准测试 | 固定场景与设置，报告帧时间、1% Low、启动和崩溃情况，独立记录基准工具结果 |
| P3 | 游戏目录更新、本机历史最优配置、智能运行决策 | 尊重显式选择，按游戏版本、系统、硬件和引擎匹配证据，说明失败与回退原因 |
| P4 | KosmicKrisp、MetalFX、低延迟和多级缓存 | 分离变量比较冷启动和热启动，同时检查画面、延迟和内存压力 |
| P5 | 脱敏兼容性报告、硬件分级和版本回归 | 导出前可检查脱敏结果，按硬件和版本对照同一工作负载 |

以上为开发优先级。当前实测范围与限制见[运行验证记录](docs/RUNTIME_VALIDATION.md)。

## 工作方式:四条 Track

规划按 track 并行推进,版本号只是检查点。每条 track 由追踪 Issue 承载,一切改动仍走 Issue → PR → main → CI 闭环([AGENTS.md](AGENTS.md) / [CONTRIBUTING.md](CONTRIBUTING.md))。

### Track A · 引擎与分发

- ✅ v0.4:`WineEngine` 协议抽象,`CrossOverEngine` 为首个实现
- ✅ 用户可切换引擎:`WineEngineRegistry` 持久化、Settings 切换 UI、D3DMetal 变体引擎、`LaunchEnginePolicy` 自动选型
- 🚧 **引擎分发自主权(v1.0 硬前置)**:已归档上游的服务器(`data.getwhisky.app`)自 2026-11 起返回 404。
  - ✅ 自有清单:`engine-manifest.json` 由 Ed25519 签名,公钥内置于 `Info.plist`(`MBEngineManifestPublicKey`),CI 每周重签,详见 [`docs/ENGINE_DISTRIBUTION.md`](docs/ENGINE_DISTRIBUTION.md)。
  - ✅ 不再向已归档上游发起引擎更新检查;安装向导提供本地导入、旧 Whisky 引擎复用、经签名清单校验的开源 Wine 回退包与 ARM64 自建脚本。
  - 🔜 剩余:自有的 CrossOver 兼容引擎包(含 D3DMetal/DXVK 支持)作为一条签名清单条目发布。客户端目录、安装器与打包工具均已就绪;剩余部分是构建/授权资产,不再阻塞 v0.7。
- ✅ **引擎目录清单驱动**:`engine-manifest.json` 升级到 schema 2,描述引擎包的展示名、类型、能力、归档格式与安装布局;`EnginePackageCatalog` 按清单选择最新兼容版本(同版本优先 arm64,x86_64 经 Rosetta 保留),`EnginePackageInstaller` 按 `install_layout` 下载、校验并安装。新增引擎只需一条签名清单条目,不再新增 Swift 子类。
- ✅ **引擎打包/发布工具**:`scripts/package-engine.sh` 产出归档,`scripts/add-engine-release.py` 写入清单并重签,流程见 [`docs/ENGINE_DISTRIBUTION.md`](docs/ENGINE_DISTRIBUTION.md)。
- 🔜 第二个引擎实现(纯上游 Wine):依赖自建 Wine 构建流水线,成本高,单列评估、可推迟;GPTK2 因 Apple 授权不可再分发,维持"运行时本地检测"模式不变。

### Track B · 独立游戏库

- 本地导入与公开下载共用同一套主程序识别和启动流程。
- 为目录中的每款游戏保留稳定的 ID 和明确的版本，在变更时核验来源和完整性。
- 继续收集不同芯片、系统和引擎上的离线启动及游玩记录。

### Track C · 发布工程

- ✅ **真实更新渠道**:已移除 Sparkle,改为 `AppUpdateChecker` 读取 GitHub latest-release API(跳过草稿与预发布),发现新版本时引导用户到 Release 页面下载。`MARKETING_VERSION` 已在首个公开 Release 前从继承的 `2.3.5` 下调为 `0.7.0`,因此 `v0.7.0` 同时是项目版本和首个 tag(见 [`docs/RELEASE.md`](docs/RELEASE.md))。
- 🚧 **Release 工作流**:`.github/workflows/Release.yml` 已就绪,`v*` tag 触发 Release 构建,密钥存在时签名 + 公证 + staple,并上传 `MacBottle.zip` 与 SHA-256 到 GitHub Release。剩余:配置 Apple Developer 密钥并在干净的 Mac 上验证首个公证包。
- 🔜 **v1.0 完成定义**:经过公证的正式包、可用的自动更新渠道、内置游戏有离线验证记录、双语文档齐备。满足后才算"正式发布"。

### Track D · 平台与品牌

- ✅ 内部大改名已完成:target 名、`WhiskyKit` → `MacBottleKit`、CLI、扩展 bundle、全部 Swift 源文件头。`scripts/check-branding.sh` 已接入 SwiftLint CI,防止回归。
- ✅ 兼容面已冻结并写入 [MIGRATION.md](MIGRATION.md):GPL 许可正文、`WhiskyWineVersion.plist`、`com.isaacmarovitz.Whisky` 恢复路径、`checkWhiskyWineUpdates` 键、上游署名。这些不再视为"未完成改名"。
- 🔜 macOS 15+ 新 API 适配(持续)
- 🔜 中英双语 UI 文案与文档补齐(持续)

## 版本检查点

| 版本 | 状态 | 核心交付 |
| -- | -- | -- |
| v0.1 – v0.4 | ✅ 已完成 | 品牌切换 + 可编译 .app;Recipe 系统;CI schema-lint + 文档 + Recipe UI;引擎抽象层 |
| v0.5 | ✅ 已完成 | 远程配方同步(三个子阶段:数据层 → 同步引擎 → diff UI) |
| v0.6 | ✅ 已完成 | 用户可切换引擎;第二引擎移入 Track A 单列评估,不再阻塞本检查点 |
| v0.7 | ✅ 已发布 | 签名清单驱动的引擎分发(schema 2 + 目录 + 通用安装器 + 打包工具);内部改名收尾并加回归防护;首个 `v0.7.0` GitHub Release |
| v1.0 | 目标 | 正式发布,以 Track C 的完成定义为验收标准 |

v1.0 之后:**只合 PR,只做引擎层维护。** 游戏目录由社区共同维护。

## 交付纪律

所有改动遵循 **Issue → PR → main → CI → merge** 闭环(Issue 仅在合并后通过 `Fixes #N` 关闭)。编码代理遵循 [`AGENTS.md`](./AGENTS.md),人类贡献者遵循 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

## 许可

- 本项目:**GPL-3.0**(继承自 Whisky,永久)
- D3DMetal:Apple 闭源,不随包分发,运行时检测本地 GPTK
- CrossOver:沿用 Whisky 的打包格式;已归档上游不再提供下载,自有分发与是否迁移纯上游 Wine 由 Track A 推进

## 致谢

永久保留对 Whisky、CrossOver、Wine、D3DMetal、DXVK、MoltenVK 等上游项目的署名。详见 `NOTICE` 与 [`README.md`](README.md)。
