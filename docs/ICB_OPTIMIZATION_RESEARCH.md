# MacBottle 的 D3D12 间接绘制与统一内存

2026-12-21 · 研究与实验设计。范围为 Apple Silicon、ARM64/FEX、Mullion 和 Metal。本次仅查阅公开资料、审阅补丁并做容量计算，没有运行游戏、编译引擎或提交 GPU 工作。

## 决策

先验证一次峰值中有多少字节来自可分块的索引绘制，以及同一时刻有多少个缓冲区尚未退役。若主要分配来自切换顶点或索引缓冲区的复杂签名，当前分块条件会排除它们，应优先研究该签名和批处理。若确实命中普通索引绘制，保留固定四槽方案作对照，另做按原顺序紧凑写入的 CPU 模型。实验补丁继续默认关闭。

这三项工作各自解决不同的问题。

| 目标 | 控制变量 | 失败信号 |
| --- | --- | --- |
| 降低峰值 | 单块槽数、每槽字节、同时存活的块数、闲置保留量 | 单块缩小，但同一时刻存活字节、系统压力或换出增加 |
| 降低执行开销 | 有效执行范围、空槽重置、扫描次数、渲染阶段切换 | 绘制正确，但 GPU 时间或 P99 帧时间恶化 |
| 保持正确性 | 命令顺序、索引语义、状态和资源生命周期 | 少画、旧命令重现、颜色或深度差异、跨队列覆写 |

## 外部证据怎样改变设计

