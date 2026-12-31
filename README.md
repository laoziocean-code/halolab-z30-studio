# HaloLab Z30 Studio

<p align="left">
  <a href="https://github.com/laoziocean-code/halolab-z30-studio/releases"><img src="https://img.shields.io/github/v/release/laoziocean-code/halolab-z30-studio?style=for-the-badge&labelColor=0b3f46&color=d9822b&label=Studio%20Release" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-177a7c?style=for-the-badge&labelColor=0b3f46" alt="License: MIT"></a>
  <a href="https://github.com/laoziocean-code/HaloLab-Z30"><img src="https://img.shields.io/badge/Firmware-HaloLab%20Z30%20v6.1%20(WLCL%202.0)-0b3f46?style=for-the-badge&color=2b6cb0" alt="HaloLab Z30 Firmware"></a>
</p>

面向 **Nikon Z30（C 1.20 · 适配 [Wonder Lantern Z30](https://github.com/WonderLantern/wonder-lantern-z30) 与非官方衍生版 [HaloLab Z30](https://github.com/laoziocean-code/HaloLab-Z30)）** 的跨平台配套客户端，采用 **MIT 协议** 独立维护，通过公开 PTP/IP 协议与 SD 卡文件契约与固件仓库完全解耦，零账号、零后端、全本地离线可用。本工具为独立社区软件，并非 Wonder Lantern 或 Nikon 官方发布。

> [!NOTE]
> 当前版本：**[v0.5.4](https://github.com/laoziocean-code/halolab-z30-studio/releases/tag/v0.5.4)（Android arm64 手机伴侣端发布；Windows 桌面便携版见 [v0.4.0](https://github.com/laoziocean-code/halolab-z30-studio/releases/tag/v0.4.0)）**。  
> 配合固件 **[HaloLab Z30 v6.1-halolab](https://github.com/laoziocean-code/HaloLab-Z30/releases/tag/v6.1-halolab)**（`halolab-v28`）新增 **按模式记忆风格（P/S/A/M/U1/U2/U3 绑定模拟相机与滤镜）、槽位删除/交换、姿势导演与手绘草图编辑器、Rust LUT 导入器严格域名校验（拒绝 1D LUT / 非 `[0,1]` 域 / NaN），并彻底清理 CC BY-SA 错域 `sp_*` 与反相负片资产**。

---

## ✨ v0.5.4 主要升级（基于 v0.4.0）

- **按模式记忆风格 & 姿势导演**：支持 `0x9F8C` 槽位删除/交换、`0x9F8D` 跨模式色彩记忆配置面板，以及姿势镜像/线框色/缩放控制与草图编辑器。
- **LUT 导入器安全加固**：`z30_lut_yf4` 严格拒绝 `LUT_1D_SIZE`、非 `[0, 1]` 的 `DOMAIN_MIN/MAX` 及 `NaN/Inf` 数值，避免导入 Log/HDR LUT 时静默错算。
- **预设母库合规与画质清理**：彻底移除 30 个 CC BY-SA `sp_*` / 反相负片文件（`sp_provia_print` / `sp_velvia_print`），离线母库精简为 **384 套合规预设**，内置视频 LUT 扩充至 **10 套**。

## ✨ v0.4.0 既有核心特性（移动暗房 + 无线控制）

### 1. 5 GHz STA 无线自动发现 & 首页快捷胶囊控制条
- **双模无缝连接**：支持 **5 GHz STA 模式**（相机连手机热点或路由器，打开 App 自动扫描发现或填 IP 直连，手机 4G/5G 不断网）与传统相机热点模式（自动绑定 Wi-Fi 网卡绕过移动数据干扰）。
- **首页快捷胶囊**：连接后直接一键切换机内视频色调（**SDR / HLG / N-Log**）、开启/关闭实况照片、切换 **64 款模拟相机（32 云创 + 32 胶片 LUT）**、修改 Fn1/Fn2 绑定、以及 **可视化拖拽编辑相机两页 `i` 菜单布局**。

### 2. 全新传图队列 v2（更快、防杀、无损 GPS）
- **智能快筛与滑动多选**：支持「今天 / 近 3 天 / 本周 / 近 100 张 / 全部」一键筛选、网格拖拽滑动多选、历史传输抽屉与实时直方图对比预览。
- **Android 前台保活防杀**：新增 `TransferForegroundService` 前台服务保障大批量导出不中断。
- **无损写入手机 GPS & 兼容抖音实况**：支持为照片无损补写当前手机 GPS 地理坐标，并自动规范化历史 LVP 实况照片封装格式以兼容系统相册与抖音直发。

### 3. 手机端胶片快冲页 & 视频 LUT 调色页
- **胶片快冲暗房（`mobile_film_darkroom_page`）**：手机端直接读取 **NEF / JPG**，提供 **浓度 / 曝光 / 色温 / 颗粒 / 35mm 烧边** 5 维实时滑块冲洗直出相册。
- **视频 LUT 调色页（`video_lut_page`）**：内置 10 款纯数学定标的 `33³` **N-Log / HLG / SDR** 视频 LUT（`VideoLutEngine.kt`），拍完 4K HLG / N-Log 手机直接套 LUT 导出成片。
- **精选母库 & 中文影调光线指南**：全套内置 **384 套合规离线预设**（182 云创 NP3 + 202 经典胶片 LUT，含 10 套 HaloLab 原创人像配方）与 10 套视频 LUT，每套均附中文影调特点与适用光线建议。

### 4. 半按对焦音工坊（`HALF.WAV` 一键推送）
- 新增 **6 款程序化合成经典半按对焦音**（`half_press_synth.dart`），一键无线推送至相机 `HALF.WAV`（同时保留 5 槽位 `SHUTTER.WAV` + `1..4.WAV` 快门音工坊）。

### 5. Windows 桌面端：四层漏斗 AI 暗房筛图（延续并强化）
| 层级 | 引擎能力 | 联网 / 费用 | 解决什么痛点 |
| :--- | :--- | :--- | :--- |
| **第 1 层 · Rust + EXIF** | MD5 精确去重 + DCT `pHash` 相似聚类 + 清晰度/过曝/欠曝 + EXIF 与尼康 `AFInfo2` 对焦点 | 全离线 · 免费 | 秒剔重复与糊片；双因子聚类避免误删；自动保护 **HDR / 全景序列**；**NEF 免误杀**暗调夜景 |
| **第 2 层 · 本地人脸与闭眼** | 内置 `YuNet + OCEC-S`（MIT）ONNX | 全离线 · 免费 | 自动识别闭眼废片并计算人脸区域锐度 |
| **第 3 层 · 本地客观审美** | 内置 `NIMA MobileNet`（Apache-2.0，随包自带） | 全离线 · 免费 | 无 API Key 也能给全库打客观审美分，好片优先置顶 |
| **第 4 层 · 视觉大模型精评** | 支持智谱 / 硅基流动 / 小米 MiMo / GPT / Gemini / Claude / Ollama | 按需开启 · 省 Token | 仅评通过本地初筛的照片，输出 8 维评分、点评、LR 修图参数、人像分析与交互式 HTML 报告，并可一键联动模拟相机 |

---

## 核心架构

- **UI 层（`app/`）**：一套 Flutter 代码双端自适应（Windows 精密中性桌面端 + Android 液态玻璃手机伴侣，支持 **浅色 / 深色 / 随系统** 三态主题）
- **Rust 核心引擎（`rust/`）**：通过 `dart:ffi` 调用 `z30_core_api.dll` / `libz30_core_api.so`：
  - `z30_lut_yf4`：EXPEED 6 硬件 `MP01 + HS01 + RG01` CIEDE2000 联合拟合（1 KB Direct-ISP）、完整 `16.5 MiB DLTP v5` 与 `64 MiB Linear v1` 真 3D LUT 编解码及实时预览
  - `z30_np3`：洁净室 MIT 版 Nikon `.NP3` / `.NCP`（含 Flexible Color `0310`、257 点自定义曲线、8 色相 Color Blender、3 轮 Color Grading）解析与编译
  - `z30_audio`：纯 Rust（`symphonia`，零 FFmpeg 依赖）解码、自动去静音、重采样与 6 套原创物理建模机械快门预设
  - `z30_pose`：Zhang-Suen 细化 + RDP 抽稀线稿提取与 `0x5047` `POSE.BIN` 打包校验
  - `z30_raw_cull`：`.NEF` 内嵌高清预览与 RAW 解码、MD5 / `pHash` / `dHash`、EXIF + `AFInfo2` 解析与 `.xmp` sidecar 导出
  - `z30_checksum`：IEEE 802.3 CRC-32 与 FIPS 180-4 SHA-256
- **本地离线 AI（`native/` + `models/`）**：随 Windows 便携包内置 MIT / Apache-2.0 ONNX Runtime 桥接（YuNet + OCEC-S + NIMA MobileNet），缺失时自动回退纯 Rust 引擎
- **通信与存储（`packages/`）**：
  - `z30_ptpip`：纯 Dart 免驱 PTP/IP 客户端（TCP `:15740`，支持 5 GHz STA 局域网自动发现 `sta_discovery`、`sta_client`、`0x9FFx` / `0x9F8x` 分块 CRC32 文件读写与无线热更）
  - `z30_sd_card`：读卡器自动识别、原子写盘、残留 `EG209020.BIN` 一键清理

## 构建与验证

```powershell
# Windows 桌面便携包：全量测试 + Rust DLL + Flutter Windows Release
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/build_windows.ps1

# Android arm64 手机伴侣 APK：交叉编译 libz30_core_api.so + Flutter Android Release
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/build_android.ps1
```

产物输出至 `dist/HaloLabZ30Studio/halolab_z30_studio.exe` 与 `dist/HaloLab-Z30-Mobile-v0.5.4-arm64.apk`。

## 开源许可与致谢上游

本仓库源码基于 **[MIT License](LICENSE)** 独立发布，与遵循 **WLCL 2.0** 的固件仓库 **[HaloLab-Z30](https://github.com/laoziocean-code/HaloLab-Z30)** 仅通过公开协议及文件契约交互解耦，不混入固件侧源码，亦不分发任何尼康原厂固件（`Z_30_0120.bin` / `EG209020.BIN`）。完整依赖与合规边界见 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)** 与 **[docs/license-audit.md](docs/license-audit.md)**。

衷心感谢所有上游开源项目与创作者：
- **[WonderLantern/wonder-lantern-z30](https://github.com/WonderLantern/wonder-lantern-z30)** & **[vic2349/Wonder-Lantern](https://github.com/vic2349/Wonder-Lantern)**：固件生态底座与核心无线协议契约（`0x9FF2~0x9FF6`、`ZYF4`、`0x5047` 姿势表）
- **[Miku-Z/z30-direct-isp-tool](https://github.com/Miku-Z/z30-direct-isp-tool)**：EXPEED 6 Direct-ISP 1 KB 硬件直出编码基础（本仓基于原 MIT 历史规范独立实现）
- **[YahiaAngelo/Film-Luts](https://github.com/YahiaAngelo/Film-Luts)**（MIT）、**[slaycamera/luts](https://github.com/slaycamera/luts)**（CC BY 4.0）、**[darkyboys/gtg-color-grading](https://github.com/darkyboys/gtg-color-grading)**（CC0）：胶片 LUT 色彩预设资产
- **[opencv/opencv_zoo](https://github.com/opencv/opencv_zoo)**（YuNet）、**[PINTO0309/OCEC](https://github.com/PINTO0309/OCEC)**、**[idealo/image-quality-assessment](https://github.com/idealo/image-quality-assessment)**（NIMA MobileNet，Apache-2.0）、**[microsoft/onnxruntime](https://github.com/microsoft/onnxruntime)**、**[pdeljanov/Symphonia](https://github.com/pdeljanov/Symphonia)**：本地离线 AI 与纯 Rust 音频解码支持
- **AI 选片设计灵感**：融合自本人开源项目 **[laoziocean-code/ai-photo-manager](https://github.com/laoziocean-code/ai-photo-manager)**，并参考了 `ncoevoet/facet`、`ChrisChen667788/pixcull`、`jamesphotography/SuperPicky` 的连拍折叠、双因子聚类、HDR/全景保护与可解释决策思路

## 免费声明与自愿赞赏

**HaloLab Z30 Studio** 永久免费开源、零账号、零广告、无后端，严禁用于任何商用倒卖。自愿赞赏不影响免费使用全部功能。如果这套桌面与手机伴侣工具让你的拍摄和后期更加顺手，欢迎自愿请作者喝一杯蜜雪冰城 🧋：

<p align="center">
  <img src="docs/assets/wechat_pay.png" alt="微信赞赏码" width="240" />
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <img src="docs/assets/alipay.jpg" alt="支付宝赞赏码" width="240" />
</p>
