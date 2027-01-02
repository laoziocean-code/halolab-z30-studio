# HaloLab 人像暗房已知边界与后续演进（M4 终验版）

- **整理日期**：2027-01-02（公开发布预检与全面修复后更新）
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

- **RAW 原生 16-bit 直进**：Nikon `.NEF` 等 RAW 文件在人像暗房导入时，自动由宿主 `z30_core_api`（`rawler` 完整 Bayer 解码）在后台 Isolate 解码为无损 16-bit 缓存 TIFF 后送入人像引擎，全程保持 16-bit 浮点精度，同时保持 `engines/portrait` 与 `rawler`（LGPL-2.1-only）物理隔离。
- **测试图场景说明**：批处理与历史回归使用的 `portrait_real_20mp.jpg`（5568×3712，约 20.7 MP，文件 11,463,350 B）实拍内容偏室内沙发场景，M4 批处理实测 `faceCount = 0`（说明非人脸区域误检拒止有效，但它**不是一张含清晰人脸的人像样张**）。做人脸精修/478 点/五官变形的视觉验收时，请选用 `sample_02_portrait.jpg`、`grid_face_input.jpg`、`portrait_24mp_input.jpg` 或真实含正脸的人像照片，不要仅凭该 20.7 MP 沙发场景图判断人脸精修效果。

## 3. 平台、打包与分发边界

- **仅 Windows 桌面端，不含 Android**：人像暗房页面仅在 Windows 平台挂载，未加入 `_mobileTabToPage`；`engines/portrait/` 是独立 Cargo workspace，刻意不并入 `rust/Cargo.toml`，以保持 Android `aarch64` 交叉编译干净隔离。M4 全程未改动 `rust/`、`app/android/`、`packages/`、`scripts/build_android.ps1`。
- **未签名 exe 与 SmartScreen 提示**：`dist\HaloLabZ30Studio\halolab_z30_studio.exe` 与 `halolab-portrait-engine.exe` 为本地 release 构建，未做代码签名。首次运行可能触发 Windows SmartScreen「Windows 已保护你的电脑」提示，属未签名应用的正常系统行为；正式公开发布建议采购/配置代码签名证书签名主程序、引擎 exe 与随附 DLL。
- **模型内置与可选扩展包**：便携发布包 `dist\HaloLabZ30Studio\models\portrait\` 默认内置 4 个轻量核心模型（~22 MB，MIT/Apache-2.0：YuNet、OCEC、Selfie Multiclass、Face Landmarker 478），开箱即用且默认走 `selfie_only` 护显存；重型扩展模型 `BiRefNet_lite_fp16.onnx`（114 MB）与 `lama_fp32.onnx`（208 MB）设为可选（`required: false`），用户可按 `manifest.json` 自行放入同目录，或在人像暗房顶部点击「选择模型目录」/设置环境变量 `HALOLAB_PORTRAIT_MODELS` 指向自定义目录。
- **许可与合规文件随包分发**：便携包自动附带 `LICENSE`、`THIRD_PARTY_NOTICES.md`、`LGPL-2.1-COMPLIANCE.md` 及 `licenses\` 下的 DirectML / ONNX Runtime 许可与第三方声明文件。

## 4. 许可证与合规跟进项

- **`rawler 0.8.0`（LGPL-2.1-only）静态链接合规跟进**：现有 `z30_core_api` 静态链接了 `rawler 0.8.0`（用于读取 Nikon NEF/RAW 元数据与内嵌预览；人像引擎 `engines/portrait` 不使用 `rawler`）。`THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 已声明 LGPL-2.1-only、上游对应源码获取地址以及用户替换/调试该动态库的权利。由于 `rawler` 是静态并入 `z30_core_api.dll` 而非独立 DLL，后续公开发布前应持续跟进以下二选一方案：
  1. 将含 `rawler` 的部分拆分为独立可替换动态库（或改用动态链接），确保最终用户可替换/重链接 LGPL 组件；或
  2. 随发布提供完整的 LGPL-2.1 合规材料（对应源码获取方式、许可证全文、重链接/调试说明）并定期复核。本机 `dist` 为内部验收包，正式对外分发前建议完成该项工程整改。
- **MediaPipe Face Landmarker 478 点与非商业约束防范**：当前使用的 `face_landmarks_478.onnx` 已核实为 **Apache-2.0**（Google MediaPipe 官方 `face_landmarker.task` 经 `t9749/mediapipe-face-landmarker-onnx` 固定 commit `5c3cc92b90fee044d05504404ed52983b3fd8eab` 转换，`manifest.json` 锁定 SHA-256 `3CDFB2D9…2626A2E3`）。风险防范重点在于**后续换模型或镜像时必须防止误换成带非商业/研究限制的数据集衍生物**：
  - 只使用 `manifest.json` 锁定 SHA-256 的已审计文件，不从未知第三方网盘/镜像替换同名 `.onnx`；
  - 严禁改用 `CelebAMask-HQ`、`FFHQ-Retouch` 数据集训练的解析/关键点模型，或 MoGe-2（CC BY-NC-SA 4.0）、Depth Anything V2 Base/Large/Giant（CC-BY-NC-4.0）、MI-GAN 预训练权重（受 StyleGAN2 非商业与 Co-Mod-GAN 条款限制）等已禁用组件；
  - 每次模型清单变更同步更新 `manifest.json`、`THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 三处并跑 `verifyModels` 6/6 校验。

## 5. 交互语义说明（非缺陷，使用须知）

- **全局撤销栈与修复图层统一**：顶部 Undo/Redo（`Ctrl+Z` / `Ctrl+Shift+Z`）统一管理调参滑块与 Remove/Patch 非破坏修复图层；撤销修复层时自动向引擎重放 `repairLayers` 并同步更新 `%APPDATA%\HaloLabZ30Studio\portrait_cache\` 下的 `.portrait.json` sidecar。「按住 Before」始终对比最原始底图。
