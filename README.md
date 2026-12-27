# HaloLab Z30 Studio

面向 **Nikon Z30（C 1.20 · HaloLab / Wonder Lantern 扩展）** 的跨平台配套桌面工作台，采用 **MIT 协议** 独立维护，通过公开协议与 JSON 清单与固件仓库解耦，零账号、零后端、全本地离线可用。

> [!NOTE]
> 当前版本：**v0.3.0（Windows 桌面版 + Android arm64 手机伴侣端）**。一套代码双端自适应，桌面端原生支持 **浅色 / 深色 / 随系统三态主题**（Linear / Raycast 精密中性风格），并重磅升级 **四层漏斗 AI 暗房筛图**（离线免费预处理 + 闭眼检测 + 内置 NIMA 审美评分 + 可选视觉大模型 8 维精评 + 交互式 HTML 报告 + 一键联动模拟相机）。

## ✨ 重点升级：四层漏斗 AI 暗房筛图

告别动辄数小时的手动翻片与盲目消耗 Token！全新升级的 **暗房筛图** 工作台融合了多款开源选片工具的核心优势，打造出「**开箱离线免费、按需 AI 精评、一键批量清理、结果无缝衔接调色**」的完整工作流：

| 层级 | 引擎能力 | 联网 / 费用 | 解决什么痛点 |
| :--- | :--- | :--- | :--- |
| **第 1 层 · Rust + EXIF** | MD5 精确去重 + DCT `pHash` 相似聚类 + 清晰度/过曝/欠曝 + EXIF 与尼康 `AFInfo2` 对焦点 | 全离线 · 免费 | 秒剔完全重复与糊片；**EXIF 时间窗 + 视觉相似**双因子聚类避免误删；自动保护 **HDR 包围曝光 / 全景序列**；**RAW（NEF）免误杀**暗调夜景 |
| **第 2 层 · 本地人脸与闭眼** | 内置 `YuNet + OCEC-S`（MIT）ONNX | 全离线 · 免费 | 自动识别闭眼废片并计算人脸区域锐度 |
| **第 3 层 · 本地客观审美** | 内置 `NIMA MobileNet`（Apache-2.0，随包自带） | 全离线 · 免费 | **无 API Key 也能给全库打客观审美分**，优先把好照片排在最前 |
| **第 4 层 · 视觉大模型精评** | 共用仿色 API Key；支持 **智谱 / 硅基流动 / 小米 MiMo / GPT / Gemini / Claude / Ollama** | 按需开启 · 省 Token | **默认仅评通过本地初筛的照片**（自带 429 退避重试与单张补评），一次输出 **8 维评分 + 等级 + 摄影师点评 + LR 修图参数 + 人像 5 项分析 + 发布文案/标签** |