- [Mullion 的按需执行改动](https://github.com/dttdrv/mullion/commit/134170f5900f63a8b17b258899afea8eacfd5655)保留最坏容量，每条绘制执行一个主槽，越界补零和地址回绕才产生附加命令。作者报告 M4 的 `execute_indirect_vbib` 探针每帧 GPU 时间在 Metal 4 从 0.70 降到 0.54 ms，在 Metal 3 从 0.79 降到 0.61 ms。该实现把附加命令放到所有主绘制之后。这与当前分块补丁的顺序不同，且本地分块排除改写 VB/IB 的签名，不能套用这些收益。[后续竞态修复](https://github.com/dttdrv/mullion/commit/9184bae4618e18cfe1acb92523bfd6f9fca94bfb)还说明，超出动态计数的线程清空槽位可能覆盖其他线程刚写的命令。
- [Mullion 的描述符优化](https://github.com/dttdrv/mullion/commit/b589b4ecdff20e098c8d37de1bca40721bbfc533)曾将特定绘制的每槽开销从 1,172 降至 876 字节。[最高绑定索引](https://github.com/dttdrv/mullion/commit/a357cb1be036a28d3bb9145a237825b0680a90a1)也有影响。先核对[项目固定版本的分配器](https://github.com/aaf2tbz/mullion/blob/aaa41972c174813945813c72a7f56af0abf2d8fb/src/d3d12/d3d12_command_allocator.cpp#L669-L721)与生成的实际绑定，按描述符分别测量。不能把上游已做的改动再计为新增收益，也不能用一种签名的每槽成本预测全部签名。
- [Apple WWDC23](https://developer.apple.com/videos/play/wwdc2023/10125/)和 [Mullion 的小批量路径](https://github.com/dttdrv/mullion/commit/ad7cb0d30bd974d1d78c9ef18046ffd217d52b15)提示应保留简单、小批量的直接间接绘制。[vkd3d-proton](https://github.com/HansKristian-Work/vkd3d-proton/releases)针对频繁更新状态、现有拆分优化失效的复杂 ExecuteIndirect 使用批处理。可借鉴按签名分流的思路，Vulkan 的同步实现和收益不能直接搬到 Metal。
- [Decoupled Fallback 研究](https://escholarship.org/uc/item/0bk9z4bt)在 Apple M1 Max、M3 上展示了可移植的单遍前缀和，[GPUPrefixSums](https://github.com/b0nes164/GPUPrefixSums)提供多个实现作参考。独立扫描的吞吐不能代表包含索引解析与 Metal 命令写入的端到端耗时。先用分阶段扫描建立基线，避免线程组等待尚未调度的组。仅在扫描确实是瓶颈时评估单遍方案。
- [Mesa KosmicKrisp 的兼容性记录](https://docs.mesa3d.org/drivers/kosmickrisp/workarounds.html)列出了特定芯片上间接调度和内存屏障的异常案例。可据此设计跨芯片回归，尚无证据表明本机 Mullion 触发了相同问题。

## 初版静态审查发现

以下五项记录初版补丁的行为。后续实现已修改托管门槛、预算和事件交接，当前行为及模拟结果见[验证记录](RUNTIME_VALIDATION.md#metal-4-事件交接与小容量-icb)。

1. [分块入口](../scripts/benchmarks/mullion-chunks.patch)只报告首次命中。显式渲染阶段、活动查询、UAV、谓词、多视图、改写 VB/IB 等条件会使请求走原路径。历史 638 MiB 分配尚未与具体签名关联。仅看到 v3 日志不能确认分块生效。
2. [D3D12 分配器](../scripts/benchmarks/mullion-allocator.patch)与[桥接层](../scripts/benchmarks/mullion-icb.patch)均以超过 65,536 槽为大型私有 ICB 门槛。分块入口本身检查 `Managed(slots)`。直接改成 65,536 槽会使分块不命中，原请求可能重新申请大块。原请求若超过门槛，仍受原有预算约束。建议显式标识托管分块并让两端共享同一判定，对 65,535、65,536、65,537 做边界检查。
3. [调度器](../scripts/benchmarks/mullion-icb-chunks.hpp)最多处理 32 块。目前 1,048,576 条索引绘制刚好可分，增加一条就走原路径。低内存模式应在任何路径分配前核算完整请求，无法容纳时明确报告失败，禁止截断、自动扩大申请或反复拉起游戏。
4. [v3 池](../scripts/benchmarks/mullion-icb-pool.h)中 `live` 已含 `idle`，同一时刻的非闲置字节为两者之差。两个独立峰值不能直接相减。24 GiB 设备闲置上限 1 GiB，若余量充足，理论上能留一块 638 MiB 或十一块 86.5 MiB。小块也可能累积，应同时记录按规格的复用距离、闲置时间、退役与重新分配次数。先比较每类至多保留一个和现行策略，再决定是否调整。当前新建前每槽预估 1,024 字节，创建后才知道实际大小，预估值不能充当硬上限。
5. 同一分配器按序使用、命令列表仍在执行、对象已退回空闲池是三种不同状态。引用计数和结束编码都不足以证明 GPU 已完成。应单独验证同队列的写后读、读后写，以及跨队列再次借出前的完成条件。

## 先把容量与执行范围分开计算

采用[已有验证记录](RUNTIME_VALIDATION.md)的合成输入。最大和实际计数均为 240,000，假定没有额外命令，原始容量按 16,384 槽向上对齐到 966,656。历史单块 668,942,336 字节仅用于等比例估算。下表的块数是调度计划，驱动最终的渲染阶段数仍需测量。

| 方案 | 单块槽数 | 单块估算 | 计划块数 | 累计执行范围内的槽数 |
| --- | ---: | ---: | ---: | ---: |
| 原路径，按需执行 | 966,656 | 637.95 MiB | 1 | 240,000 |
| 当前分块，固定四槽 | 131,072 | 86.50 MiB | 8 | 960,000 |
| 分块内按序紧凑写入 | 131,072 | 86.50 MiB | 8 | 240,000 |
| 更大块内按序紧凑写入 | 262,144 | 173.00 MiB | 4 | 240,000 |

单块容量缩小 86.44% 已是现有模型的结论。紧凑写入在这个例子中只把执行范围缩短 75%，没有额外缩小单块容量。GPU 未必为每个空槽付出相同成本。若八块都未退役且分别分配，合计约 692 MiB，反而超过原来单块的 638 MiB。此为反例，实际并发度未知。比较时应计入扫描临时区、其他同帧命令列表和渲染附件。

### 第一阶段，固定上限内保序写入

按[微软 ExecuteIndirect 规则](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/nf-d3d12-id3d12graphicscommandlist-executeindirect)将实际条数钳制到上限，无计数缓冲时取上限。逐块先判断原始计数是否超过起点，再做无符号减法，参数地址采用检查过的 64 位字节运算。只在整个调用结束时按[间接绘制状态规则](https://learn.microsoft.com/en-us/windows/win32/direct3d12/indirect-drawing)清理签名修改过的状态。

1. 对本块每条有效输入，复用[固定版本解析规则](https://github.com/aaf2tbz/mullion/blob/aaa41972c174813945813c72a7f56af0abf2d8fb/src/d3d12/d3d12_command_signature.cpp#L520-L590)，确定主命令及越界补零、地址回绕、回绕后补零的存在性。记录所需槽数 `nᵢ = 1 + eᵢ`，其中附加数在 0 到 3 之间。先保持主槽行为不变，不主动删除零长度绘制。
2. 按输入顺序计算排他前缀和 `offsetᵢ = Σⱼ<ᵢ nⱼ`。各线程只写自己的区间，附加命令紧跟对应主命令。执行范围长度为所有 `nᵢ` 之和。32,768 条输入即使每条都用四槽也不会超过 131,072 槽。每条一个 32 位偏移需 128 KiB，另计组摘要、分类信息和对齐。
3. 区间内每个槽必须有确定内容，空主槽显式重置，超出有效计数的线程不得清除别人拥有的槽。空块也必须产生确定的零长度范围。禁止 CPU 同步读回计数。比较分类两遍读取参数和保存紧凑分类结果的成本。
4. 这只保证分段的排列次序。跨段三角形、条带连续性、索引重启、实例与基顶点仍需独立验证。如果拆成多条 Metal 绘制会改变图元装配，应排除相关情形，或研究仅为异常区间重建索引数据并维持单次绘制。不能仅凭掩码模拟通过就放开支持。

### 第二阶段，仅在阶段切换确实昂贵时研究跨块紧凑排列

先在 GPU 上建立整次调用的组级累计槽数，再把有序命令流分段写入受预算限制的 ICB。若允许在命令之间切分，非空块数理论下限为总槽数除以块容量向上取整。上述无附加命令的例子为两块，最坏仍需八块。若要求一条输入的所有分段同块，必须处理块尾剩余一到三槽的情况。

[Metal 动态执行范围](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder/executecommands%28buffer%3Aindirectbuffer%3A%29)能在 GPU 上决定执行长度。CPU 仍可能预编码八块，后六块即使长度为零，也可能付出阶段切换以及附件存取成本。先测[Apple 分块渲染架构](https://developer.apple.com/documentation/metal/tailor-your-apps-for-apple-gpus-and-tile-based-deferred-rendering)上的颜色、深度、模板和 MSAA [加载与保存行为](https://developer.apple.com/documentation/metal/customizing-render-pass-setup)。如果带宽开销占主导，在预算允许时优先比较较大块，避免继续缩小块。

## 设备端必须证明的条件

- [Metal 4 渲染编码器](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder)明确指出，执行 ICB 的外层命令没有对应阶段，内部命令按各自阶段处理。为每个复用对象跟踪计算写入、绘制读取、下次覆写的依赖，覆盖 ICB、动态执行范围和临时绑定数据。核查范围地址四字节对齐及资源驻留。按[Apple 同步规则](https://developer.apple.com/documentation/metal/synchronizing-passes-with-a-fence)审查同队列跨阶段的 fence，Metal 4 跨队列使用事件或可证明的完成通知。检查零条绘制和提前失败路径。
- [MTLBlitCommandEncoder 的优化接口](https://developer.apple.com/documentation/metal/mtlblitcommandencoder/optimizeindirectcommandbuffer%28_%3Arange%3A%29)要求完整执行已优化区间。不能先优化整块，再按动态计数执行其中一段。[Metal 4 对应接口](https://developer.apple.com/documentation/metal/mtl4computecommandencoder/optimizecommands%28buffer%3Arange%3A%29)公开说明较少，先独立验证。消除冗余命令也不保证返还已分配内存。

## 验证与进入自动优选的顺序

1. **低内存，当前可做。** 扩展[现有 CPU 模型](../scripts/benchmarks/check-mullion-chunks.cpp)，按流生成 16/32 位索引与实际参数，模拟 4 GiB 边界而不分配大数组。加入从满块到空块的复用、随机线程完成顺序、每条零到三个附加命令、跨块透明混合、部分失败和延迟退役。使用独立的逐索引参考，逐项比较命令、图元、颜色与深度。对相同输入还要比较原路径与分块路径，差异用 D3D12 参考结果裁决。
2. **先准备观测。** 按签名、描述符、请求容量和回退原因聚合字节，记录每次峰值时各类占比、同时在用块、闲置块和未完成提交。区分逻辑请求、实际新建和命中复用。GPU 计数与附加命令分布仅在已有完成通知后抽样读取。没有可靠计数时标为未知。
3. **内存充足且允许设备测试后。** 先用离屏小探针检查绘制顺序、深度、模板、跨帧残留和 GPU 验证错误。以相同硬件、系统、引擎、分辨率、画质和缓存条件交替比较原路径、固定四槽与同容量紧凑方案，每轮只改一个变量。正确性通过后才比较块容量。出现内存压力、持续新增换出、预算拒绝或 GPU 错误立即停止，不自动重启。不要为复现历史大块而主动制造压力。
4. **最终决策。** 缺图像验证或有崩溃、丢绘制、内存超限的配置不参与性能优选。其余按重复测量的峰值、P95/P99、1% Low 和启动稳定性评估，报告波动与样本量。差异落在重复运行的波动范围内时保留已验证配置。结果限定游戏版本、芯片、系统和引擎版本，基准工具单独记录。本机 macOS 26.6.2 沿用现有运行日志与 Instruments，macOS 27 可按 [WWDC26](https://developer.apple.com/videos/play/wwdc2026/388/) 接入 metalperftrace。
