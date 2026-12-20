# MacBottle 运行时实施与验证

## 目标与实施顺序

| 顺序 | 要解决的问题 | 实施与验收方式 |
| --- | --- | --- |
| 1 | 用户点击一次，冷启动可能执行两遍 | 保留前缀就绪检查，移除退出后的自动重启。用临时引擎记录实际启动次数，同时核对成功与失败退出码。 |
| 2 | DLL 复制失败后仍显示渲染器就绪 | 按目标位数检查 PE DLL、部署文件和收据。切换前保存受影响文件，失败时恢复，中断后在下一次启动时恢复。测试损坏、缺件、重试、并发切换以及旧版 DXVK 布局。 |
| 3 | 着色器编译、网络延迟和 FPS 汇总混入帧时间 | 只接受带帧时间标签的逐帧毫秒数。流式收集启动后 stdout 和 stderr 中的逐帧时间，至少 100 个样本后显示统计。90 秒门槛仅用于判断成功会话是否可作为调优依据。 |
| 4 | 游戏之间配置串用，成功配置难以复现 | 为每个程序保存引擎选择，启动时记录引擎版本、所配置的渲染器和整份配方。用同名程序、旧设置迁移、失败记录和版本缺失验证恢复条件。 |
| 5 | 新引擎实验会污染日常使用的容器 | 为 ARM64/FEX 增加独立试运行入口。用同一批 x86-64 Windows 探针逐项测试前缀创建、退出码和 D3D 设备创建。 |
| 6 | 升级语言工具链的收益和兼容性未知 | 保留现有 Swift/SwiftUI 实现，以独立安装包测试 Swift 6.4.3，并与 Xcode 自带工具链比较。 |

## 从三个项目借鉴的机制

**Heroic 把 Wine 版本放在游戏配置里。** 同一个启动器可以为不同游戏选择不同的 Wine。MacBottle 让单个程序的选择优先于容器策略，让配方预处理、真正的 Wine 进程和命令启动共用本次选择。程序路径采用相对容器的身份键，两个目录中的同名 `game.exe` 可以使用不同引擎。首次读取时继承旧版以文件名保存的设置。[Heroic 的实现](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/backend/main.ts)

