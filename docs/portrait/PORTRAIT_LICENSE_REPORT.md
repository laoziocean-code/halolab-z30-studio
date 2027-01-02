# HaloLab Portrait Darkroom — 许可证与合规审计报告

> 文档版本：V1.0（M0 合规门槛文档）  
> 审计日期：2027-01-01  
> 免责声明：本报告基于开源仓库 `LICENSE`、`Cargo.toml`、`pyproject.toml`、模型清单与上游声明核验，供工程决策使用；如涉及大规模商业分发，建议由执业知识产权律师复核。

---

## 一、核心仓库许可证核实

| 仓库 | SPDX 标识符 | 版权归属 | 核查证据 |
| --- | --- | --- | --- |
| **HaloLab Z30 Studio** | **`MIT`** | `Copyright (c) 2026 HaloLab Z30 Studio contributors` | `LICENSE`、`rust/Cargo.toml:14` |
| **RapidOne** (`v1.5.0`) | **`AGPL-3.0-only`** | `Copyright Chris Cork` | `README.md:253`、`LICENSE`（AGPLv3 全文） |
| **RapidRetouch** (`v1.0.3`) | **`AGPL-3.0-only`** | `Copyright Chris Cork` | `README.md:151`、`src-tauri/Cargo.toml:6`、`package.json:5`、`engine/pyproject.toml:9` |

> [!CAUTION]
> **决策门红线**：未经用户正式批准许可证方案前，**严禁**将 `RapidOne` / `RapidRetouch` / `RapidRetouch-module` 的任何源码复制或直译进 `halolab-z30-studio`，亦**严禁**修改 `LICENSE` 文件。

---

## 二、AGPL-3.0-only 法律风险逐项分析

1. **直接复制/直译源码**：直接构成受保护作品的修改版本（Modified Work），触发强传染，要求整合后的整体作品切换为 `AGPL-3.0-only` 并完整开源，与 HaloLab `MIT` 定位冲突。
2. **独立进程调用（IPC / JSON Lines / Socket）**：**不能武断认定“独立进程即可规避 AGPL”**。FSF 及司法实践对“单纯聚合（mere aggregation）”与“单一合并程序（single combined work）”的判定取决于耦合深度、私有协议依赖以及是否构成单一产品体验。通过专属 JSON Lines 协议紧密驱动 AGPL 人像后端，仍存在较高的合并/衍生作品认定风险。
3. **随 HaloLab 安装包分发（Convey）**：依据 AGPL-3.0 §§4–6，即使作为独立可执行文件打包分发，仍须提供完整对应源码（Corresponding Source，含构建脚本与依赖锁文件）、版权声明、许可证全文及显著修改记录；若叠加随包 `ffmpeg`（GPL-2.0-or-later）或 `Lensfun`（CC BY-SA 3.0），须一并履行各自义务。
4. **修改源码义务与 §13 网络交互差异**：
   - 本地分发修改版：触发 §§4–6 源码公开义务。
   - 纯个人本地使用且不分发：一般不触发公开义务。
   - 若未来提供云端服务或类似 RapidOne `remote.rs` 的局域网 Web 交互功能：触发 **AGPL §13**，必须在界面显著位置免费提供修改版完整对应源码下载。
5. **免费 / 非商业用途能否免除 AGPL 义务？**
   - **明确不能**。AGPL-3.0 不存在“免费或非商业免除”条款；义务由分发与网络交互行为触发，与是否收费无关。
6. **版权与声明保留**：若涉及任何 AGPL 源码，须完整保留 `Copyright Chris Cork`、原许可声明、修改说明与界面 "Appropriate Legal Notices"。

---

## 三、AI 模型与模型权重逐项合规审查

> [!IMPORTANT]
> 代码仓库许可 ≠ 模型权重许可 ≠ 训练数据集许可。必须三者同时满足商用与分发合规。

### 3.1 排查结论：高风险/禁用模型
- 两个参考仓默认管线**均未使用** `InsightFace/buffalo_l`、`BiSeNet/face-parsing`、`GFPGAN`、`MODNet`、`RMBG-2.0`（RapidRetouch 文档明确因商业许可规避）。
- **本项目中严禁复用的高风险组件**：
  1. **`MoGe-2`**（`vits`/`vitb` normal）：RapidOne 误标为 MIT，但微软上游 `microsoft/MoGe` 已将其权重收紧为 **`CC BY-NC-SA 4.0`（非商用）**。
  2. **`clarity_unet_disp.bin`**：RapidOne 源码注明基于 Adobe Lightroom 渲染图训练，存在潜在服务条款风险。
  3. **`Depth Anything V2` Base / Large / Giant**：非商用 `CC-BY-NC-4.0`（仅 **Small** 为 Apache-2.0）。
  4. **`StarNet 2` / `GraXpert`**：专有许可 / `GPL-3.0` + `CC BY-NC-SA 4.0`。
  5. **`RORem`**：`CreativeML OpenRAIL++-M`（含用途限制）。
  6. **`RapidOne rapidone-ffmpeg` / `Lensfun XML`**：`GPL-2.0-or-later` / `CC BY-SA 3.0`。