### 暗房筛图核心亮点
- **零弹窗平铺参数条**：标题下方直接切换 **档位（`宽松` / `标准` / `大师` / `仅评分`）**、**去重（`关闭` / `严格` / `标准` / `宽松`）**、**`AI 精评 · 待评 XX` + `仅评初筛 / 全量评`**；按真实分数门槛进精选，绝不硬凑低分片。
- **三栏精密工作台 + 连拍折叠**：左侧胶片条默认折叠连拍组只显领头最佳帧（点 `×N` 原地展开对比），中央大图/双图对比（支持缩放与快捷键 `←/→`、`1–5`、`P/M/X/U`、`C`、`Del`），右侧详情栏汇总 8 维条形图、点评、EXIF 与判定理由。
- **一键批量清理 + 彻底删除勾选**：左侧筛选栏随当前分类动态提供 **`一键移除多连拍`（仅删重复副帧、保留领头最佳帧）**、**`删除全部淘汰`**、**`删除全部闭眼`**；底部默认安全移入系统回收站，勾选 **`彻底删除`** 后经二次强确认方可永久清理。
- **单文件交互式 HTML 摄影报告**：零外链、内嵌 Base64 缩略图，自带关键词/等级/分类/排序筛选、**SVG 8 维雷达图**、连拍对比组折叠展开、全屏灯箱、LR 参数与发布文案一键复制、以及 **暗色暗房版 ↔ 浅色打印版** 切换。
- **杀手级跨模块联动**：在 AI 评片详情栏点击 **「模拟相机」**，即可把该照片的 Lightroom 调整建议直接转为配方并跳转「模拟相机」实时预览或编译进 Z30 机内滤镜。
- **Nikon Z30 `.NEF` 深度容错**：递归扫描 `SubIFDs` 读取真实 `5600×3728` 分辨率（告别 `160×120` 缩略图误判）；主预览损坏时自动回退至 `sub2`（1620×1080）备用预览，单张坏图自动跳过绝不中断整批分析。
- **本地断点续跑缓存**：结果按目录索引保存在本机 `%APPDATA%\HaloLabZ30Studio\cull_cache\`，不污染照片目录，重启秒开续跑；支持导出 **四文件夹归档（`精选 / 普通 / 废片 / 去重` + 保留原结构 + `特质-拍摄时间` 自动重命名）** 与 Adobe `.xmp` sidecar。

## 核心架构

- **UI 层（`app/`）**：Flutter 无边框桌面端（Linear / Raycast 精密中性风格，支持 **浅色 / 深色 / 随系统** 实时无缝切换 + 实时分屏调色预览 + 波形裁剪器）
- **Rust 核心引擎（`rust/`）**：通过 `dart:ffi` 调用 `z30_core_api.dll`：
  - `z30_lut_yf4`：EXPEED 6 硬件 `MP01 + HS01 + RG01` CIEDE2000 联合拟合（1 KB Direct-ISP）、完整 `16.5 MiB DLTP v5`（`17,306,112 B`）与兼容 `64 MiB Linear v1` 真 3D LUT 编解码，以及全格式（含 `HS01` 32 扇区 HSL）实时预览渲染
  - `z30_np3`：洁净室 MIT 版 Nikon `.NP3` / `.NCP`（含 Flexible Color `0310`、257 点自定义曲线、8 色相 Color Blender、3 轮 Color Grading）解析与编译
  - `z30_audio`：纯 Rust（`symphonia`，零 FFmpeg 依赖）音频解码、自动去静音、抗混叠重采样至 `8000 Hz` / `48000 Hz` 单声道 16-bit 标准 44B WAV，内置 6 套原创物理建模机械快门预设
  - `z30_pose`：Zhang-Suen 细化 + RDP 抽稀线稿提取与 `0x5047` `POSE.BIN` 打包校验
  - `z30_raw_cull`：快速提取 `.NEF` 内嵌预览 JPEG、**MD5 精确去重**、**DCT `pHash` + `dHash` 感知哈希**、**JPG/NEF EXIF 与 `SubIFDs` + Nikon `AFInfo2` 对焦点解析**、区域锐度/曝光分析与 `.xmp` sidecar 导出
  - `z30_checksum`：IEEE 802.3 CRC-32 与 FIPS 180-4 SHA-256
- **本地离线 AI（`native/` + `models/`）**：随包内置 MIT / Apache-2.0 ONNX Runtime 桥接（**YuNet 人脸 5 关键点 + OCEC-S 闭眼识别 + NIMA MobileNet 离线审美评分**），缺失时自动回退纯 Rust 引擎
- **通信与存储（`packages/`）**：
  - `z30_ptpip`：纯 Dart 免驱 PTP/IP 客户端（TCP `:15740`，零重复拷贝收包队列 + 命令串行锁 + `0x9FFx` / `0x9F8x` 分块 CRC32 文件读写 + `getThumb` 缩略图）
  - `z30_sd_card`：读卡器自动识别、原子写盘、残留 `EG209020.BIN` 一键清理

## 七大工作台

1. **设备连接**：Wi-Fi 热点 IP 直连（含本机代理提示与 `0x9F80` 能力检测）+ SD 卡盘符自动探测
2. **传图归档**：SD 卡 DCIM 与 Wi-Fi 相机缩略图预览（含 NEF 嵌图与 Wi-Fi `getThumb`）、增量归档与 CRC32 校验后安全移动
3. **暗房筛图（重磅升级）**：三栏工作台 + 四层漏斗 AI 选片（MD5/pHash 去重、EXIF/AF 解析、闭眼检测、内置 NIMA 离线审美、可选大模型 8 维点评与修图建议）、HDR/全景保护、一键移除多连拍 & 彻底删除勾选、暗灰/打印双主题交互式 HTML 报告、四文件夹归档、`.xmp` 导出与一键联动模拟相机
4. **固件更新**：校验 Loader `0x6926a9df`、CRC-32/SHA-256 核验、原子写卡或 Wi-Fi `0x9FF2` 热更 `WL.PATCH`、刷完一键删 `EG209020.BIN`
5. **LUT 与云创**：云创 NP3（`B01~B16`）与胶片 LUT（`LUT01~LUT16`）双库隔离、300+ 离线预设、`.cube` 后台编译为真 `DLTP v5` / `Linear v1` / `1KB DE2000 Direct-ISP`、原始 `.NP3/.NCP` 直接实时预览与编译写入、大尺寸 `.YF4` 预览、`CAM_NAMES.TXT` 读写与 Wi-Fi 直推
6. **姿势框**：姿势母库 + 5 大主题包 + 6×5 相机装配板 + 横拍 3:2 / 竖拍 2:3 模拟 + Z30 机内中文字库缺字预警 + 白底线稿自动提取
7. **快门音效**：纯 Rust 导入 WAV/MP3/FLAC/OGG/M4A、交互式波形裁剪与自动去静音、峰值归一化与防爆音淡出、6 套内置原创机械快门预设、Windows 原生试听与 5 槽位（`SHUTTER.WAV` + `1..4.WAV`）写卡/Wi-Fi 推送

## 构建与验证

```powershell
# Windows 桌面便携包：全量测试 + Rust DLL + Flutter Windows Release
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/build_windows.ps1