**Bottles 在修改有状态的环境前创建可恢复的版本。** MacBottle 把这一思路用在最常改写的文件上。一次渲染器切换记录涉及的 DLL、原始备份和收据，失败恢复后仍可重试。已验证的同一部署可以供多个受跟踪的启动共享，切换部署需要独占容器。程序详情页可以重用一次正常退出时记录的引擎版本、渲染器与配方。存档、Windows 注册表、用户启动参数和已安装软件有各自的生命周期，渲染器恢复覆盖本次管理的文件。[Bottles 状态管理源码](https://github.com/bottlesdevs/Bottles/blob/main/bottles/backend/managers/versioning.py)

**MetalSharp-Wine 将指令翻译与图形后端作为两个独立的选择。** ARM64 版借助 FEX 执行 x86 程序，通过 `GRAPHICS_BACKEND` 选择图形路径。MacBottle 调用上游应用的原生入口，为每个实验目录绑定引擎和后端。程序详情页可选择 DXMT、DXVK 或 VKD3D，CLI 使用同一试运行实现。可执行文件从原位置运行，实验隔离的是 Windows 前缀。需要注册表或已安装组件的程序应先在同一试运行目录执行安装程序。[MetalSharp-Wine 11.12 发布页](https://github.com/metalsharp/MetalSharp-Wine/releases/tag/v11.12) [上游使用说明](https://github.com/metalsharp/MetalSharp-Wine/blob/main/README.md)

## 本机验证

2026-12-02，在 Apple M4 Pro、macOS 26.6.2 上使用单独的 Windows 前缀。CPU 探针调用 `ExitProcess(37)`；D3D11 探针请求硬件设备并检查设备、上下文及特性级别；D3D12 探针请求特性级别 11_0 并检查设备指针。图形探针以 0 表示通过。这里测量到设备创建为止。[D3D11 接口](https://learn.microsoft.com/en-us/windows/win32/api/d3d11/nf-d3d11-d3d11createdevice) [D3D12 接口](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/nf-d3d12-d3d12createdevice)

| 路径 | 创建前缀 | x86-64 退出码 | D3D11 | D3D12 |
| --- | --- | --- | --- | --- |
| 当前安装的 Wine 11.10，使用 MacBottle 正常启动入口，容器开启 DXVK | 通过 | 37 | 通过 | 通过 |
| 本地准备的 CrossOver + D3DMetal 引擎，Wine 7.7，直接调用引擎 | 通过 | 37 | 通过 | 通过 |
| 仓库本地的 MetalSharp x86-64 Wine 11.17 包，分别部署包内 DXVK 和 VKD3D | 通过 | 37 | 通过 | 返回 72，设备创建未通过 |
| MetalSharp-Wine 11.12 ARM64/FEX，Wine 11.22，分别选择三个后端 | 三个后端均在 `wineboot` 返回 134 | 未执行 | 未执行 | 未执行 |

ARM64 包 SHA-256 为 `8abd54514996891dddba74f5fe0d1b80ee285efb516dda38f9a6fbb320247a56`。外层 Mach-O 为 arm64，`wine --version` 正常。运行内部 Wine 时，dyld 报告无法映射共享缓存，随后无法加载 `/usr/lib/libSystem.B.dylib`。故障发生在加载 Windows 程序之前。

这些结果支持把引擎作为每游戏的可覆盖配置，并保留已经验证的默认路径。日志的“所配置渲染器”说明启动器选用了哪些 DLL 和环境参数。判断游戏最终加载的模块需要该次运行的加载日志；比较性能还需要同一游戏、同一场景和足够的逐帧样本。本轮没有游戏帧率数据。

## 工具链取舍

保留 Swift、SwiftUI 和 MacBottleKit。Xcode 26.3 自带的 Swift 6.2.4 与单独解包的 Swift 6.4.3 均完成了未签名的 Debug 应用构建，各自运行 273 项核心测试，均为零失败。Swift 6.4.3 的 SwiftPM 验证显式指定了该包中的编译器，应用构建同样指定了该编译器。仓库的 Swift 语言模式、最低系统版本和默认 CI 工具链保持现有设置。本轮得到的是工具链兼容性证据，游戏耗时和帧率需要独立测量。[Swift 官方工具链](https://www.swift.org/install/macos/)

## 原生 Java 图形与全程慢帧验证

在 Apple M4 Pro 上通过 `MacBottleCmd run --by-path` 启动以下程序。Java 图形探针使用 LWJGL 创建 OpenGL 窗口，交替绘制两种颜色，每帧从渲染缓冲区回读像素。[编译与复验步骤](../scripts/benchmarks/README.md#native-java-graphics-and-slow-frames)

| 场景 | 验证结果 |
| --- | --- |
| 普通 JAR 与包含相同 JAR 的 EXE，依赖库位于程序旁 | 两者都以 arm64 Java 运行，无需手填首线程参数。各回读 120 帧，校验和均为 15,300。 |
| 在同一路径用缺少 GLFW 的 JAR 替换完整版本 | 完整版本成功。替换后退出码为 1，日志指出缺少 `libglfw.dylib`。 |
| 在 120 帧的 OpenGL 探针开头与末尾各暂停约 100 毫秒，中间输出超过 13 MiB 文本 | 运行记录保留了全部 120 个帧间隔和两次慢帧。一次复测的 P99 为 101.4 毫秒，最长为 113.8 毫秒。 |
| Windows 图形子系统与控制台子系统的两个 EXE，均开启「捕获 Windows 程序输出」 | 两者退出码均为 0，各自保存 121 个程序输出的样本，唯一的 81 毫秒样本被计为慢帧。 |

帧统计来自程序显式输出的逐帧毫秒数。原生 Metal 探针另外提交了 380 帧，本机的 HUD 日志未提供可用的逐帧记录。上述结果验证了启动兼容性和采集完整性。游戏内存、CPU 和实际显示帧率的比较需要相同游戏、相同场景的对照运行。

## 2026-12-20 启动路径与画面验证

游戏详情、程序列表、命令行和快捷方式都通过 `Program.launchAndWait` 组装启动参数。配方按回放、显式传入、程序保存的顺序取值。自定义命令沿用相同的引擎选择、依赖准备和渲染部署，保留命令本身及转发参数。程序指定的引擎优先于容器，回放会检查原引擎版本。

对于明确的 D3D12 需求，先检查匹配架构的 D3DMetal、VKD3D 或 Wine 内置实现。部署 VKD3D 需要有效的 `d3d12.dll`、`d3d12core.dll` 和 `dxgi.dll`，可使用同一引擎中 DXVK 提供的 DXGI。固定引擎缺少支持时，提示可选引擎。用户可以在程序设置里允许尝试该引擎的默认实现。混合导入 D3D11 和 D3D12 时识别显式启动参数，缺少明确模式时参考同一引擎版本的成功记录。仅由字符串或延迟加载发现 D3D12 不会阻止启动。

用相同的 40 组输入对照了修改前后的选择。每个引擎分别覆盖 D3D11、D3D12 有无配方和容器 DXVK 开关的组合，另有两组 CPU 对照。16 组 D3D12 选择中，单独选择 DXVK 的次数从 2 降为 0。其余 24 组选择均保持一致。以下为选择结果，模拟 DLL 只用于验证决策和部署。

| 固定引擎 | 4 组 D3D12 结果 |
| --- | --- |
| 同时提供 DXVK 与完整 VKD3D 的模拟引擎 | 全部选中 VKD3D |
| 缺少实现的模拟引擎 | 默认提示缺项，开启允许尝试后交由引擎处理 |
| 本机 Wine 11.10 | 使用内置实现 |
| 本机 CrossOver + D3DMetal | 全部选中 D3DMetal |

可在 `MacBottleKit` 下执行 `swift test --filter RuntimeRecoveryTests.testFixedEngineSelectionMatrix`。测试构造四种引擎文件布局，无需安装真实引擎。

在 Apple M4 Pro、macOS 26.6.2 上直接调用本机 CrossOver + D3DMetal 引擎，使用临时前缀。CPU 探针退出码为 37。D3D11 和 D3D12 探针分别完成窗口创建、设备创建、交换链创建、清屏、回读 RGBA 像素 `ff0000ff` 和 `Present`，并在相同前缀再次启动。四次图形进程均正常退出，退出码均为 0。像素从提交前的后台缓冲区读取，没有测量屏幕实际显示或游戏帧率。

本轮未完成 MetalSharp-Wine 16.0 ARM64 真机试跑。临时空间不足时停止下载，未安装到日常引擎目录。使用模拟引擎验证了初始化失败、误返回 37、共享缓存错误、设备 HRESULT 和前缀意外重建的报告逻辑。

## 复验入口

程序详情页的「Wine 引擎」用于日常启动。「上次成功运行的引擎与配方」会在有带版本的成功记录时出现。「ARM64/FEX 隔离试运行」选择后端后会提示选择上游应用，结束后可以查看日志。旧记录缺少所需字段时仍然可以在运行日志中查看。

单独运行一个程序时，`--workspace` 接受尚不存在的目录，或使用同一引擎版本、路径和后端创建的试运行目录。每个目录中的 `prefix` 会保留以供随后重用。

```sh
MacBottleCmd trial --engine-app "/Applications/MetalSharp-Wine.app" \
  --backend dxmt --workspace "$TMPDIR/macbottle-game-trial" "/path/to/game.exe"
```

仓库中的探针脚本会编译三个 Windows 程序，为三个后端分配不同前缀，并写出各自的原始日志和 `results.json`。CPU 验证失败时，该前缀跳过后续图形测试。运行需要 Xcode 命令行工具以及 LLVM 的 `lld-link` 或 Rust 工具链的 `rust-lld`。

```sh
python3 scripts/benchmarks/probe-fex.py \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd \
  --engine-app "/Applications/MetalSharp-Wine.app" \
  --linker /path/to/lld-link --output "$TMPDIR/macbottle-fex-results"
```

完整图形验证使用 Zig 或带 Windows SDK 头文件的 MinGW 交叉编译器。可重复指定 `--backend` 选择目标组合。省略该选项时分别使用 DXMT、DXVK、VKD3D 的独立前缀。在 macOS 27 及以上，具备对应组件时可指定 `--backend d3dmetal` 或 `--cross-architecture`。

```sh
python3 scripts/benchmarks/probe-fex.py \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd \
  --engine-app "/Applications/MetalSharp-Wine.app" \
  --graphics-cc /path/to/zig --backend dxmt \
  --output "$TMPDIR/macbottle-present-$(date +%s)"
```

`engine.json` 保存系统、引擎版本、入口文件摘要和请求的翻译器。入口摘要只标识该文件。实际加载的模块以探针能观察到的模块路径为准，不能从请求参数推断翻译器。每次运行在 `results.json` 记录阶段、退出码、错误和原始日志位置。首次画面成功后才复验第二次启动，若第二次重新执行了 `wineboot`，会报告 `prefix-reuse` 失败。出现共享缓存加载错误时停止后续后端。未运行的组合没有通过记录。

## P1 运行证据与帧稳定性

运行记录分别保存 Mac 硬件架构、Wine 进程架构、Windows 程序位数、预期翻译器和图形后端。引擎回退会保留原因。实际模块证据仅来自进程输出，未看到加载记录时保留空值。MetalSharp 的 `dxmt` 选项对应 Mullion，与普通 DXMT 分开处理。[上游使用说明](https://github.com/metalsharp/MetalSharp-Wine/blob/main/docs/USAGE.md)

程序和配方详情显示最近一次对应记录的验证范围。正常退出只证明启动，大于等于 100 个有效样本后才单独标明程序帧时间或 Metal 显示间隔。慢帧按目标帧预算的两倍统计，未指定目标时参考 60 FPS。两种来源分别展示，保留历史 33.3 ms 计数。旧记录缺少版本证据时显示未验证。

游戏版本优先取匹配的 Steam 清单，其次取 PE 文件版本。文件标识还关联大小、修改时间和状态变更时间。组件按内容计算 SHA-256，配方和影响启动的配置单独计算摘要。游戏、配方、引擎、组件、系统、芯片或配置变化后需重新验证。检测范围限于程序文件、已知清单、所选运行库和启动配置，未覆盖所有资源包与模组。

新程序由游戏管理帧队列，旧设置继续生效。选择依据见[已有四轮队列测量](../scripts/benchmarks/README.md#dxvk-frame-queue-depth)。状态缓存按容器、程序、引擎、游戏版本、系统和图形组件隔离，同一版本复用。仅在库中检测到对应变量时指定[DXVK 着色器缓存目录](https://github.com/doitsujin/dxvk#environment-variables)。保留用户指定的目录和禁用选项。DXVK 日常运行降低 [MoltenVK 日志量](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Configuration_Parameters.md#mvk_config_log_level)，仍记录警告和错误。

### 2026-12-20 真机测量

Apple M4 Pro、macOS 26.6.2、Wine 11.10、DXVK 1.10.3-async，同步编译。用 MacBottleCmd 启动独立前缀中的 [D3D11 着色器探针](../scripts/benchmarks/d3d11-shaders.c)，种子 16202741。每组 64 个间隔，每个间隔提交 4 次绘制，合计 1,024 次像素校验无误。

| 条件 | P50 毫秒 | P95 毫秒 | P99 毫秒 | 超过 33⅓ 毫秒 |
| --- | ---: | ---: | ---: | ---: |
| 首次使用新种子 | 127.29 | 181.24 | 231.77 | 64 |
| 同一种子二次运行 | 14.48 | 58.54 | 130.07 | 5 |
| 进一步预热后，同步提交 | 13.00 | 24.38 | 26.27 | 0 |
| 进一步预热后，异步提交 | 10.01 | 20.58 | 27.38 | 0 |

每个条件各一次。首次和二次运行复用了同一目录，状态缓存文件为 53,211 字节。结果包含驱动及系统缓存的影响，无法据此拆分本次代码带来的增益。同步提交的 P95 和渲染线程 CPU 时间都更高，保留现有异步提交策略。这些间隔包含绘制、像素回读与提交开销，不能推算真实游戏 FPS。

在 Swift 优化构建中回放 26,888,192 字节混合日志。优化前后均提取 10,240 个样本、1,024 个慢帧，P99 均为 50 毫秒。单次耗时由 3.153 秒降到 0.038 秒，测量仅覆盖日志解析。

### ARM64 引擎与后端对照

使用 [MetalSharp Wine 17.0](https://github.com/metalsharp/MetalSharp-Wine/releases/tag/v17.0) 完整 ARM64 包，核对发布方的 SHA-256 并通过 macOS 深度验签。原生 arm64 的 MacBottleCmd 和 Wine 运行 x86-64 Windows 程序。首次试跑时 Wine 已返回成功，注册表稍后才写入。现在仅在首次初始化后等待非空注册表，最多 15 秒，已就绪的前缀直接启动。

在相同机器与引擎上固定 FEX，分别使用 Mullion 和 DXVK 的新前缀。CPU 探针都收到预期退出码 37。Mullion 完成 D3D11、D3D12 的首次与二次绘制，每次都报告 FEX 模块、正确像素、成功 Present 和正常退出。DXVK 的 D3D11 单帧探针曾在 Present 后以 133 退出。显式释放图形对象并在销毁窗口前释放交换链后，该探针首次和二次均正常退出。

用同一份 D3D11 多着色器程序和种子 1 进一步验证。首轮采集进程映射，确认 FEX 与所选后端的库文件。每次计时包括 64 个间隔，统计采用最近秩百分位数。

| 后端 | 条件 | 正确像素 | P95 毫秒 | P99 毫秒 | 超过 33⅓ 毫秒 |
| --- | --- | ---: | ---: | ---: | ---: |
| Mullion | 首次 | 256/256 | 31.83 | 37.84 | 1 |
| Mullion | 二次 | 256/256 | 13.66 | 14.47 | 0 |
| DXVK 3.2.1 | 首次 | 0/256 | 无效 | 无效 | 无效 |
| DXVK 3.2.1 | 二次 | 0/256 | 无效 | 无效 | 无效 |

像素错误仅在该 ARM64 包和这项负载中观察到，未确定根因。单帧能绘制无法证明整场游戏正确。随后用修正后的脚本和新前缀跑通 Mullion 七项检查，驱动缓存可能已预热，未将这轮结果计入首次数据。日常引擎保持原有选择。

`--shaders` 启用像素校验及帧间隔测量。脚本保留原始二进制报告，像素错误、采样不完整或进程异常时不采纳成绩。重新运行使用新输出目录。比较后端时固定翻译器，比较翻译器时只指定一个后端。

```sh
python3 scripts/benchmarks/probe-fex.py \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd \
  --engine-app "/Applications/MetalSharp-Wine.app" \
  --graphics-cc /path/to/zig --backend dxmt --backend dxvk --shaders \
  --output "$TMPDIR/macbottle-backends-$(date +%s)"
```

[上游建议 ARM64 使用 macOS 27](https://github.com/metalsharp/MetalSharp-Wine/blob/main/docs/INSTALL.md)。本机为 macOS 26.6.2，尚未验证 macOS 27 的 CrossArchitecture。在具备该组件的 macOS 27 上，将上面的 `--backend dxvk` 替换为 `--compare-translators`，分别使用两个前缀。请求 CrossArchitecture 却检测到 FEX 或未取得所需模块证据时，不作已验证的翻译器对照。

## P2 像素正确性与帧稳定性

### 2026-12-20 复验结论

已定位上一节的 DXVK 漏画。MetalSharp 的 [DXVK 选项](https://github.com/metalsharp/MetalVulkan/blob/main/dxvk/src/dxvk/dxvk_options.cpp) 默认允许异步编译。[图形管线实现](https://github.com/metalsharp/MetalVulkan/blob/main/dxvk/src/dxvk/dxvk_graphics.cpp#L1023-L1047) 在需要新管线时可以排队编译并立即返回空句柄。旧版隔离试运行未指定此项。复现时预热的 24 次绘制全部正确，首个新着色器的预期像素为 `0x780000ff`，回读为清屏黑色 `0x000000ff`。进程正常退出，64 个测量间隔中每个间隔都有错帧。

ARM64 隔离试运行现在默认设置 `DXVK_ASYNC=0` 与 `dxvk.enableAsync = False`。允许已就绪的着色器和管线复用缓存，遇到未完成的管线时等待绘制。可按程序显式选择异步编译。队列深度、帧率上限、缓存开关及手动选择的 MoltenVK 策略会传入试运行。已有容器、用户指定的日常引擎与用户手写的 DXVK 配置保留。

Apple M4 Pro，macOS 26.6.2，MetalSharp Wine 17.0 arm64，FEX，DXVK 3.2.1。固定 x86-64 程序、种子 1 和同一个隔离前缀。首次初始化超过 120 秒，延长等待后复用前缀，下面的绘制记录都已进入程序阶段。

| 模式 | 正确像素 | P50 毫秒 | P95 毫秒 | P99 毫秒 | 渲染区间 CPU 毫秒 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 显式允许异步编译 | 0/256 | 无效 | 无效 | 无效 | 无效 |
| 等待编译，接续上一轮缓存 | 256/256 | 10.16 | 18.81 | 33.20 | 480 |
| 等待编译，同前缀二次启动 | 256/256 | 8.33 | 8.83 | 15.89 | 380 |
| 等待编译，禁用 DXVK 缓存 | 256/256 | 8.47 | 19.33 | 25.44 | 430 |

首轮同步绘制前，日志只发现 1 条管线记录。二次启动时报告了 256 个着色器和 257 条已记录管线。日志中的记录数不能用作实际完成预编译的数量。[上游管线回放实现](https://github.com/metalsharp/MetalVulkan/blob/main/dxvk/src/dxvk/dxvk_pipeline_replay.cpp) 将回放数据写入着色器缓存目录。MacBottle 在试运行前缀内按程序、构建、系统和设备隔离此目录。关闭 DXVK 缓存也会关闭回放，已有文件不删除。单次禁用不清除驱动或系统缓存。

### 本机 Wine 11.10 与 DXVK 1.10.3-async

普通启动路径使用独立前缀及游戏配置，逐项检查实际环境变量。着色器种子 23162741，等待编译，每组 256 次像素回读正确。首次运行、复用缓存、禁用缓存的 P95 依次为 59.61、9.13、12.48 毫秒，渲染区间 CPU 时间为 850、230、440 毫秒。首次运行 64 个间隔均超过 33⅓ 毫秒，后两组均为零。状态缓存文件为 53,211 字节。

固定 960 × 540、每像素 1,024 次迭代、垂直同步、无额外 CPU 忙等。先回读校验图像，预热 1 秒再测 4 秒。下表记录相邻 Present 返回的间隔。每秒提交数和显示帧率分别测量，本轮没有屏幕显示间隔数据。

| 队列深度 | 快速数学 | 同步提交 | 每秒提交 | P95 毫秒 | P99 毫秒 |
| --- | --- | --- | ---: | ---: | ---: |
| 继承游戏 | 1 | 0 | 86.62 | 22.35 | 23.48 |
| 1 | 1 | 0 | 86.59 | 21.76 | 23.00 |
| 2 | 1 | 0 | 83.49 | 22.66 | 24.21 |
| 3 | 1 | 0 | 81.71 | 23.70 | 25.15 |
| 继承游戏 | 不注入 | 不注入 | 75.53 | 17.54 | 24.91 |
| 继承游戏 | 2 | 0 | 82.08 | 22.76 | 25.22 |
| 继承游戏 | 1 | 1 | 81.80 | 14.89 | 19.23 |

单轮中同步提交的 P95 较低，随后固定其他参数，按每对反转顺序做 5 对复核。同期存在其他主机负载和磁盘活动，复核结果只在本组内比较。

| 提交方式 | 每秒提交中位数 | P95 中位数 | P99 中位数 | 超过 33⅓ 毫秒的间隔总数 |
| --- | ---: | ---: | ---: | ---: |
| 异步提交 | 67.92 | 26.70 ms | 34.75 ms | 28 |
| 同步提交 | 60.41 | 27.66 ms | 48.21 ms | 42 |

保留异步队列提交的原默认值。着色器编译是否等待、CPU 如何提交队列是独立参数。[MoltenVK 参数说明](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Configuration_Parameters.md) 中快速数学的值 2 允许着色器约束优化，支持程度取决于所用驱动版本。以上只确认参数已传入，不推定旧版驱动实现了新版所有特性。

### 复验与按游戏回退

在仓库根目录运行。每次指定新的输出目录，普通引擎脚本使用本机已安装的 MacBottle 基础引擎，自动创建单独的主目录和容器。建议把测试输出放到空间充足的目录，保留 `results.json`、原始 `.bin` 和对应日志。

```sh
python3 scripts/benchmarks/bench-dxvk.py \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd --graphics-cc /path/to/zig \
  --iterations 1024 --seconds 4 --seed 23162741 --output "$TMPDIR/dxvk-matrix-$(date +%s)"
```

加上 `--compare-submit --rounds 5` 只复核两种提交方式。设置 `--iterations 640 --cpu-micros 6500` 可以改为混合负载。额外设备复验时保持种子、迭代数、CPU 时间、采样时长及引擎组件一致，分别保留每台设备的结果。

```sh
python3 scripts/benchmarks/probe-fex.py \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd \
  --engine-app "/Applications/MetalSharp-Wine.app" \
  --graphics-cc /path/to/zig --backend dxvk --shaders --timeout 420 \
  --output "$TMPDIR/fex-dxvk-$(date +%s)"
```

可加 `--dxvk-async` 验证旧行为，或加 `--no-dxvk-cache` 单独检查无 DXVK 缓存时的正确性。像素错误时脚本返回失败，并保留首个实际颜色与预期值。即使进程退出码为 0，也跳过无效成绩。

实际游戏使用相同存档、路线、画质、分辨率和限帧，分别采集两次运行。程序详情可以改回游戏默认队列、恢复 MacBottle 的 MoltenVK 选项、重新启用缓存，或选择同步着色器编译。试运行中未手动指定 MoltenVK 选项时使用上游驱动设置。运行日志里选中两条记录，点击「比较性能」。同一程序、游戏版本、组件、配方、设备、系统和帧率目标下，按程序帧时间与 Metal 显示记录分别比较。每个来源每次须至少有 100 个样本。游戏内场景与画质需自行保持一致，程序无法从日志判断这些条件。

本轮只有一台 M4 Pro，未取得带版本快照且可重复的完整游戏场景，未完成基础款芯片或 macOS 27 设备复核。现有结果只覆盖所列探针，不据此评级游戏或宣称真实游戏 FPS 增幅。
