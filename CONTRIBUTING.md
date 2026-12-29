# Contributing to MacBottle

[中文贡献指南](#中文贡献指南) · [Player guide](README.md) · [Architecture](docs/ARCHITECTURE.md) · [Roadmap](PROJECT_PLAN.md)

## Where to start

| What you want to do | First step |
| --- | --- |
| Suggest a game, report a broken download or describe a game-specific crash | [Game request](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml). Include the version, publisher page, launch EXE and the last step that worked. |
| Report a problem with MacBottle itself | [Bug report](https://github.com/shiaho777/MacBottle/issues/new?template=bug.yml). Include steps, expected behavior, macOS, MacBottle version and a short log excerpt. |
| Suggest a feature | [Feature request](https://github.com/shiaho777/MacBottle/issues/new?template=feature-request.yml). Describe the task that is difficult today. |
| Add or update a public download | Follow the [catalog guide](docs/GAME_CATALOG.md#maintaining-the-game-catalog). Include the source, checksums, cover credits and offline result. |
| Report a security issue | Follow the [private reporting instructions](SECURITY.md#reporting-a-vulnerability). |

Search [existing issues](https://github.com/shiaho777/MacBottle/issues) before filing a new one. Write issues in English. Use **⌘L** for logs and remove personal paths, credentials and tokens before sharing excerpts.

## From issue to merge

1. Open or reuse an issue for the code, documentation or process change. Describe the expected outcome and how to verify it.
2. Start from up-to-date `main`. Use a short topic branch such as `codex/catalog-fix`. Keep the change focused on one issue where possible.
3. Open a pull request targeting `main`. Use the [PR template](.github/PULL_REQUEST_TEMPLATE.md) to explain what changed, why and what you tested. Include `Fixes #N` or `Closes #N` with the real issue number.
4. Wait for all applicable required checks to pass. If you cannot merge, leave the issue open and link the PR for a maintainer. Merging closes the issue. Opening a PR or finishing CI leaves it open.

The [agent instructions](AGENTS.md) describe maintainer overrides and the exception for automated index commits.

## Local checks

To build and open the app on Apple silicon, follow [Build from source](README.md#build-from-source). The project uses Swift 6, Xcode 16 or later and Swift Package Manager. Install SwiftLint with `brew install swiftlint` for Swift changes.

Run the relevant commands from the repository root. Add regression tests for changes to nontrivial behavior, or explain any missing coverage in the PR.

| Change | Local check | Required PR check when triggered |
| --- | --- | --- |
| App or shared library | `xcodebuild -project MacBottle.xcodeproj -scheme MacBottle -configuration Debug CODE_SIGNING_ALLOWED=NO build` | [xcodebuild Debug](.github/workflows/Build.yml) |
| Core logic or runtime tools | `swift test --package-path MacBottleKit` and `python3 -B scripts/benchmarks/check-runtime.py` | [MacBottleKit tests](.github/workflows/Build.yml) |
| Swift files or lint rules | `swiftlint lint --strict` and `./scripts/check-branding.sh` | [SwiftLint](.github/workflows/SwiftLint.yml) |
| Catalog, game packages or legacy launch settings | `swift test --package-path MacBottleKit --filter 'RecipeTests\|InstallerStagingTests\|InstalledGameRegistryTests'` and the [archive checks](docs/GAME_CATALOG.md#校验目录) | [RecipeLint](.github/workflows/RecipeLint.yml) |
| Documentation only | Preview both languages. Check links, screenshots, commands and UI labels. | Path filters may skip Build. Check any workflows that did run. |

Update the revision in [Games/catalog.json](MacBottleKit/Sources/MacBottleKit/Games/catalog.json) when changing the download list. The app reads this file directly.

## Code and documentation

- Use four spaces, follow the [SwiftLint configuration](.swiftlint.yml) and match neighboring files. Follow the existing file header style, keep public API documentation in DocC and explain any necessary lint exceptions.
- Put user-facing strings in [Localizable.xcstrings](MacBottle/Localizable.xcstrings). Supply the English key and check existing translations before changing terminology.
- Update the [English](README.md) and [Chinese](.github/docs/README_CN.md) instructions together when a workflow changes. Keep screenshots free of personal data.
- Keep game archives, installers, secrets, machine-specific paths and generated builds out of commits. The project excludes virtualization, DRM or anti-cheat bypasses, paid features, analytics and telemetry.
- Contributions use [GPL-3.0](LICENSE). Preserve inherited Whisky attribution and the credits in [NOTICE](NOTICE).

## 中文贡献指南

[使用说明](.github/docs/README_CN.md) · [游戏目录维护](docs/GAME_CATALOG.md) · [开发计划](PROJECT_PLAN.md)

### 先选反馈入口

请先搜索[已有 Issue](https://github.com/shiaho777/MacBottle/issues)。需要新建时，请用英文填写模板。

| 你遇到的情况 | 入口和需要提供的信息 |
| --- | --- |
| 想推荐游戏、下载失效、某个游戏无法运行 | [游戏反馈](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml)。附上游戏版本、官方发布页、主程序路径，以及能运行到哪一步。 |
| MacBottle 界面、容器管理或其他功能异常 | [应用故障](https://github.com/shiaho777/MacBottle/issues/new?template=bug.yml)。提供复现步骤、预期结果、应用与系统版本。按 **⌘L** 打开日志文件夹，摘录相关行并隐去个人路径和凭据。 |
| 想增加一项功能 | [功能建议](https://github.com/shiaho777/MacBottle/issues/new?template=feature-request.yml)。说明现在想完成什么、卡在哪一步。 |
| 想提交一款可公开下载的游戏 | 按[目录维护指南](docs/GAME_CATALOG.md)核对下载源、校验值和封面授权，记录离线测试结果。 |
| 发现安全问题 | 按[安全报告指引](SECURITY.md#reporting-a-vulnerability)私下报告。 |

### 提交改动

1. 为代码、文档或流程改动新建或复用 Issue，写清预期结果和验收方法。
2. 从最新的 `main` 创建主题分支。一次尽量解决一个问题。
3. 向 `main` 提交 PR，按[模板](.github/PULL_REQUEST_TEMPLATE.md)说明改动、原因和测试情况。填写 `Fixes #N` 或 `Closes #N`，把 `N` 换成实际编号。
4. 等本次触发的必检项全部通过再合并。没有合并权限时，把 PR 链接留在 Issue 中交给维护者。合并后才关闭 Issue。代理的交付规则和例外见 [AGENTS.md](AGENTS.md)。

### 如何验证

先按[源码构建说明](.github/docs/README_CN.md#从源码构建)准备 Xcode。修改 Swift 时用 `brew install swiftlint` 安装 SwiftLint。[检查表](#local-checks)列出了从仓库根目录运行的命令和对应的工作流。

- **应用和运行库**要检查 Debug 构建、MacBottleKit 测试和运行工具。修改 Swift 时再检查 SwiftLint 和项目命名。重要逻辑应有回归测试，无法覆盖时在 PR 中说明。
- **游戏目录**要核对 ZIP、主程序和封面，按[校验步骤](docs/GAME_CATALOG.md#校验目录)记录实际结果。CI 中的 `RecipeLint` 也会检查游戏目录。
- **文档**要检查两种语言的链接、截图、命令和界面名称。仅修改文档时，构建可能因路径过滤而跳过。

代码使用四个空格缩进，遵循 [SwiftLint 配置](.swiftlint.yml)。界面文案放在 [Localizable.xcstrings](MacBottle/Localizable.xcstrings) 中。不要提交游戏包、安装程序、密钥、个人路径或构建产物。

项目不包含虚拟机方案、绕过 DRM 或反作弊的功能、付费功能、遥测或用户行为分析。贡献采用 [GPL-3.0](LICENSE) 许可，请保留 Whisky 原作者署名和 [NOTICE](NOTICE) 中的致谢。
