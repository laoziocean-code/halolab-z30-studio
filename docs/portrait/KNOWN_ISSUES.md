# HaloLab 人像暗房已知边界与后续演进（M4 终验版）

- **整理日期**：2027-01-02（对应 M4 实测与全量回归结果，详见 [TEST_REPORT.md](TEST_REPORT.md)）
- **适用产物**：Windows 桌面端 `dist\HaloLabZ30Studio\` + 独立进程 `engines\portrait\halolab-portrait-engine.exe`

## 1. 推理后端与硬件边界

### 1.1 LaMa Remove 默认走 CPU（ORT DirectML 1.24.4 `MatMul_5` 兼容问题）
- **现象与根因**：LaMa 的 FourierUnit 子图节点 `/generator/model/model.5/conv1/ffc/convg2g/fu/rttn/MatMul_5` 在 ORT DirectML 1.24.4 下报 `HRESULT 0x80070057`（E_INVALIDARG），属于算子兼容问题而非显存耗尽。旧默认路径先建 DML 会话、Run 失败后再丢弃并重建 CPU 会话，导致冷启动白白多付一次 DML 失败开销（M4 实测优化前端到端 36.048 s、`modelLoadMs` 33,091 ms，并返回误导性的 `gpuOomFallback: true` / `GPU_OOM_FALLBACK`）。
- **当前策略（M4 起）**：`LamaEngine` 默认直接创建 CPU 会话并缓存复用，返回 `usedDevice: "cpu"`、`gpuOomFallback: false`；普通精修模型（YuNet / OCEC / Selfie Multiclass / BiRefNet_lite / 478）默认仍走 **DirectML**。
- **性能预期**：本机单笔 512×512 ROI 冷启动端到端约 **18.0–18.5 s**（模型加载约 15.2–15.8 s + 首帧推理约 2.7 s），暖会话复用约 **2.5 s/笔 ROI**。连续涂抹消除时请预期首笔等待。
- **后续演进**：保留 `HALOLAB_PORTRAIT_FORCE_LAMA_DML=1` 供未来升级新版 ORT/DirectML 时探测 DML 原生路径；若 DML 推理或建会话失败，原有自动回退 CPU 并重试一次的逻辑仍然生效。长期可考虑图改写消除 DFT/MatMul 不兼容子图，或评估独立 GPU EP 构建。

### 1.2 RTX 2060 6 GB 显存余量与 BiRefNet
- BiRefNet_lite 虽权重文件仅约 109 MB，但固定 `1024×1024` 输入在 DirectML 下首次编译与推理显存占用较高：历史实测单模型 DirectML 微基准整机 VRAM 峰值达 **5,554 MiB**，24 MP 综合压测峰值约 **5,531 MiB**（RTX 2060 总显存 6,144 MiB，Windows 桌面与其他程序已占用一部分）。
- **使用建议**：在 6 GB 显存显卡上，如果同时运行游戏、剪辑软件、浏览器硬件加速多开或其他 AI 程序，显存余量不足。建议在人像暗房「主体抠图」中切换到 **轻量快速 Selfie**（`subjectMatting: "selfie_only"`），该模式不加载、不运行 BiRefNet（M4 4 图批处理全程未加载 BiRefNet，峰值进程 RAM 3.79 GiB，进程退出码 0）。
- 引擎具备检测阶段 DirectML OOM 自动回退 CPU 能力（`GPU_OOM_FALLBACK` + `deviceChanged` 事件），回退后 `activeDevice` 变为 `cpu`；但预防性切换 `selfie_only` 体验更平滑。

### 1.3 大分辨率导出内存预算
- 24 MP 全模块 + 变形参数集下，`rayon` 默认并发（`bandRows=288, maxInFlight=4`）导出 TIFF16 deflate 峰值进程 WorkingSet 约 **3.76 GB**；如需在同时运行大型软件的 16 GB 内存机器上进一步压低内存，可使用 `bandRows=384, maxInFlight=3`（M3b 实测峰值 **3.29 GB**，TIFF 20.68 s / JPEG 11.34 s）。
- 避免在同一台 16 GB 内存机器上同时启动多个引擎进程并行导出 24 MP 全模块大图。

## 2. 输入格式与精度边界

- **RAW 暂不直接进入人像引擎**：`halolab-portrait-engine` 的 `importImage` / `createEditSession` 支持 JPEG、PNG、TIFF（含 16-bit）、BMP，不直接解析 Nikon `.NEF` 等 RAW 原始文件。RAW 请先在相机链路/选片流程中解码或导出为 TIFF/JPEG 后再进入人像暗房精修（宿主侧 `z30_core_api` 中的 `rawler` 用于选片与元数据/预览读取，与人像引擎相互隔离）。
- **测试图场景说明**：批处理与历史回归使用的 `portrait_real_20mp.jpg`（5568×3712，约 20.7 MP，文件 11,463,350 B）实拍内容偏室内沙发场景，M4 批处理实测 `faceCount = 0`（说明非人脸区域误检拒止有效，但它**不是一张含清晰人脸的人像样张**）。做人脸精修/478 点/五官变形的视觉验收时，请选用 `sample_02_portrait.jpg`、`grid_face_input.jpg`、`portrait_24mp_input.jpg` 或真实含正脸的人像照片，不要仅凭该 20.7 MP 沙发场景图判断人脸精修效果。

## 3. 平台、打包与分发边界

- **仅 Windows 桌面端，不含 Android**：人像暗房页面仅在 Windows 平台挂载，未加入 `_mobileTabToPage`；`engines/portrait/` 是独立 Cargo workspace，刻意不并入 `rust/Cargo.toml`，以保持 Android `aarch64` 交叉编译干净隔离。M4 全程未改动 `rust/`、`app/android/`、`packages/`、`scripts/build_android.ps1`。
- **未签名 exe 与 SmartScreen 提示**：`dist\HaloLabZ30Studio\halolab_z30_studio.exe` 与 `halolab-portrait-engine.exe` 为本地 release 构建，未做代码签名。首次运行可能触发 Windows SmartScreen「Windows 已保护你的电脑」提示，属未签名应用的正常系统行为；正式公开发布建议采购/配置代码签名证书签名主程序、引擎 exe 与随附 DLL。
- **模型权重与运行时 DLL 不随 git 分发**：仓库不提交 `.onnx`、DirectML/ORT DLL 或测试大图。便携 dist 目录包含人像 ORT 1.24.4 / DirectML 1.15.4 runtime（`engines\portrait\runtime\`）和宿主 ORT 1.32.0，但人像权重需用户按 `E:\HaloLabModels\portrait\manifest.json` 自行准备或通过 `HALOLAB_PORTRAIT_MODELS` / `modelsDir` 指定目录（`required: true` 模型缺失会阻塞初始化；LaMa 为 `required: false`，缺失时仅 Remove 不可用，Patch 与常规精修不受影响）。
- **本地 M4 改动尚未提交**：M3b 检查点为 `cb119d4e41dc7ee166f9822342dead96ec42e3e4`；M4 代码/文档改动当前保留在 worktree 工作区，等待 H 终验与仓库主人决定是否合并/提交/发布。

## 4. 许可证与合规跟进项

- **`rawler 0.8.0`（LGPL-2.1-only）静态链接合规跟进**：现有 `z30_core_api` 静态链接了 `rawler 0.8.0`（用于读取 Nikon NEF/RAW 元数据与内嵌预览；人像引擎 `engines/portrait` 不使用 `rawler`）。`THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 已声明 LGPL-2.1-only、上游对应源码获取地址以及用户替换/调试该动态库的权利。由于 `rawler` 是静态并入 `z30_core_api.dll` 而非独立 DLL，后续公开发布前应持续跟进以下二选一方案：
  1. 将含 `rawler` 的部分拆分为独立可替换动态库（或改用动态链接），确保最终用户可替换/重链接 LGPL 组件；或
  2. 随发布提供完整的 LGPL-2.1 合规材料（对应源码获取方式、许可证全文、重链接/调试说明）并定期复核。本机 `dist` 为内部验收包，正式对外分发前建议完成该项工程整改。
