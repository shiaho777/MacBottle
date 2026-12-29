# Whisky → MacBottle 品牌化迁移清单

这份清单记录应用更名和图标替换进度，以及升级时需要保留的旧版标识。

**重要原则：** 代码层面的大改名已完成（`MacBottle.xcodeproj`、`MacBottleKit`、`MacBottleCmd`、`MacBottleThumbnail`，以及全部 Swift 源文件头）。为兼容已有安装和保留署名，GPL 许可正文中的 "Whisky"、磁盘上的 `WhiskyWineVersion.plist`、旧版 `com.isaacmarovitz.Whisky` 恢复路径、`@AppStorage` 键与历史本地化键保持不变；这些是**有意冻结**的兼容面，不是未完成的改名。`scripts/check-branding.sh` 会在 CI 中阻止源文件头或 target 名回归到上游名称。

## 应用名称、图标与更新渠道

| 位置 | 改动内容 | 状态 |
| --- | --- | --- |
| `README.md` | 重写为 MacBottle 品牌，保留 Whisky 致谢 | ✅ 已完成 |
| `MacBottle/Info.plist` → `CFBundleDisplayName` | `Whisky` → `MacBottle`（由 target 名 `MacBottle` 经 `PRODUCT_NAME` 生成） | ✅ 已完成 |
| `MacBottle/Info.plist` → `CFBundleName` | `Whisky` → `MacBottle`（由 target 名 `MacBottle` 经 `PRODUCT_NAME` 生成） | ✅ 已完成 |
| `MacBottle.xcodeproj` → `PRODUCT_BUNDLE_IDENTIFIER` | `com.isaacmarovitz.Whisky` → `app.macbottle.MacBottle`（含 Cmd / Thumbnail 变体）+ 源码里 fallback 同步更新 | ✅ 已完成 |
| 应用图标 | [掌机 Mac](MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png) 覆盖 16 至 1024 像素。欢迎页、侧边栏和关于页面读取应用图标。 | ✅ 已完成 |
| Finder 扩展 | [EXE 缩略图角标](MacBottleThumbnail/Icons.xcassets/Icon.imageset/512R512x1.png) 与应用图标一致 | ✅ 已完成 |
| 应用更新源 | 通过 GitHub Releases 检查更新，见[发布指南](docs/RELEASE.md) | ✅ 已完成 |
| Crowdin 配置（`crowdin.yml`） | 暂时保留，后期切换到 MacBottle 自己的 Crowdin 项目 | ⏳ |
| `LICENSE` | 保持逐字不动（GPL-3.0 禁止修改）。衍生声明另放 `NOTICE` 文件 | ✅ 已完成 |

## 代码与构建目标

| 位置 | 改动内容 | 状态 |
| --- | --- | --- |
| Xcode project 与 target 名 | `Whisky` → `MacBottle` | ✅ 已完成 |
| Swift Package `WhiskyKit` | → `MacBottleKit` | ✅ 已完成 |
| CLI `WhiskyCmd` | → `MacBottleCmd`，命令名 `macbottle` | ✅ 已完成 |
| Extension bundle `WhiskyThumbnail` | → `MacBottleThumbnail` | ✅ 已完成 |
| Swift 源文件头 | `Whisky` / `WhiskyKit` / `WhiskyCmd` / `WhiskyKitTests` / `WhiskyThumbnail` → `MacBottle` 对应名称 | ✅ 已完成 |
| Swift 源码中的 `Whisky` 字样 | 除下方冻结兼容面外均已改名 | ✅ 已完成 |
| 改名回归防护 | `scripts/check-branding.sh`，由 SwiftLint CI 执行 | ✅ 已完成 |

## 保留的署名与兼容标识

- 所有致谢、贡献者信息、Copyright 头
- GPL 许可正文中的 "Whisky" 字样（衍生作品署名）
- Git 历史中引用的原作者 commits
- 上游依赖（CrossOver、Sparkle、DXVK 等）的名称与链接
- 磁盘兼容标识：`WhiskyWineVersion.plist`（引擎版本文件，已有安装和上游构建都依赖该文件名）
- 旧版安装恢复路径：`com.isaacmarovitz.Whisky`
- `@AppStorage` 兼容键：`checkWhiskyWineUpdates`
- 引擎展示名中的上游署名：`CrossOver Wine (Whisky build)`

## GPL-3.0 合规要点

作为 Whisky 的衍生作品：

1. ✅ 源码公开：本项目在 GitHub 开源
2. ✅ 协议一致：继续用 GPL-3.0
3. ✅ 署名保留：README、文档、LICENSE 保留 Isaac Marovitz 和原始贡献者署名
4. ✅ 衍生关系见 [README](README.md#license-and-credits) 和 [NOTICE](NOTICE)，保留 [LICENSE](LICENSE) 原文。
