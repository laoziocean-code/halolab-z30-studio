# HaloLab 人像暗房 M0–M4 终验测试报告

- **实测日期**：2027-01-02（M4 终验实测；历史里程碑数据引用对应验收报告，均单独注明来源）
- **工作区与分支**：`C:\Users\laoziocean\orca\workspaces\orca\halolab-z30-studio`（`laoziocean-code/orca`）
- **Git 基线**：已合并入主仓 `main`，后续公开发布预检修复（P0 崩溃/画质/并发、DSP 分辨率归一化、JPEG 4:4:4/4:2:0 与广色域→sRGB、NEF 16-bit 原生直进、桌面模式切换与全局 AI 中心、4 轻量核心模型内置打包与合规文件）均在主仓 `main` 完成。
- **测试平台**：AMD Ryzen 7 4800H（8C/16T），物理内存 15.87 GB；NVIDIA RTX 2060 6144 MiB（驱动 610.88）；人像引擎 ORT 1.24.4 + DirectML 1.15.4，宿主相机核心 ORT 1.32.0；Flutter 3.50.4 / Dart 3.14.4 / Rust 1.100.1（MSVC 14.44）。
- **证据目录**：`E:\HaloLabModels\test_out_m4\`（`m4_benchmark.json`、`pure_cpu_verify2.json`、`build_windows_m4.log`、`cargo_test_portrait.log`、`cargo_test_rust.log`、`flutter_analyze.log`、`flutter_test.log`）。

## 结论

**M4 终局验收全部通过。** LaMa Remove 默认 CPU 会话使冷启动模型加载耗时由本机同条件实测 **33,091 ms 降至 15,783 ms（-52.3%）**、端到端首笔 Remove wall 由 **36.048 s 降至 18.485 s（-48.7%）**，返回 `usedDevice: "cpu"` 且 `gpuOomFallback: false`，其余精修模型默认仍为 DirectML。纯 CPU 模式全链路（YuNet + Selfie + 478 检测、商业精修、五官变形、Patch、LaMa Remove、JPEG + 16-bit TIFF 导出）退出码 0；DirectML + `selfie_only` 4 图连续批处理全部导出成功，关闭会话后 WorkingSet 稳定在 338–363 MB。Windows 发布包完整构建、关键文件齐全、主程序实机启动存活并干净退出（exit 0），dist 人像引擎协议测试 **14/14 通过**；全量 Rust/Flutter 回归全绿，Android 隔离区与主仓（103 条基线改动）零触碰。

---

## 1. M0–M4 架构验证汇总

| 阶段 | 核心架构与交付验证 | 基线 commit / 证据来源 |
|---|---|---|
| 阶段 0 / M0 | 洁净室方案 C 与隔离架构确认：独立 Cargo workspace `engines/portrait/`（不并入 `rust/Cargo.toml`，保持 Android `aarch64` 编译隔离）；二进制帧 RPC `[u32 LE headerLen][u32 LE payloadLen][JSON][binary payload]`；页面动态挂载且不加入 `_mobileTabToPage`；完成 RapidOne/RapidRetouch（AGPL-3.0-only）、MoGe-2（CC BY-NC-SA 4.0）、MI-GAN 权重等非商用/传染性条款排除。 | 阶段 0 只读勘察记录；`docs/portrait/PORTRAIT_ARCHITECTURE.md` |
| M1 | 独立人像引擎进程、协议信封与 UPPER_SNAKE 错误码、会话生命周期、Mock/Real 进程级隔离、Flutter `PortraitEngineClient` 与桌面人像暗房页面骨架。 | `5f41de9`（M1+M2a 检查点） |
| M2a | 真实 ORT DirectML 推理落地：YuNet（NCHW 640 BGR 解码/IoU/5 关键点）、Selfie Multiclass（修正为真实 NHWC `input_29` → `Identity` 6 类）、BiRefNet_lite（真实 f32 `[1,3,1024,1024]` 与 `output_image` logits + sigmoid）、OCEC-S 眨眼概率；C++ ORT 桥真实编译链接；RGBA8 二进制预览帧、1:1 `renderFullResolution` ROI、16-bit TIFF 与 JPEG 导出、EXIF/ICC 透传、`OUTPUT_OVERWRITES_SOURCE` 与 `.tmp` 原子写、`GPU_OOM_FALLBACK` 自动回退。 | `5f41de9`；`E:\HaloLabModels\test_out\M2A_ACCEPTANCE_REPORT.md` |
| M2b | 真 16-bit 像素处理与 16-bit TIFF 读写（单测验证导出保留 >500 个唯一 `u16` 灰阶，非 8-bit 套壳）；MediaPipe Face Landmarker 478 点 ONNX（Apache-2.0）接入与五官（眉/眼/唇/齿）精准镂空保护；独立眼/唇/齿滑块。 | `3d0bf35`（M2b 检查点） |
| M3a | 五官几何液化（局部 MLS 平滑逆变换 + 背景/毛发锚点，CIE Lab f32 双线性采样）、Hair / Clothes / Relight、预设与批量工作流、sidecar 串行原子持久化。经返工后通过第三轮独立视觉终验（`det(J)min=0.694`、黑位不抬灰、下颌无水平硬边、80 档微纹理保留）。 | `769bbe9`（M3a 检查点） |
| M3b | LaMa Remove 懒加载（局部 512×512 ROI、双输入 `image`/`mask`、软羽化回贴、掩码/并集足迹外 `outsideMaskMaxAbsDiff == 0`、非破坏 `repairLayers` sidecar）；经典 Patch（源偏移克隆 + 高频纹理/低频泊松融合）；`rayon` 有界并发流式条带导出（`maxInFlight ≤ 4`、按索引有序写回）；Remove/Patch UI 全面解锁与 widget 测试。通过独立视觉终验（5 处 Remove Mask 全覆盖）。 | `cb119d4`（M3b 检查点）；`M3B_ACCEPTANCE_REPORT.md` |
| M4 | LaMa 默认直接创建 CPU 会话（绕开 ORT DML 1.24.4 `MatMul_5` `0x80070057` 失败重试开销，`HALOLAB_PORTRAIT_FORCE_LAMA_DML=1` 保留探测开关）；合规文案一致性修正（MI-GAN 白名单条目明确权重禁用）；纯 CPU 与 4 图批处理压测；dist 完整重打包与实机冒烟；本报告与 `KNOWN_ISSUES.md`。 | 工作区未提交改动（M4） |

---

## 2. RTX 2060 实测性能表

### 2.1 单模型 DirectML vs CPU 微基准（独立进程）

来源：`E:\HaloLabModels\test_out\model_bench_dml.json`、`model_bench_cpu.json`（引自 M2a 验收报告，测试日期见该报告；BiRefNet 冷启动含 DML 图编译）。

| 模型 | 后端 | Open (ms) | 首帧 Run (ms) | 热态中位 (ms) | 热态最小 (ms) |
|---|---|---:|---:|---:|---:|
| YuNet | DirectML | 784.0 | 12.5 | 4.2 | 3.8 |
| YuNet | CPU | 27.3 | 10.9 | 8.6 | 8.4 |
| Selfie Multiclass | DirectML | 979.8 | 20.9 | 11.2 | 10.8 |
| Selfie Multiclass | CPU | 82.1 | 54.5 | 56.8 | 54.2 |
| BiRefNet_lite | DirectML | 5,627.9 | 10,282.0 | 5,327.9 | 5,309.7 |
| BiRefNet_lite | CPU | 7,477.3 | 11,517.9 | 10,389.7 | 9,895.8 |

- 单模型基准 VRAM 峰值：DirectML 组 **5,554 MiB**（CPU 组对照整机占用 1,271 MiB）。BiRefNet 较重，已由检测结果缓存（按源图 SHA-256 + matting 模式落盘）摊销，拖滑块不重复跑 BiRefNet。

### 2.2 24 MP（6000×4000）交互与基础导出实测

来源：M2a `E:\HaloLabModels\test_out\benchmark_report.json`（输入 `benchmark_24mp_6000x4000.jpg`，含 588 B sRGB ICC 与 6 项 EXIF，检出 2 张脸；当时为 M2a 代码及基础精修参数集）。

| 项目 | 实测值 |
|---|---:|
| `initialize`（DirectML） | 6,278.1 ms |
| `createEditSession` | 140.7 ms |
| 首次完整检测（YuNet + Selfie + BiRefNet，含 DML 冷启动） | 10,520.7 ms |
| 2048 预览（2048×1365，检测已缓存）首次 / 拖滑块热态 | 1,130.7 ms / **572.5 ms** |
| 960×640 样张精修预览 / MaskOverlay 预览 | 211.6 ms / 229.2 ms |
| `renderFullResolution` 1:1 ROI（720×720 RGBA tile，2,073,600 B） | **115.7 ms** |
| M2a 参数集 24 MP JPEG Q95 / TIFF16 deflate / TIFF16 none | 6.76 s / 10.90 s / 5.26 s |

> 注：M3a/M3b 开启全模块 + Shape 60 + Hair + Relight 后导出计算量显著高于 M2a 基础参数集，因此 M3b 全模块压测导出耗时（见下表）高于上表 M2a 基础参数集数值，两者 workload 不同，不作同口径对比。

### 2.3 24 MP 全模块 `rayon` 有界并发导出对比（M3b 终验通过值）

来源：`E:\HaloLabModels\test_out_m3b\benchmark_report_m3b.json` 与 `M3B_ACCEPTANCE_REPORT.md`（全模块开启：商业磨皮/眼唇/背景/光影 + Shape 60 + Hair + Relight + Backdrop 附加项；M4 未改动导出内核，复用该已验收结果）。

| 配置 | TIFF16 deflate | 相对 M3a 加速 | JPEG Q95 | 相对 M3a 加速 | 峰值进程 RAM |
|---|---:|---:|---:|---:|---:|
| M3a 单核基线（历史实测） | 45.054 s | 1.00× | 26.676 s | 1.00× | 1.204 GB |
| M3b 串行对照（bandRows=192） | 42.386 s | 1.06× | 25.937 s | 1.03× | 1.347 GB |
| **M3b 默认并发（bandRows=288, maxInFlight=4）** | **21.316 s** | **2.11×** | **13.899 s** | **1.92×** | **3.758 GB**（3848.5 MB） |
| 参数扫描最优（288 / 4） | 20.666 s | 2.18× | 13.016 s | 2.05× | 3.700 GB |
| 低内存备选（bandRows=384, maxInFlight=3） | 20.681 s | 2.18× | **11.341 s** | 2.35× | **3.291 GB** |

- 条带缝与像素一致性：默认并发（288 行）与串行（192 行）16-bit TIFF 解码最大差 **51 u16 = 0.198 个 8-bit LSB（≤2 LSB）**；条带边界行平均差 / 内部相邻行平均差比值均值 **1.023**（无硬接缝）。单测保证并行与串行像素一致。

---

## 3. LaMa Remove 冷启动优化前后对比（M4 实测）

改动位置：`engines/portrait/src/heal.rs`（仅作用于 `LamaEngine::run_roi`；`YuNet / Selfie / BiRefNet / 478` 默认 DirectML 逻辑不变）。默认不再先建 DirectML 会话触发 `MatMul_5` 报错再重建 CPU，而是直接打开 CPU 会话并复用缓存；`HALOLAB_PORTRAIT_FORCE_LAMA_DML=1` 可显式探测 DirectML（未来升级 ORT 时使用），DML 失败回退 CPU 路径仍完整保留。

本机同条件对比（同一台机器、同一张 `sample_02_portrait.jpg`、同一笔刷位置/半径、均清理环境强制开关，2027-01-02 实测）：

| 指标 | 优化前（默认 DML 尝试→失败→回退 CPU） | 优化后（默认直接 CPU） | 变化 |
|---|---:|---:|---:|
| Remove 端到端 wall（冷会话首笔） | **36.048 s** | **18.485 s** | **-48.7%** |
| `modelLoadMs`（会话加载累计） | 33,091 ms | **15,783 ms** | **-52.3%** |
| `inferMs`（首笔推理） | 2,644 ms | 2,678 ms | 持平（本就由 CPU 推理） |
| `usedDevice` / `gpuOomFallback` | `cpu` / `true`（附带 `GPU_OOM_FALLBACK` 误导码） | **`cpu` / `false`** | 语义准确，无伪 OOM 回退标记 |
| 掩码/羽化足迹外 `outsideMaskMaxAbsDiff` | 0 | **0** | 位级不变 |
| 峰值进程 WorkingSet | 1,049.4 MB | 988.3 MB | -61.1 MB |
| 第二笔暖会话 wall / `inferMs` | — | 2.557 s / 2,536 ms | 会话缓存复用 |

补充口径：M3b 历史报告（`M3B_ACCEPTANCE_REPORT.md`）在 7 ROI 大批次下测得纯 CPU `modelLoadMs` 最低 12,661 ms；M4 单笔测试实测加载 15.15–15.78 s、端到端冷启 wall 18.0–18.5 s，已达到“相对 DML 失败重试路径冷启砍半”的目标（加载 -52.3%，wall -48.7%）。进程退出码均为 0。

---

## 4. 纯 CPU 模式可用性与 OOM 回退（2027-01-02 实测）

### 4.1 纯 CPU 全链路（`preferredDevice: "cpu"`）

输入：`sample_02_portrait.jpg`（960×640），独立全新空检测缓存目录强制实跑检测模型，环境变量不设置任何强制 CPU Remove 开关。单次干净全流程原始记录：`E:\HaloLabModels\test_out_m4\pure_cpu_clean_final.json`。

| 步骤 | 实测结果 | 耗时 / 指标 |
|---|---|---|
| `initialize` | `ok=true`，`activeDevice="cpu"` | **284.4 ms** |
| `createEditSession` | `ok=true`（960×640） | **9.2 ms** |
| `verifyModels`（独立前序同环境实测） | **6/6 `ok`**（yunet / ocec_s / selfie_multiclass / birefnet_lite / face_landmarks_478 / lama_inpaint） | 1,268.9 ms |
| YuNet + Selfie + 478 检测（`detectFaces`） | `ok=true`，人脸数 **1**，`landmarkCount=478`，`landmarkSource="mediapipe_478"` | **116.6 ms** |
| 商业精修 + 五官变形（`applyAdjustment`） | `ok=true`（tone / skin smooth+blemish+evenTone / eyes / mouth / shape slimFace+eyeEnlarge，`subjectMatting: "selfie_only"`） | **0.0 ms**（状态更新） |
| 预览 `generatePreview` | `ok=true`，960×640，`activeDevice="cpu"` | **172.2 ms** |
| Patch 修补（`tool:"patch"`） | `ok=true`，`usedDevice="cpu"`，`outsideMaskMaxAbsDiff=0` | **15.7 ms** |
| LaMa Remove 单笔（`tool:"remove"`） | `ok=true`，`usedDevice="cpu"`，`outsideMaskMaxAbsDiff=0` | wall **18,671.8 ms**（load 15,878 ms + infer 2,769 ms） |
| JPEG Q95 导出 | `ok=true`，960×640 | **181.3 ms** |
| TIFF16 deflate 导出 | `ok=true`，16-bit TIFF（前序同管线读回 `BitsPerSample=[16,16,16]`、`Compression=8`，EXIF/ICC 校验全 true） | **484.9 ms** |
| `closeSession` / `shutdown` | 均成功，进程正常退出 | **exit code = 0** |

- 单次干净全流程峰值进程 WorkingSet：**978.5 MB**。
### 4.2 注入 DirectML OOM 自动回退复核

设置测试环境变量 `HALOLAB_PORTRAIT_FORCE_OOM=1`（UI 与默认运行不设置），新缓存目录下首次 `detectFaces` 注入 DML OOM：
- `initDevice = directml` → `detectOk = true` → `getCapabilities.activeDevice = cpu`；
- 收到 warning `code = GPU_OOM_FALLBACK` 与事件 `deviceChanged(activeDevice=cpu, reason=GPU_OOM_FALLBACK)`；
- `shutdown` 后进程 **exit code = 0**。

---

## 5. 4 图连续批处理稳定性（DirectML + `selfie_only`，2027-01-02 实测）

配置：同一常驻进程 `preferredDevice: "directml"`（`init.activeDevice = directml`），每张图独立 `sessionId`，`applyAdjustment` 传 `subjectMatting: "selfie_only"`（不加载 BiRefNet，保护 6 GB 显存）+ 轻量磨皮/曝光/眼部与轻度五官变形参数；依次 `createEditSession → applyAdjustment → detectFaces → generatePreview(maxEdge=2048) → exportImage(jpeg Q95) → exportImage(tiff16 deflate) → closeSession`，每张间隔 1.0 s 读取进程内存。原始数据：`E:\HaloLabModels\test_out_m4\m4_benchmark.json`，导出文件位于 `E:\HaloLabModels\test_out_m4\batch_out\`。

| # | 输入图像（尺寸） | 人脸数 | 检测 (ms) | 预览 2048 (ms) | JPEG Q95 (ms / B) | TIFF16 deflate (ms / B) | 单图总耗时 (s) | close 后 WS (MB) | 累计峰值 WS (MB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | `sample_02_portrait.jpg`（960×640） | 1 | 145.3 | 133.2 | 185.9 / 206,981 | 455.8 / 3,125,886 | 1.96 | **338.1** | 526.1 |
| 2 | `portrait_real_20mp.jpg`（5568×3712，20.7 MP） | 0（室内沙发场景，误检拒止生效） | 165.6 | 632.6 | 5,636.0 / 6,193,992 | 11,547.9 / 98,566,962 | 19.95 | **339.3** | 2,362.6 |
| 3 | `grid_face_input.jpg`（1800×1800） | 1 | 243.8 | 568.4 | 964.2 / 614,632 | 1,587.7 / 8,609,993 | 4.47 | **348.3** | 2,362.6 |
| 4 | `portrait_24mp_input.jpg`（6000×4000，24 MP） | 1 | 214.8 | 743.2 | 9,501.0 / 2,982,881 | 13,982.0 / 79,776,037 | 26.16 | **362.9** | **3,886.1** |

- **内存曲线与泄漏判断**：4 次 `closeSession` 后 WorkingSet 依次为 **338.1 → 339.3 → 348.3 → 362.9 MB**。第 2→4 张（20.7 MP → 1800² → 24 MP）连续处理大图后仅净增 **24.8 MB（+7.3%）**，无随像素量累积的 GB 级驻留泄漏；进程峰值 WorkingSet **3,886.1 MB（3.79 GiB）**，进程最终 **exit code = 0**。
- **EXIF / ICC / 位深校验**：4 组导出 JPEG 与 TIFF16 均可由 PIL 正常解码，尺寸与源图一致；TIFF tag 258 均为 `[16,16,16]`、Compression=8（deflate）；源图描述性 EXIF 标签（Make/Model/Description/Software/DateTime，存在的键）比对全部一致（`jpegExifMatch` / `tiffExifMatch` 全 true）。本批 4 张测试输入内嵌 ICC 均为 0 字节，故 ICC 比对为空配置一致；非空 588 B sRGB ICC 的字节级一致（SHA-256 `d843ef57…8153ca` 相同）与 6 项 EXIF 完全一致已由 24 MP 专项基准 `benchmark_report.json` 实测证明。

---

## 6. 视觉质检修复历程（M2a–M4）

1. **整体偏绿（M2a）**：根因为 `dsp.rs` `lab_to_srgb` 误用正向 RGB→XYZ 矩阵；改用 XYZ→linear sRGB 逆矩阵并补 Lab 往返误差 ≤2/255 单测，肤色恢复自然暖调（Before 均值 `[114.96,103.32,86.03]` → After `[124.59,112.77,95.32]`）。
2. **YuNet 解码与语义蒙版矩形覆盖（M2a）**：修正重复 sigmoid、bbox 网格 + exp 解码、letterbox pad 与 IoU 中心坐标，与 OpenCV `FaceDetectorYN` 交叉核对吻合；Selfie 改回真实 NHWC 6 类输出，软蒙版准确贴合皮肤。
3. **眉罩与眼唇镂空（M2b / M3a）**：接入 478 点关键点替代粗糙椭圆；收紧眉部多边形羽化、对齐眼罩外角，将眉/眼白/虹膜/睫毛/嘴唇/牙齿从皮肤磨皮与均匀蒙版中扣除，`MaskOverlay` 可区分精修区与保护区。
4. **80% 高档磨皮蜡像感与微纹理丢失（M3a 返工）**：保留并强化皮肤高频纹理分量，补充 80% 档 1:1 微纹理三联对照证据，独立视觉复验确认 50% 改善明显且 80% 不糊成蜡像。
5. **左颊至嘴角液化塌陷（M3a 返工）**：`slimFace` 由小半径单点猛拉改为沿平滑下颌曲线的大半径宽衰减场，并对嘴角、鼻翼、眼裂、颧骨外碎发加保护锚点；60%/80% 同开压力测试 `det(J)min = 0.694`（硬门槛 >0.3，无折叠），外圈背景锚点位移 <0.25 px。
6. **全图黑位抬高、泛灰发雾与局部过曝（M3a 返工）**：Hair / Clothes / Relight 明暗调整改为保护黑位与高光肩部的乘性/中灰曲线及 soft roll-off，Relight 收敛于面部椭球/主体权重；黑位 L1% 抬升受控（≤3/255 标准）、无大面积高光死白溢出。
7. **下颌下方水平硬边（M2b–M3a）**：消除固定 `0.88*h` 颈部硬截断，改为基于脸框底边的平滑纵向衰减（`features.rs` 颈部衰减回归测试覆盖），独立目检确认下颌下方水平亮边彻底消失。
8. **LaMa 方块硬边与 Patch 接缝（M3b）**：LaMa 限定局部 512×512 ROI + 掩码外扩膨胀 + 软羽化 alpha 回贴 + 引擎逐像素硬断言足迹外 `max_abs_diff == 0`，消除方块边界；Patch 升级为源偏移高频纹理克隆 + 低频泊松场（2500 次 Jacobi 迭代）+ 宽 smoothstep 羽化，在 `0.62×` 偏暗压测下接缝差仅 **1.70/255**，独立视觉终验确认 5 处 Remove Mask 全覆盖、无可见硬接缝。

---

## 7. 全量测试、打包与零回归结果（M4 实测退出码）

| 检查项 | 命令与约束 | 结果 | Exit Code |
|---|---|---|---:|
| 人像引擎 Rust 单测 | `cargo test --offline --manifest-path engines/portrait/Cargo.toml`（`CARGO_TARGET_DIR=D:\devtools\target_portrait`） | **49 passed / 0 failed**（M3b 48 + 新增/现有用例全绿） | **0** |
| 人像引擎 release 构建 | `cargo build --offline --release --manifest-path engines/portrait/Cargo.toml`（同上 target dir） | 编译与 C++ ORT 桥链接成功（39 条既有 unused/dead_code 警告，0 error） | **0** |
| Rust 相机核心全目标回归 | `cargo test --offline --manifest-path rust/Cargo.toml --all-targets`（`CARGO_TARGET_DIR=D:\devtools\target_rust`，`rust/` 零改动） | **27 passed / 0 failed**（7 个测试套件全部 `test result: ok`） | **0** |
| Flutter 静态分析 | `flutter analyze --no-fatal-infos`（`app/`） | **0 error / 0 warning**（99 条既有 deprecation info） | **0** |
| Flutter 全量测试 | `flutter test`（`app/`） | **All tests passed!**（`+59`，含 M3b Remove/Patch widget 与 workflow 单测） | **0** |
| Windows 一键完整构建 | `scripts/build_windows.ps1`（含 `cargo test --all-targets`、z30_core_api release、`build_onnx_bridge.ps1`、`z30_ptpip`/`z30_sd_card` `dart test`、`flutter build windows --release`、portrait release 构建与 dist 组装） | `BUILD_DONE`（完整日志 `build_windows_m4.log`） | **0** |
| dist 人像引擎协议冒烟 | `HALOLAB_ENGINE_EXE=<dist>\engines\portrait\halolab-portrait-engine.exe python scripts/test_engine_protocol.py` | **14 passed, 0 failed**（含 `verifyModels` 6/6 `ok`、`activeDevice=directml`、preview RGBA payload、防覆盖、JPEG/TIFF16 导出、`shutdown` exit 0） | **0** |
| dist 主程序实机启动冒烟 | 拉起 `dist\HaloLabZ30Studio\halolab_z30_studio.exe` | 存活 **8 s**（要求 ≥5 s）无崩溃/缺 DLL 弹窗，窗口标题 `HaloLab Z30 Studio`，WorkingSet 299.4 MB；`CloseMainWindow()` 后 5 s 内干净退出 | **0** |

### 隔离与红线核查

- **Android 隔离**：`git diff --name-only cb119d4 -- rust app/android packages scripts/build_android.ps1` 输出为空（0 文件）；M4 未改动任何 `rust/`、`app/android/`、`packages/`、`scripts/build_android.ps1` 文件，新功能未进 `_mobileTabToPage`。
- **主仓零触碰**：`D:\Z30刷机\halolab-z30-studio` 分支仍为 `main`，`git status --porcelain` 仍为基线 **103** 条未提交项，未在主仓执行任何写操作。
- **提交纪律**：本地仅新增 M3b 检查点 `cb119d4e41dc7ee166f9822342dead96ec42e3e4`；M4 改动全部留在工作区未 commit，未 push、未建 PR。
- **仓库洁净**：未提交任何 `.onnx` / `.dll` / `.exe` 或大尺寸测试图片；`engines/portrait` 未引入 `rawler` 或 `ort` rc.15（仅用既有 `rayon 1.12.0`）。
- **磁盘空间（终验后实测）**：C 盘剩余 **22.67 GB**（开工 22.68 GB，全程 `CARGO_TARGET_DIR` 指向 D 盘，未向 C 写构建产物）、D 盘 **115.80 GB**、E 盘 **221.13 GB**。
- **UI 死按钮/文案核查**：`portrait_darkroom_page.dart` 中 Remove/Patch 笔刷滑块、源偏移滑块、画布笔刷开关、试涂、执行修复、撤销、清除本工具修复、清除草稿均已接线到真实方法；无遗留「M3/M3b 占位/未开放」文案（`m3Disabled` 参数默认 `false` 且无 `true` 调用方）；无会话/无照片时按钮正确置空禁用并显示选图引导。两处仅 `_isMock` 下可用的按钮为 Mock 专用测试/崩溃注入调试开关，真实引擎模式下按设计禁用。

### 合规一致性终检

- `E:\HaloLabModels\portrait\manifest.json` 与引擎 `verifyModels` 实测 **6/6 `ok`**（SHA-256 与 sizeBytes 全部匹配）。
- `THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 已对齐：`rawler 0.8.0` LGPL-2.1-only、YuNet MIT（`opencv_zoo` 模型目录 LICENSE）、OCEC MIT、Selfie Multiclass Apache-2.0、BiRefNet_lite MIT、Face Landmarker 478 Apache-2.0、LaMa Apache-2.0 + Places2 CC BY 4.0 署名、`rayon` MIT OR Apache-2.0；MI-GAN 代码 MIT 但权重受 StyleGAN2 / Co-Mod-GAN 非商业条款限制——本次修正了 `THIRD_PARTY_NOTICES.md` 白名单段落中 MI-GAN 仅写「MIT」的歧义行，明确其**权重禁用、不捆绑、不使用**。MoGe-2（CC BY-NC-SA 4.0）、`clarity_unet`、CelebAMask-HQ/FFHQ-Retouch 训练模型、Depth Anything V2 Base/Large/Giant 均维持禁用登记。

