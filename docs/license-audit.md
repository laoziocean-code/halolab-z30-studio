# 开源协议审计与合规红线

> **目标**：保证 `halolab-z30-studio`（MIT License）在代码层面完全清洁，与遵循 **WLCL 2.0** 的固件仓库通过公开协议与文件格式彻底解耦，可自由分发且不触发传染性协议或侵权风险。

| 参考项目 | 核查到的 License | 允许的使用方式 | 禁止行为 |
| --- | --- | --- | --- |
| `WonderLantern/wonder-lantern-z30` | **WLCL 2.0**（`LicenseRef-Wonder-Lantern-Community-2.0`）+ 历史 MIT/WLCL 1.0 | 仅通过公开通信协议与文件格式契约交互（WLCL 2.0 第 1.1 条明确接口调用与独立实现不触发传染） | 直接将 WLCL 2.0 固件源码混入本 MIT 仓库 |
| `laoziocean-code/HaloLab-Z30` | **WLCL 2.0** | 通过 `0x9F80..0x9F87` PTP/IP 协议与 SD 卡契约交互 | 将固件侧 C/Python 源码并入本 MIT 仓库 |
| `Miku-Z/z30-direct-isp-tool`（`3643d75` 前历史快照） | **MIT**（注：`3643d75` 起上游已切为 Z30 Direct-ISP Community License 2.0） | 仅基于原 MIT 历史版本规范独立实现，保留版权声明 | 从 `3643d75` 之后复制非 MIT 代码或移除原始声明 |
| `Miku-Z/z30-flexible-color-whitebox` / `whitebox_compiler.py` | **GPL-3.0** / `LicenseRef-MIT-NC` | 不引入本仓库 | 复制进本 MIT 仓发布 |
| `crispin81/RapidCulling` | **AGPL-3.0** | 仅观察 UI 布局、快捷键与交互流程 | 复制源码、直译函数、链接其代码 |
| `crispin81/RapidOne` | **AGPL-3.0-only** | 仅参考人像暗房交互概念与工作流体验（洁净室独立实现） | 复制源码、直译算法函数、链接或嵌入其代码 |
| `crispin81/RapidRetouch` | **AGPL-3.0-only** | 仅参考人像精修面板分组与交互概念（洁净室独立实现） | 复制源码、直译算法函数、链接或嵌入其代码 |
| `microsoft/MoGe`（含 MoGe-2） | **CC BY-NC-SA 4.0** | **禁止引入**（非商业/传染性条款与本项目 MIT 及潜在分发冲突） | 内置权重、随包分发、复制源码或派生实现 |
| `rawler 0.8.0`（`dnglab/dnglab`） | **LGPL-2.1-only** | 仅通过 `z30_core_api` 动态库（Dart FFI）边界调用；保留用户替换/重链接动态库的权利，并在 `THIRD_PARTY_NOTICES.md` 提供对应源码获取途径 | 去除 LGPL-2.1 声明、阻碍调试/重链接或将其静态并入 MIT 闭源组件 |
| `YCX81/lut-to-np3` | **AGPL-3.0-only** | 仅参考 `.cube → .NP3` 功能思路（如避免双叠色调曲线） | 复制 HTML/JS 源码或将其嵌入 WebView 分发 |
| `RealCaCl2/ZTransfer` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考项目分组、暗色 UI 与传图工作流 | 复制 Dart/Kotlin 源码 |
| `AchooLuv/NikonLink` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考功能清单与 PTP/IP 交互体验 | 复制 Kotlin 源码 |
| `erdemkosk/apertin` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考 mmap 读内嵌预览 + 四图对比思路 | 复制 Rust 源码 |
| `shouryan01/Nikon-Recipes` / `Cicakb1661/Nikon-Recipes` / `Timor88/NikonNP3` / `yunmin311/nikon-np3-recipes` | 仓库未附统一 MIT/CC0 LICENSE（逐仓以最新声明为准） | 仅在 UI 中列出源地址指引用户自取导入 | 未获明确授权前打包再分发源 `.NP3` 二进制 |
| `YahiaAngelo/Film-Luts` | **MIT** | 精选胶片降采样至 `17³ .cube` 随 `presets_library/film/` 分发，保留署名 | 去除原始 Copyright 声明 |
| `slaycamera/luts` | **CC-BY-4.0** | 降采样至 `17³ .cube` 并署名 `slay — slaycamera.com` | 去除署名 |
| `darkyboys/gtg-color-grading` | **CC0-1.0** | 自由使用与随库分发 | 无 |
| `Hoggormino/free-lut-mega-vault` | 未检出 LICENSE 文件 | 禁止内置打包 | 随安装包分发 |

## 引入新依赖检查清单
1. 新 Rust crate / Dart package 优先选择 `MIT`、`Apache-2.0`、`BSD-2/3-Clause`、`ISC`、`Zlib`。
2. 禁止在未获书面授权前引入 `GPL-*` / `AGPL-*` / `SSPL` / `WLCL` 或无 `LICENSE` 文件的代码。
3. 严禁将尼康原厂固件 `Z_30_0120.bin` 或修改后的加载器镜像 `EG209020.BIN` 提交进本仓库或附带于任何公开 Release。

## 人像暗房（`engines/portrait/` · HaloLab Portrait Darkroom）合规红线

