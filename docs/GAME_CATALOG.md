# 游戏目录维护指南

[English](#maintaining-the-game-catalog)

[游戏目录文件](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json)是「发现游戏」的数据来源。只想自己玩时，直接在「游戏」中添加文件夹、ZIP 或 EXE。个人文件、启动设置和存档保存在本机，添加本地游戏不需要改目录。

## 收录一款游戏

1. 从开发者或获授权的发布方找到公开提供的 Windows ZIP。选择固定版本的 HTTPS 直链，确保不需要登录、平台客户端、外部游戏数据或临时下载凭据。请勿提交游戏文件、付费内容镜像或破解补丁。
2. 把 ZIP 下载到仓库外。解压前记录原文件的字节数、SHA-256 和压缩包内的 EXE 路径。以下示例假设文件保存在「下载」文件夹。

   ```sh
   archive="$HOME/Downloads/powder.zip"
   stat -f %z "$archive"
   shasum -a 256 "$archive"
   unzip -Z1 "$archive" | grep -i '\.exe$'
   ```

3. 在 MacBottle 中选择这个 ZIP。如果出现多个程序，选游戏主程序，避免选中卸载器或配置工具。确认首次启动后能进入游戏，退出后断网从「我的游戏」重开。提交时说明芯片、系统、引擎和验证范围。
4. 复制目录中一个游戏对象，按下表填写。保留顶层 `schema: 1`，每次修改目录将 `revision` 加一。更新版本时保持 `id` 不变。删除失效来源时也要增加 `revision`。
5. 运行下方的校验。合入 GitHub 仓库的 `main` 后，已支持该目录的应用可通过「更新游戏目录」获得变化。GitHub 的静态文件缓存可能稍有延迟。

| 字段 | 填写方式 |
| --- | --- |
| `id` | 稳定且唯一的短名称，如 `powder-toy`。用小写英文字母、数字和短横线，以字母或数字开头，最多 80 个字符 |
| `title` | 正式游戏名称，最多 120 个字符 |
| `genre` | 可选分类，填写 `action`、`adventure`、`puzzle`、`strategy`、`simulation`、`racing` 或 `other`。省略时显示为「其他」 |
| `keywords` | 可选的搜索词数组，建议填写中文别名、简称和玩法。最多 24 个词，每个词 1 至 64 个字符 |
| `summary`、`summaryZH` | 英文玩法介绍和可选的中文介绍 |
| `cover` | 封面对象，填写图片文件名 `file`、校验值 `sha256`，以及可选的纵向取景位置 `focusY` |
| `version` | 下载包对应的版本字符串 |
| `homepage` | 公开的 HTTPS 发布页，便于用户确认来源 |
| `download` | 指向原发布方 ZIP 的 HTTPS 直链，路径以 `.zip` 结尾 |
| `bytes`、`sha256` | 原 ZIP 字节数和 64 位小写十六进制 SHA-256 摘要 |
| `executable` | 从 ZIP 根目录到主程序的相对路径，保留顶层文件夹和大小写，以 `/` 分隔 |

## 添加封面

1. 优先选用有权分发的官方横幅、宣传图或游戏标题画面，在[封面来源](GAME_COVERS.md)中记录来源和署名。请勿将图片外链直接写进游戏目录。
2. 将静态 JPEG 或 PNG 放到 [Covers](../MacBottleKit/Sources/MacBottleKit/Games/Covers)，文件名必须为 `<id>.jpg` 或 `<id>.png`。单张不超过 3 MiB，宽高各不超过 4096 像素。建议使用宽高比为 2∶1 的图片。
3. 用 `shasum -a 256` 计算图片文件的摘要。把文件名和小写摘要写入 `cover`，参照 [catalog.json](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json) 中的条目。图片偏高时用 `focusY` 调整取景，0 表示顶部，0.5 表示居中，1 表示底部。
4. 更新封面时同步修改摘要，并增加目录修订号。应用在用户手动刷新时从同一仓库获取有变动的图片。更新失败仍可使用随应用发布的封面。

## 校验目录

从仓库根目录执行。第一条命令使用本地测试数据。第二条可选，把各条目对应的 ZIP 以 `<id>.zip` 命名后放入同一目录，可以检查真实压缩包、入口和校验值。两条命令都不会启动 Windows 程序。

```sh
cd MacBottleKit
swift test --filter 'InstallerStagingTests|InstalledGameRegistryTests'
MACBOTTLE_GAME_ARCHIVES="$HOME/Downloads/macbottle-games" swift test --filter testDownloadedCatalogPackages
```

只验证个别游戏时，用逗号分隔目录中的 ID。下面的命令只读取 `supertux.zip` 和 `unciv.zip`，也不会启动游戏。

```sh
MACBOTTLE_GAME_ARCHIVES="$HOME/Downloads/macbottle-games" MACBOTTLE_GAME_IDS=supertux,unciv swift test --filter testDownloadedCatalogPackages
```

「推荐顺序」沿用 JSON 中的数组顺序。多词搜索会同时查找名称、中英文简介、分类和关键词，所有词都匹配才会显示。请用实际能帮助找到游戏的别名，不要填无关词。

## 下载与离线使用

- 应用内置一份目录。手动刷新会从 GitHub 读取目录 JSON 和需要补充的封面。只有格式正确、修订号更高的目录才会写入缓存。刷新失败时仍可用上次有效目录或内置目录。
- 下载由用户发起。文件大小、SHA-256 或主程序路径不匹配时停止导入。校验值用于核对文件一致性，请另外核实发布者身份和分发权限。
- 支持未加密的普通 ZIP，最多 50,000 项，压缩包及解压后总大小分别不超过 128 GiB。不能包含软链接、越界路径或仅大小写不同的同名文件。游戏扫描以 10 层目录为限。
- 游戏解压到应用支持目录中的 `Games` 子目录。刷新或移除目录条目不影响已经安装的副本。更新目录不会自动更新本机游戏。
- 本地文件夹直接在原位置运行。导入 ZIP 后可删除原 ZIP。「从游戏库移除」只移除记录。要管理磁盘文件，请先用「在访达中显示」定位游戏目录并备份存档。

## Maintaining the game catalog

[Edit the catalog](../MacBottleKit/Sources/MacBottleKit/Games/catalog.json) to add a publisher-provided, publicly downloadable Windows ZIP with a standalone EXE. Keep game files outside the repository. Verify the source, permission to share the link and offline play before proposing an entry.

1. Use a stable slug as `id`. Keep it across updates. Set `title`, `summary`, optional `summaryZH`, and `version`. Optional `genre` values are `action`, `adventure`, `puzzle`, `strategy`, `simulation`, `racing`, and `other`. Add up to 24 aliases or search terms in `keywords` (64 characters each at most). The default order follows the array.
2. Add a licensed [cover](GAME_COVERS.md) to `Games/Covers/` as `<id>.jpg` or `<id>.png` (one frame, at most 3 MiB and 4096 pixels per side). Record the filename and image digest in `cover.file` and `cover.sha256`. For tall images, `cover.focusY` controls the vertical crop from 0 (top) to 1 (bottom). Set `homepage` to the publisher's HTTPS release page and `download` to the versioned HTTPS ZIP URL. Do not use credentials or expiring URLs.
3. Record the ZIP's byte count in `bytes`, its lowercase SHA-256 in `sha256`, and the exact relative EXE path in `executable`. Include the top-level folder if present.
4. Keep schema 1 and increment `revision` with every change. The commands above check the catalog and optionally verify actual archives named `<id>.zip`. Use `MACBOTTLE_GAME_IDS=supertux,unciv` to check specific IDs only. These tests do not run any game.
5. Test the game through **Add Game**, then relaunch it offline from **My Games**. Report what you tested. After the change lands on `main`, **Refresh Catalog** picks up the new revision. Local games and saves stay untouched.