# Android arm64 手机伴侣 APK：交叉编译 libz30_core_api.so + Flutter Android Release
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/build_android.ps1
```

产物输出至 `dist/HaloLabZ30Studio/halolab_z30_studio.exe` 与 `dist/HaloLab-Z30-Mobile-v0.2.0-arm64.apk`。

## 开源许可与致谢上游

本仓库源码基于 [MIT License](LICENSE) 独立发布，与固件仓库 **[HaloLab-Z30](https://github.com/laoziocean-code/HaloLab-Z30)** 通过公开协议及文件契约解耦。依赖与参考项目合规边界详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [docs/license-audit.md](docs/license-audit.md)。

衷心感谢所有上游开源项目与创作者：
- **[WonderLantern/wonder-lantern-z30](https://github.com/WonderLantern/wonder-lantern-z30)** & **[vic2349/Wonder-Lantern](https://github.com/vic2349/Wonder-Lantern)**：固件底座与核心无线协议契约（`0x9FF2~0x9FF6`、`ZYF4`、`0x5047` 姿势表）
- **[Miku-Z/z30-direct-isp-tool](https://github.com/Miku-Z/z30-direct-isp-tool)**：EXPEED 6 Direct-ISP 1 KB 硬件直出编码基础
- **[andreavolpato/spektrafilm](https://github.com/andreavolpato/spektrafilm)**（CC BY-SA 4.0）、**[YahiaAngelo/Film-Luts](https://github.com/YahiaAngelo/Film-Luts)**（MIT）、**[slaycamera/luts](https://github.com/slaycamera/luts)**（CC BY 4.0）、**[darkyboys/gtg-color-grading](https://github.com/darkyboys/gtg-color-grading)**（CC0）：提供丰富的胶片 LUT 色彩预设资产
- **[opencv/opencv_zoo](https://github.com/opencv/opencv_zoo)**（YuNet）、**[PINTO0309/OCEC](https://github.com/PINTO0309/OCEC)**、**[idealo/image-quality-assessment](https://github.com/idealo/image-quality-assessment)**（NIMA MobileNet，Apache-2.0）、**[microsoft/onnxruntime](https://github.com/microsoft/onnxruntime)**、**[pdeljanov/Symphonia](https://github.com/pdeljanov/Symphonia)**：本地离线 AI 人脸/闭眼/审美评分与纯 Rust 音频解码支持
- **AI 选片设计灵感**：融合自本人开源项目 **[laoziocean-code/ai-photo-manager](https://github.com/laoziocean-code/ai-photo-manager)**，并参考了 `ncoevoet/facet`、`ChrisChen667788/pixcull`、`jamesphotography/SuperPicky` 的连拍折叠、双因子聚类、HDR/全景保护与可解释决策思路

## 免费声明与自愿赞赏

**HaloLab Z30 Studio** 永久免费开源、零账号、零广告、无后端，严禁用于任何商用倒卖。如果这套桌面与手机伴侣工具让你的拍摄和后期更加顺手，欢迎自愿请作者喝一杯蜜雪冰城 🧋（纯粹自愿支持）：

<p align="center">
  <img src="docs/assets/wechat_pay.png" alt="微信赞赏码" width="240" />
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <img src="docs/assets/alipay.jpg" alt="支付宝赞赏码" width="240" />
</p>