- **MediaPipe Face Landmarker 478 点与非商业约束防范**：当前使用的 `face_landmarks_478.onnx` 已核实为 **Apache-2.0**（Google MediaPipe 官方 `face_landmarker.task` 经 `t9749/mediapipe-face-landmarker-onnx` 固定 commit `5c3cc92b90fee044d05504404ed52983b3fd8eab` 转换，`manifest.json` 锁定 SHA-256 `3CDFB2D9…2626A2E3`）。风险防范重点在于**后续换模型或镜像时必须防止误换成带非商业/研究限制的数据集衍生物**：
  - 只使用 `manifest.json` 锁定 SHA-256 的已审计文件，不从未知第三方网盘/镜像替换同名 `.onnx`；
  - 严禁改用 `CelebAMask-HQ`、`FFHQ-Retouch` 数据集训练的解析/关键点模型，或 MoGe-2（CC BY-NC-SA 4.0）、Depth Anything V2 Base/Large/Giant（CC-BY-NC-4.0）、MI-GAN 预训练权重（受 StyleGAN2 非商业与 Co-Mod-GAN 条款限制）等已禁用组件；
  - 每次模型清单变更同步更新 `manifest.json`、`THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 三处并跑 `verifyModels` 6/6 校验。

## 5. 交互语义说明（非缺陷，使用须知）

- **全局撤销栈 vs 修复图层撤销**：Remove / Patch 面板内的「撤销修复」「清除本工具修复」直接操作引擎非破坏修复图层与 sidecar `repairLayers`（从原始图像确定性重放）；顶部全局滑块历史的 Undo/Redo 只回退调色/精修参数，不会重算已提交的 LaMa 像素修复层（语义类似 Photoshop 的独立修复图层）。
- **全局 M3 参数名残留**：`portrait_darkroom_page.dart` 内部辅助函数仍保留形参名 `m3Disabled`（默认 `false`，当前无传 `true` 的调用点），仅属内部变量命名，UI 上已无「M3/M3b 占位」或「未开放」误导文案。