### 3.2 第三方依赖重点风险
- **`rawler = "0.8.0"`（`LGPL-2.1-only`）**：
  - **顺带发现 HaloLab 既有合规缺口**：`rust/crates/z30_raw_cull/Cargo.toml:8` 已直接依赖 `rawler 0.8.0`，但当前 `THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` **尚未记录其 LGPL-2.1 声明与分发义务**（静态链接需考虑可重链接对象文件或动态链接方案，并附带 LGPL-2.1 文本与对应源码获取途径）。建议在 M1 前一并补齐。
- **`rawpy >= 0.27.1`（底层 LibRaw）**：`LGPL-2.1` / `CDDL-1.0` / 商业三选一。本方案不采用 Python 侧车故不引入。
- **其余宽松依赖**：ONNX Runtime（MIT）、`ort`（MIT/Apache-2.0）、OpenCV（MIT/Apache-2.0）、`tiff`/`image`/`jpeg-encoder`（MIT/Apache-2.0）等均与 MIT 主仓兼容。

---

## 四、三种合规方案完整对比（供决策门拍板）

| 维度 | 方案 A：接受 AGPL-3.0-only | 方案 B：向原作者申请额外授权 | **方案 C：洁净室独立实现（推荐）** |
| --- | --- | --- | --- |
| **主仓协议影响** | 整合部分乃至整体须改用 `AGPL-3.0-only`（破坏现有 MIT 承诺且不可逆） | 视书面授权条款而定 | **完全保留 `MIT`**，完全契合 `docs/license-audit.md` |
| **工程与体积成本** | 继承 PyTorch/uv 双栈（~6.9 GB 威胁 C 盘）与无 Undo/sidecar 缺陷 | 商务沟通周期与结果不可控，且仍需重构架构 | **百 MB 级 Rust + ORT 原生引擎**，无 Python 膨胀，原生支持 `.portrait.json` 与全局 Undo |
| **法律风险** | 中低（仍须剔除 `MoGe-2` / `clarity_unet_disp.bin` 并履行 LGPL/GPL 义务） | 不确定（需核验所有贡献者版权） | **最低（零 AGPL 传染）** |
| **研发周期** | 短期整合快，长期维护重 | 等待外部答复，周期不可控 | 中等，可按 M1→M4 分阶段高质量交付 |

---

## 五、方案 C 洁净室推荐：许可兼容开源模型清单

| 用途 | 模型 | 代码许可 | 权重 / 训练数据许可 | 分发与注意事项 |
| --- | --- | --- | --- | --- |
| **人脸检测（已有）** | `face_detection_yunet_2023mar.onnx` | MIT | MIT（`opencv_zoo`） | 已在 HaloLab 集成，直接复用 |
| **睁闭眼检测（已有）** | `ocec_s.onnx` | MIT | MIT（`PINTO0309/OCEC`） | 已在 HaloLab 集成，保留复用 |
| **人脸 478 关键点** | `MediaPipe Face Landmarker` | Apache-2.0 | Apache-2.0（Google） | 替代非商用 InsightFace `buffalo_l`；核验转换后的 ONNX 权重来源与声明 |
| **人像部位分割（6 类）** | `MediaPipe Selfie Multiclass 256` | Apache-2.0 | Apache-2.0（Google） | 替代 CelebAMask-HQ 非商用 face-parsing；可自行脚本从官方 `.tflite` 转 ONNX |
| **主体/发丝抠图** | `BiRefNet lite`（ONNX） | MIT | MIT（`ZhengPeng7/BiRefNet`） | 6 GB 显存友好；直接用静态 ONNX，避免 `trust_remote_code=True` |
| **局部污点/物体消除** | `LaMa`（`lama_fp32.onnx`） | Apache-2.0 | Apache-2.0（Places2 **CC BY 4.0**） | 须在 `THIRD_PARTY_NOTICES.md` 保留 Places2 署名说明 |
| **可选点击分割** | `MobileSAM` | MIT | MIT（`Acly/MobileSAM`） | 按需下载，可选 M4 |
| **可选开放词汇定位** | `Grounding DINO tiny` | Apache-2.0 | Apache-2.0 | 按需下载，可选 M4 |
| **可选深度图（替代 MoGe-2）** | `Depth Anything V2 Small` | Apache-2.0 | Apache-2.0 | **严禁使用 Base/Large/Giant** |

> [!TIP]
> 磨皮、祛痘、肤色均匀、毛孔保留、油光控制、眼袋/黑眼圈/红血丝、牙齿美白、唇部平滑、Dodge & Burn、背景光照拟合等核心功能**全部采用经典数学与信号处理算法独立实现**，既零生成式“换脸”风险，又彻底无模型许可负担。

---

## 六、M0 合规决策门清单（待用户确认）

- [ ] **D1（核心决策）**：确认采用 **方案 C（洁净室独立实现，保持 MIT）** / 方案 A / 方案 B？
- [ ] **D2（既有缺口修复）**：是否授权在后续实施阶段同步补齐 `THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 中对 `rawler 0.8.0`（`LGPL-2.1-only`）的声明及合规说明？
- [ ] **D3（模型交付方式）**：核心小模型（Face Landmarker / Selfie Multiclass）随包或按需下载？重型模型（BiRefNet lite / LaMa）默认按需下载并允许自定义目录（默认引导 D/E 盘）及离线包导入？