> 适用阶段：M1–M4（Windows 独立子进程 `halolab-portrait-engine.exe`）。仅登记许可结论，仓库不提交任何模型权重或运行时 DLL。

| 组件 | 许可（核查来源） | 结论 | 说明 |
| --- | --- | --- | --- |
| `crispin81/RapidOne` | AGPL-3.0-only（GitHub license + `README.md` `## Licence`） | 禁止复制 | 仅交互与工作流思路参考 |
| `crispin81/RapidRetouch` | AGPL-3.0-only（默认分支 `master` 带 `LICENSE`） | 禁止复制 | 同上 |
| `MoGe-2` 权重 (`Ruicheng/moge-2-*-normal*`) | CC BY-NC-SA 4.0（HF model card；`microsoft/MoGe` 仓库 license 字段 `Other`） | **禁用** | RapidOne README 的 MIT 仅指其代码/DINOv2 骨架，不适用于权重；第三方 MIT 镜像不具授权效力 |
| `clarity_unet_disp.bin` / `clarity_unet_ref.bin` | 无独立许可，仅见 RapidOne `src-tauri/models/` | **禁用** | AGPL 仓自制权重，训练数据来源存疑 |
| `Depth Anything V2` Base / Large / Giant | CC-BY-NC-4.0 | **禁用** | 仅 Small 为 Apache-2.0 |
| `CelebAMask-HQ` / `FFHQ-Retouch` 训练的 face-parsing | 数据集非商用 | **禁用** | 替代：MediaPipe Face Landmarker + Selfie Multiclass + Lab 色度引导 |
| `opencv_zoo` YuNet (`face_detection_yunet_2023mar.onnx`) | 模型目录 `models/face_detection_yunet/LICENSE` 为 MIT（(c) 2020 Shiqi Yu）；仓库根 LICENSE 为 Apache-2.0 | 允许（已内置） | `ShiqiYu/libfacedetection.train` 无 GitHub license 字段，权重随 opencv_zoo 模型目录的 MIT LICENSE 分发 |
| `MediaPipe` Face Landmarker / Selfie Multiclass / Hand / Pose | Apache-2.0（`google-ai-edge/mediapipe`） | 允许（已按需获取） | 转换/镜像须保留 Apache-2.0 声明；M2b 使用 `t9749/mediapipe-face-landmarker-onnx`（Apache-2.0，固定 commit `5c3cc92b…`，文件 SHA-256 `3CDFB2D9…2626A2E3`）转换自官方 `face_landmarker.task`，落 `E:\HaloLabModels\portrait\face_landmarks_478.onnx` 不入库 |
| `BiRefNet` (`BiRefNet_lite` / `_HR`) | MIT（`ZhengPeng7/BiRefNet`、`onnx-community/*BiRefNet*`） | 允许（按需获取） | HR 版本显存风险，6 GB 卡默认用 lite |
| `LaMa` (`Carve/LaMa-ONNX` `lama_fp32.onnx`) | Apache-2.0（模型卡 `license: apache-2.0` 与原仓 `advimman/lama`） | 允许（已落地 E 盘，按需懒加载，`required:false`） | 文件 208,044,816 B，SHA-256 `1FAEF5301D78DB7DDA502FE59966957EC4B79DD64E16F03ED96913C7A4EB68D6`；固定 `image`/`mask` 512×512 f32 输入；Places2 训练数据按 CC BY 4.0 署名（`THIRD_PARTY_NOTICES.md`）；不入 git |
| `MI-GAN` 预训练权重（含 `andraniksargsyan/migan` ONNX） | 代码仓 MIT 明确不覆盖权重；权重受 StyleGAN2（仅研究/评估非商业）与 Co-Mod-GAN 条款限制 | **不引入权重**（30 分钟止损切换 LaMa） | 2027-01-01 核查官方 README `## License` / `### Pre-trained weights`；不复制其代码或权重 |
| `rayon` 1.12.0 / `rayon-core` 1.13.0 | MIT OR Apache-2.0（`engines/portrait/Cargo.lock`） | 允许（已用于 4 条带有界并发导出） | 峰值 RAM 受 `max_in_flight <= 4` 分批 `par_iter` 约束 |
| `Depth Anything V2 Small` | Apache-2.0（`depth-anything/Depth-Anything-V2-Small-hf`） | 允许（按需获取） | 替代 MoGe-2 深度 |
| `Microsoft.AI.DirectML` 1.15.4 | Microsoft DirectML license（`LICENSE.txt` 允许随应用分发；`LICENSE-CODE.txt` MIT） | 允许运行时下载 | 不入库，落 `E:\HaloLabModels\runtime\directml\` |
| `rawler 0.8.0` | LGPL-2.1-only | 义务留痕 | 静态链接进 `z30_core_api`，已在 `THIRD_PARTY_NOTICES.md` 补声明；后续评估动态链接或替换 |

### 模型目录与校验约定
- 默认目录：`E:\HaloLabModels\portrait`（可用环境变量 `HALOLAB_PORTRAIT_MODELS` 或 `initialize.modelsDir` 覆盖）；权重与运行时 DLL 一律落在 D/E 盘，不写 C 盘、不入 git。
- `manifest.json` 记录 `{id, version, filename, sha256, sizeBytes, license, licenseUrl, required}`；`verifyModels` 缺失返回 `MODEL_MISSING`，SHA-256/尺寸不符返回 `MODEL_HASH_MISMATCH`。