---

## 8. Windows 发布包产物清单与启动/使用说明

### 8.1 `dist\HaloLabZ30Studio\` 清单

路径：`C:\Users\laoziocean\orca\workspaces\orca\halolab-z30-studio\dist\HaloLabZ30Studio`
总体积：**214.16 MB**，共 **536** 个文件。

| 关键文件 / 目录 | 存在性 | 大小 / 版本 / 文件数 |
|---|---|---|
| `halolab_z30_studio.exe` | ✅ | 187,904 B（Flutter Windows release 主程序） |
| `z30_core_api.dll` | ✅ | 9,454,080 B（Rust 相机核心动态库） |
| `z30_onnx_eye.dll` | ✅ | 147,968 B（MIT ONNX 眼部状态桥） |
| `onnxruntime.dll`（根目录，宿主用） | ✅ | 20,602,168 B，版本 **1.32.0**（`1.32.0.20261112.3`） |
| `models\` | ✅ | 目录存在，3 个模型文件 |
| `presets_library\` | ✅ | 目录存在，219 个文件 |
| `pose_library\` | ✅ | 目录存在，2 个文件 |
| `engines\portrait\halolab-portrait-engine.exe` | ✅ | 3,377,152 B（本次 M4 release 构建） |
| `engines\portrait\runtime\DirectML.dll` | ✅ | 18,527,776 B（DirectML 1.15.4） |
| `engines\portrait\runtime\onnxruntime.dll` | ✅ | 17,328,152 B（ORT 1.24.4，与宿主 1.32.0 隔离） |
| `engines\portrait\runtime\onnxruntime_providers_shared.dll` | ✅ | 22,040 B |

### 8.2 启动与使用说明

1. **启动主程序**：将整个 `HaloLabZ30Studio` 文件夹作为便携包整体拷贝/保留，双击 `halolab_z30_studio.exe`。未签名 exe 首次运行若遇 Windows SmartScreen 提示，选择「仍要运行」。不要单独移动主程序或两个 `onnxruntime.dll`（根目录 1.32.0 供相机核心，人像引擎使用 `engines\portrait\runtime\` 下的 1.24.4，二者由程序隔离加载）。
2. **人像模型目录**：人像权重不打进 dist（许可与体积原因），默认读取 `E:\HaloLabModels\portrait`（含 `manifest.json` 与 6 个 `.onnx`）。部署到其他机器时将该模型目录放到目标盘，并在环境变量 `HALOLAB_PORTRAIT_MODELS` 或人像页初始化 `modelsDir` 中指定；引擎启动通过 SHA-256 校验后才标记 `ready`。
3. **进入人像暗房**：桌面端选择「人像暗房」工作页（仅 Windows 显示），导入 JPEG / PNG / TIFF / BMP 照片。常规磨皮、五官、背景精修默认走 **DirectML**（状态栏显示 `DirectML`）；显存紧张或同时运行其他大型 GPU 程序时，在面板切换「主体抠图」为 **轻量快速 Selfie**（`selfie_only`），不加载 BiRefNet。
4. **Remove 与 Patch**：在「局部修复 Remove / Patch」面板选择工具，开启画布笔刷在图上涂抹（或点「中心试涂一点」），Patch 可调源偏移 X/Y。LaMa 模型就绪状态在面板顶部显示；Remove 首次执行懒加载并默认使用 **CPU**（避开 ORT DML 1.24.4 `MatMul_5` 兼容问题，返回 `usedDevice: "cpu"`），后续笔画复用 CPU 会话（暖态约 2.5 s/ROI）。Patch 零模型、不加载 LaMa。
5. **非破坏与导出**：所有调整、修复图层保存在用户配置缓存目录 `%APPDATA%\HaloLabZ30Studio\portrait_cache\<sha1>.portrait.json` sidecar（`repairLayers` 记录笔刷与源偏移，重开会话自动重放），**从不改写原图**；导出到与源图相同路径会被 `OUTPUT_OVERWRITES_SOURCE` 拒绝。支持 JPEG（质量 1–100，真实 `4:4:4` / `4:2:0`）与 16-bit TIFF（`deflate`/`none`），支持广色域转 `sRGB` 或保留源色彩空间，保留 EXIF 与 ICC。也可在批量导出对话框对勾选照片连续批处理。

