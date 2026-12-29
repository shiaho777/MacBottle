# 游戏目录维护指南

[English](#maintaining-the-game-catalog) · [浏览游戏与封面](GAME_COVERS.md) · [查看目录文件](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json)

| 你的目标 | 从哪里开始 |
| --- | --- |
| 只在自己的 Mac 上玩 | 按 **⌘O** [添加本地游戏](../.github/docs/README_CN.md#添加游戏)，无需修改仓库。 |
| 推荐游戏或报告链接失效 | 用英文填写 [Game request](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml)，附原发布页、版本和遇到的问题。 |
| 新增或更新「发现游戏」里的条目 | 按下方步骤核对 Windows ZIP、更新目录和封面，再按[贡献指南](../CONTRIBUTING.md#中文贡献指南)提交。 |

## 核对下载源

选用开发者或获授权发布方提供的固定版本 Windows ZIP。链接须公开、稳定，下载和启动无需商店账号、平台客户端或额外的游戏数据。包内应有解压后可直接启动的游戏主程序。仅包含安装器的 ZIP 不适合收录。

把下载的文件放在仓库外，保留原始压缩包。以 The Powder Toy 为例，在 macOS 终端执行以下命令，依次查看字节数、SHA-256 和全部 EXE 路径。

```sh
archive="$HOME/Downloads/powder.zip"
stat -f %z "$archive"
shasum -a 256 "$archive"
unzip -Z1 "$archive" | grep -i '\.exe$'
```

打开 MacBottle，按 **⌘O** 选择同一份 ZIP。确认哪个 EXE 能进入可玩场景，退出后断网，再从「我的游戏」启动一次。记录芯片、macOS、Wine 引擎和实际测试结果。只做过压缩包校验时，请注明尚未验证游玩或离线启动。

## 更新目录

在 [catalog.json](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json) 中复制一个现有条目。保留 `schema` 为 `1`，每次修改、删除游戏或更换封面都将顶层 `revision` 加一。更新同一款游戏时保留原 `id`。整个 JSON 文件上限为 4 MiB。

| 字段 | 填写方法 |
| --- | --- |
| `id` | 唯一且稳定，如 `powder-toy`。最多 80 个字符，只用小写英文字母、数字和短横线，以字母或数字开头。 |
| `title`、`version` | 正式名称（最多 120 个字符）和对应 ZIP 的版本字符串。 |
| `summary`、`summaryZH` | 用一句英文介绍玩法。建议同时填写中文简介。 |
| `genre` | 可选。使用 `action`、`adventure`、`puzzle`、`strategy`、`simulation`、`racing` 或 `other`。省略时显示为「其他」。 |
| `keywords` | 可选。最多 24 个别名、简称或玩法关键词，每个 1 至 64 个字符。 |
| `homepage`、`download` | 发布页与 Windows ZIP 直链。两者都使用 HTTPS，直链路径以 `.zip` 结尾。不要包含凭据、临时令牌或片段标识。 |
| `bytes`、`sha256` | 原 ZIP 的字节数（整数）和 64 位小写十六进制摘要。重新打包会改变摘要。 |
| `executable` | 主程序在 ZIP 内的完整相对路径。保留顶层目录和大小写，用 `/` 分隔，例如 `SuperTux-portable/bin/supertux2.exe`。 |
| `cover` | 写入图片的 `file`、`sha256` 和可选的 `focusY`。封面有自己的校验值。 |

「推荐顺序」沿用数组顺序。搜索会同时查看名称、ID、中英文简介、分类和关键词，所有搜索词都匹配才会显示。

## 添加封面

1. 选用有权分发的游戏宣传图、官方横幅或原版标题画面。把原始 JPEG 或 PNG 存入 [Covers](../MacBottleKit/Sources/MacBottleKit/Games/Covers)，命名为 `<id>.jpg` 或 `<id>.png`。使用静态单帧图片，文件不超过 3 MiB，宽和高各不超过 4096 像素。横版 2∶1 最适合卡片。
2. 在仓库根目录执行 `shasum -a 256 MacBottleKit/Sources/MacBottleKit/Games/Covers/powder-toy.jpg`，把示例文件名换成自己的。把小写摘要写进 `cover.sha256`。用 `focusY` 调整纵向取景，`0` 靠上、`0.5` 居中、`1` 靠下。
3. 在[游戏与封面来源](GAME_COVERS.md)中补齐游戏版本、下载大小、主程序和图片署名。旧目录可以缺少封面，仓库测试要求每个随包条目都有对应的图片。

## 校验目录

以下命令均从仓库根目录单独执行。测试不会启动 Windows 程序。先检查目录、内置封面、导入流程和本机记录。

```sh
swift test --package-path MacBottleKit --filter 'InstallerStagingTests|InstalledGameRegistryTests'
```

要核对实际下载的 ZIP，请将原包按 `<id>.zip` 命名，放入同一目录。下面只检查 `supertux.zip` 和 `unciv.zip`。去掉 `MACBOTTLE_GAME_IDS` 一行可检查整个目录，此时每个游戏都需要对应的 ZIP。

```sh
MACBOTTLE_GAME_ARCHIVES="$HOME/Downloads/macbottle-games" \
MACBOTTLE_GAME_IDS=supertux,unciv \
swift test --package-path MacBottleKit --filter testDownloadedCatalogPackages
```

未设置 `MACBOTTLE_GAME_ARCHIVES` 时，真实压缩包测试会跳过。提交时请分别说明目录测试、真实 ZIP 校验和离线游玩的结果。仓库只收录来源信息与获准分发的封面，请勿提交游戏文件或安装包。

## 更新后如何生效

- 变更合入 `main` 后，在「发现游戏」点「更新游戏目录」。应用只缓存有效且修订号更高的目录，并按需获取封面。GitHub 的静态文件可能短暂延迟。刷新失败时仍可使用上次有效的目录或内置目录。
- 用户选择下载后，应用检查 ZIP 大小、摘要和主程序路径。不匹配时会停止导入。摘要只能核对文件是否与目录记录一致，仍须单独确认发布方和来源。
- 支持普通、未加密的 ZIP。最多 50,000 项，压缩包和解压后的总大小分别不超过 128 GiB。软链接、越界路径和仅大小写不同的重复路径都会被拒绝。主程序扫描深度上限为 10 层。
- 更新目录不会更新、删除或替换用户已安装的游戏。已安装的同一条目会在「发现游戏」中隐藏。查看新条目前请先检查「我的游戏」。

## Maintaining the game catalog

[Browse titles and artwork](GAME_COVERS.md) · [Catalog JSON](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json) · [Report a game](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml)

To play a local game, use [Add Game](../README.md#add-a-game). To publish a source for **Discover Games**, follow these steps.

1. **Check the publisher.** Choose a stable HTTPS URL for a publicly available, standalone Windows ZIP. It must run without a store account, client or additional game data. Keep the original archive outside the repository. Use the [inspection commands](#核对下载源) to read its size, digest and executable paths.
2. **Test the package.** Import the ZIP with **⌘O**, choose the main game EXE, play a scene and quit. Disconnect and relaunch from **My Games**. Record the chip, macOS version, Wine engine and how far you got.
3. **Edit the entry.** Keep schema 1 and increment the top-level `revision` for every change, including removals and cover updates. Keep the same unique `id` across versions. Use up to 80 lowercase letters, digits and hyphens, starting with a letter or digit. Set `title` (up to 120 characters), `version`, `summary` and, if available, `summaryZH`. The array determines the default order. The entire catalog must fit within 4 MiB.
4. **Make it searchable.** Optional `genre` values are `action`, `adventure`, `puzzle`, `strategy`, `simulation`, `racing` and `other`. Add up to 24 aliases or useful search terms in `keywords`, each 1–64 characters.
5. **Verify the files.** Set `homepage` to the publisher's HTTPS page and `download` to the versioned HTTPS ZIP link. Record the original archive's `bytes`, lowercase `sha256` and exact relative `executable` path, including any top-level directory. Use forward slashes. Keep the main EXE within 10 levels. Avoid encrypted archives, symlinks, duplicate paths and installer-only ZIPs. The limits are 50,000 entries and 128 GiB each for compressed and expanded data.
6. **Credit the artwork.** Add a permitted single-frame JPEG or PNG to [Covers](../MacBottleKit/Sources/MacBottleKit/Games/Covers) as `<id>.jpg` or `<id>.png`. Limit it to 3 MiB and 4096 pixels per side. Set `cover.file`, the image's own `cover.sha256` and optional `cover.focusY` from 0 (top) to 1 (bottom). Update [the game list and credits](GAME_COVERS.md).
7. **Run the [catalog checks](#校验目录).** Run each command from the repository root. The archive test skips unless `MACBOTTLE_GAME_ARCHIVES` points to a folder containing `<id>.zip` files. Omit `MACBOTTLE_GAME_IDS` to check every title. Tests inspect archives without launching Windows programs. Report test results and actual offline play separately in your [PR](../CONTRIBUTING.md).

After merging into `main`, use **Refresh Catalog**. Only a valid, newer revision replaces the local catalog. Updates leave installed files and saves in place.
