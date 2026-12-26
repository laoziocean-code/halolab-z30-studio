# HaloLab Z30 Studio

面向 **Nikon Z30（C 1.20 · HaloLab / Wonder Lantern 扩展）** 的跨平台配套桌面工作台，采用 **MIT 协议** 独立维护，通过公开协议与 JSON 清单与固件仓库解耦，零账号、零后端、全本地离线可用。

> [!NOTE]
> 当前版本：**v0.2.0（Windows 桌面版 + Android arm64 手机伴侣端）**。一套代码双端自适应：桌面端保留 7 工作台完整暗房与读卡器能力，Android 端自动切换为底部 5 Tab 户外伴侣界面（自动绑定相机 Wi-Fi 网卡绕过 4G/5G、传图直存系统相册、离线 Rust 云创/NP3/姿势框/快门音效无线秒推）。

## 核心架构

- **UI 层（`app/`）**：Flutter 无边框暗色桌面端（Linear/Raycast 风格侧边栏 + Liquid Glass 卡片 + 实时分屏调色预览 + 波形裁剪器）
- **Rust 核心引擎（`rust/`）**：通过 `dart:ffi` 调用 `z30_core_api.dll`：
  - `z30_lut_yf4`：EXPEED 6 硬件 `MP01 + HS01 + RG01` CIEDE2000 联合拟合（1 KB Direct-ISP）、完整 `16.5 MiB DLTP v5`（`17,306,112 B`）与兼容 `64 MiB Linear v1` 真 3D LUT 编解码，以及全格式（含 `HS01` 32 扇区 HSL）实时预览渲染
  - `z30_np3`：洁净室 MIT 版 Nikon `.NP3` / `.NCP`（含 Flexible Color `0310`、257 点自定义曲线、8 色相 Color Blender、3 轮 Color Grading）解析与编译
  - `z30_audio`：纯 Rust（`symphonia`，零 FFmpeg 依赖）音频解码、自动去静音、抗混叠重采样至 `8000 Hz` / `48000 Hz` 单声道 16-bit 标准 44B WAV，内置 6 套原创物理建模机械快门预设
  - `z30_pose`：Zhang-Suen 细化 + RDP 抽稀线稿提取与 `0x5047` `POSE.BIN` 打包校验
  - `z30_raw_cull`：快速提取 `.NEF` 内嵌全尺寸 JPEG 预览、dHash 连拍去重、锐度/曝光分析与 `.xmp` sidecar 导出
  - `z30_checksum`：IEEE 802.3 CRC-32 与 FIPS 180-4 SHA-256
- **本地离线 AI（`native/` + `models/`）**：可选 MIT ONNX Runtime 桥接（YuNet 人脸 5 关键点 + OCEC-S 闭眼识别），缺失时自动回退纯 Rust 引擎
- **通信与存储（`packages/`）**：
  - `z30_ptpip`：纯 Dart 免驱 PTP/IP 客户端（TCP `:15740`，零重复拷贝收包队列 + 命令串行锁 + `0x9FFx` / `0x9F8x` 分块 CRC32 文件读写 + `getThumb` 缩略图）
  - `z30_sd_card`：读卡器自动识别、原子写盘、残留 `EG209020.BIN` 一键清理

## 七大工作台

1. **设备连接**：Wi-Fi 热点 IP 直连（含本机代理提示与 `0x9F80` 能力检测）+ SD 卡盘符自动探测
2. **传图归档**：SD 卡 DCIM 与 Wi-Fi 相机缩略图预览（含 NEF 嵌图与 Wi-Fi `getThumb`）、增量归档与 CRC32 校验后安全移动
3. **暗房筛图**：NEF 极速预览（LRU 内存上限防 OOM）、Isolate 后台连拍去重 + 闭眼/模糊识别、双图缩放对比、快捷键打星/淘汰、回收站安全清理与 `.xmp` 导出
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
- **[opencv/opencv_zoo](https://github.com/opencv/opencv_zoo)**（YuNet）、**[PINTO0309/OCEC](https://github.com/PINTO0309/OCEC)**、**[microsoft/onnxruntime](https://github.com/microsoft/onnxruntime)**、**[pdeljanov/Symphonia](https://github.com/pdeljanov/Symphonia)**：本地离线 AI 闭眼检测与纯 Rust 音频解码支持

## 免费声明与自愿赞赏

**HaloLab Z30 Studio** 永久免费开源、零账号、零广告、无后端，严禁用于任何商用倒卖。如果这套桌面与手机伴侣工具让你的拍摄和后期更加顺手，欢迎自愿请作者喝一杯蜜雪冰城 🧋（纯粹自愿支持）：

<p align="center">
  <img src="docs/assets/wechat_pay.png" alt="微信赞赏码" width="240" />
  &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;
  <img src="docs/assets/alipay.jpg" alt="支付宝赞赏码" width="240" />
</p>
