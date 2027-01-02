# HaloLab Portrait Darkroom — 项目与技术现状审计报告

> 文档版本：V1.0（M0 审计基线）  
> 审计日期：2027-01-01  
> 审计方式：基于本地真实源码的只读并行审计（未修改任何业务代码、未触碰 `main` 分支）  
> 协作说明：本次由 ORCA 会话并行派发 4 名只读审计 Agent 完成；本机虽安装 `DeepSeek Harness`，但当前会话未挂载直连外部 `H`/`deepSeek` CLI 工具，后续代码实施阶段将按实际可用交接方式移交 `deepSeek` 唯一执行。

---

## 一、审计对象与客观边界

| 仓库 | 本地路径 / 分支 / 提交 | 版本与许可 | 说明 |
| --- | --- | --- | --- |
| **HaloLab Z30 Studio** | `C:\Users\laoziocean\orca\workspaces\orca\halolab-z30-studio`<br>分支 `laoziocean-code/orca`（`e7ee101`） | `v0.5.4+17` · `MIT` | 独立 worktree（`main` 位于 `D:/Z30刷机/halolab-z30-studio`）；工作区干净 |
| **RapidOne** | 浅克隆至 scratch `RapidOne`<br>分支 `main`（`9aabd46`） | `v1.5.0` · `AGPL-3.0-only` | 仓库内**不含** Retouch 源码，外部锁定 `RapidRetouch-module` |
| **RapidRetouch** | 浅克隆至 scratch `RapidRetouch`<br>分支 `master`（`d6f9a84`） | `v1.0.3` · `AGPL-3.0-only` | 独立停更版本，含完整 Python 精修引擎源码 |

> [!WARNING]
> **客观核查边界声明**：`RapidOne` 的 `package.json` 与 `src-tauri/Cargo.toml` 均通过外部 Git 依赖锁定 `github.com/crispin81/RapidRetouch-module`（`branch=module`, commit `887a5915e3a42df936347dc0e8a8b9ed74f6f737`, `v1.0.4`）。本次未克隆该外部模块仓库，因此 `tauri-plugin-rapidretouch` 的 Rust 内部包装层、模块内 React UI，以及 RapidOne README 中宣称的 v1.3.0~v1.4.1 Retouch 独有新功能（按人设置、手部去青筋关节、液化画笔、面部塑形、发丝移除 beta）均如实标注为**外部依赖/待补核**，不视为本机源码已证实事实。

---

## 二、本机硬件与开发环境实测

| 项目 | 实测值 | 对人像精修架构的约束 |
| --- | --- | --- |
| **机型 / CPU** | LENOVO 82GR · AMD Ryzen 7 4800H（8C / 16T） | 经典像素算法多核 CPU 极快 |
| **内存（RAM）** | 15.9 GB | 24 MP 并发安全；45 MP 全图需限流（≤2 并发） |
| **显卡（GPU）** | NVIDIA GeForce RTX 2060（**6144 MiB VRAM**，驱动 610.88） | **6 GB 显存红线**：BiRefNet 须降级 `1024px`/lite；禁用 FLUX.2 Klein 4B |
| **磁盘可用空间** | **C 盘 23.9 GB** / D 盘 121.2 GB / E 盘 223.9 GB | **C 盘空间红线**：严禁默认在 `%LOCALAPPDATA%` 展开 ~6.9 GB PyTorch CUDA 环境 |
| **工具链（`D:\devtools`）** | Flutter `3.50.4` / Dart `3.14.4`、`cargo`/`rustup`、`android-sdk`、`VSBuildTools`、`onnxruntime-win-x64-1.32.0` | 需通过环境变量接入 `RUSTUP_HOME` / `CARGO_HOME` |
| **Python 3.12** | 已装 `onnxruntime 1.28.0`、`opencv-python 5.0.0.93`、`numpy 2.5.1`、`scipy 1.18.0`、`pillow 12.3.0`、`rawpy 0.27.0`、`fastapi 0.141.1`、`pydantic 2.13.4` | 仅作本机工具/测试辅助，不建议打包为桌面主引擎 |

---

## 三、HaloLab Z30 Studio 现状审计

### 3.1 Flutter / Dart 结构与导航
- **无命名路由/GoRouter**：`app/lib/main.dart` 通过 `_StudioShellPageState._selected` + `IndexedStack`（桌面）及 `Offstage` + `TickerMode`（移动）管理页面索引：`0 ConnectPage`、`1 TransferPage`、`2 CullPage`、`3 FirmwarePage`、`4 ColorStudioPage`、`5 PoseStudioPage`、`6 ShutterStudioPage`、`7 MorePage`（仅移动）、`8 FilmDevelopPage`。
- **关键坑点**：桌面侧边栏 `_navItems` 分「工作台」（0,1,2,8）与「工坊」（3,4,5,6）两组，但 `_slotTop(int index)` 硬编码了 `index < 4` 与 `Positioned(top: _slotTop(3) + _itemH + 14)` 分割线位置，新增入口必须同步动态化。
- **状态与主题**：纯 `ChangeNotifier` 全局单例 `StudioState`（`app/lib/core/studio_state.dart`），偏好存 `%APPDATA%\HaloLabZ30Studio\settings.json`。主题遵循 Linear / Raycast 精密中性暗灰（`#0F1012` 画布、`#141518` 侧边栏、`#17181C` 哑光卡片、`#23252B` 1px 细边框，蓝绿焦点点缀），组件集中在 `app/lib/widgets/liquid_glass.dart` 与 `frameless_chrome.dart`。

### 3.2 Windows / Android 平台边界
- `app/windows/runner/main.cpp` 无自定义 C++ 插件；桌面端仅初始化 `window_manager`（1280×800，最小 980×640，无边框标题栏）。
- 全库**未使用 `if (dart.library.*)` 条件导入**，全部靠运行时 `Platform.isWindows` / `Platform.isAndroid` 守卫与 `isMobileIosLayout(context)`（`Platform.isAndroid || width < 820`）隔离。
- Android 专属能力收口在 `AndroidPlatformBridge`（`MethodChannel('com.halolab.z30/platform')`）与 Kotlin 原生代码。

### 3.3 Rust 核心、`z30_raw_cull` 与 FFI
- `rust/Cargo.toml`（edition 2021）含 7 个 crate：`z30_checksum`、`z30_lut_yf4`、`z30_np3`、`z30_pose`、`z30_raw_cull`、`z30_audio`、`z30_core_api`（`cdylib` 统一 C ABI）。
- `app/lib/core/native_core.dart` 支持在后台 `Isolate.run(...)` 中独立打开 `z30_core_api.dll` / `libz30_core_api.so`。
- **`z30_raw_cull` 真实能力边界**：
  - 仅依赖 `rawler = "0.8.0"`（零 C 依赖，可干净交叉编译 Android arm64）。
  - 支持 NEF 最大内嵌 JPEG 提取（`z30_find_nef_jpeg`）与 14-bit Bayer 解码（`z30_decode_nef_rgba`，**仅输出 8-bit RGBA，无 16-bit / ICC 输出**）。
  - `exif.rs` 为**纯只读** EXIF/MakerNote AFInfo2 解析器（无 EXIF/ICC 写入能力）。
  - **Rust 侧无 JPEG / TIFF 编码器**。

### 3.4 `native/` 与 `models/` 现有 ONNX 实现
- `native/z30_onnx_eye.cpp`（仅 Windows，MSVC `/LD /O2 /std:c++17`）编译为 `z30_onnx_eye.dll`。
- 模型：`face_detection_yunet_2023mar.onnx`（233 KB, MIT）、`ocec_s.onnx`（495 KB, MIT）、`nima_mobilenet_aesthetic.onnx`（12.9 MB, Apache-2.0）。
- `app/lib/core/onnx_eye.dart:141-145` 在打开 `z30_onnx_eye.dll` 前显式预加载同目录 `onnxruntime.dll`（ORT 1.32.0），防止 System32 冲突。
- **仅启用 CPU Execution Provider**（`SetIntraOpNumThreads(2)`），未配置 DirectML/CUDA。

### 3.5 图片导入、预览、缓存、导出与构建
- **现成子进程范式**：`app/lib/core/spektra_host_client.dart` 已验证通过 `stdin/stdout` 二进制帧协议（`[u32 LE headerLen][u32 LE payloadLen][UTF-8 JSON][raw bytes]`）驱动外部宿主 `spektralab-host.exe` 完成胶片冲印预览与 JPEG/16-bit TIFF 导出。
- **缓存与导出规范**：`CullCacheStore` 将元数据缓存至 `%APPDATA%\HaloLabZ30Studio\cull_cache\<sha1>.json`（不污染原片目录）；`FilmDevelopPage` 用内存 `ui.Image` LRU（上限 180 张）；导出遵循「子目录 + 防覆盖原图」契约。
- **依赖极克制**：`app/pubspec.yaml` 仅 `crypto`、`ffi`、`file_picker`、`window_manager` 及本地包 `z30_ptpip`、`z30_sd_card`。
- **构建脚本**：`scripts/build_windows.ps1` 组装 `dist\HaloLabZ30Studio\` 便携目录；`scripts/build_android.ps1` 仅交叉编译 `arm64-v8a` `libz30_core_api.so`，不编 `native/` 也不打包 `models/`。

### 3.6 架构五问结论摘要
1. **UI 接入层**：作为独立页面 `PortraitDarkroomPage` 接入 `_StudioShellPage`（`pageIndex: 9`），桌面侧边栏「工作台」组紧随「胶片冲印」，同步改造 `_slotTop` 动态分组；不放入移动端 `_mobileTabToPage`。
2. **调用方式**：采用 **Windows 独立原生子进程**（Rust + ONNX Runtime DirectML/CPU 编译为 `halolab-portrait-engine.exe`），而非 PyTorch Python 侧车，也非直接塞入 `z30_core_api.dll`。
3. **生命周期与通信**：复用并抽离 `spektra_host_client.dart` 的 `[u32 LE headerLen][u32 LE payloadLen][UTF-8 JSON][raw bytes]` 帧协议；懒启动、串行调度、独立超时、stderr 环形缓冲、OOM 自动降级 CPU 重启、关闭时 `shutdown` + 2s 超时强杀。
4. **Android 隔离**：不新增 Pub 插件、不改 `rust/Cargo.toml` 的 `z30_raw_cull`、不改 `scripts/build_android.ps1` 和 `pubspec.yaml` 的 `assets:`；客户端用 `Platform.isWindows` 守卫。
5. **复用边界**：通过 `StudioState` 新增 `sendPhotosToPortraitDarkroom(paths)` 瞬态队列衔接；复用 `extractNefJpeg`、`extractExifJson`、`md5Hex`、`computeHistogramRgbaAsync`、`explorer.exe /select,` 及 `spektra` 文件名防覆盖工具函数；零侵入既有相机连接/PTP/IP/LUT/胶片暗房/传图/姿势模块。

---

## 四、RapidOne / RapidRetouch 深度源码审计

### 4.1 目录与嵌入真相
- **RapidOne 内部无 Retouch 源码目录**，通过外部 `tauri-plugin-rapidretouch` 插件挂载（`src-tauri/src/lib.rs:101`）。
- 发布脚本 `scripts/prepare-release.sh` 将模块中的 Python `engine/` 与 `uv` 拷入安装包资源目录；同时 RapidOne 自身又用 Rust + `ort = "=2.0.0-rc.14"` 重写了 `selfie-multiclass-256.onnx`、`birefnet-lite.onnx`、`lama_fp32.onnx`、`moge-2` 等推理管线，**形成 PyTorch 与 ONNX 双栈并存、重复加载模型的割裂架构**。
- Edit 与 Retouch 之间通过磁盘交接：`sidecars/handoff/<filename>.tif`（16-bit 无压缩 RGB TIFF）及写回原目录 `<base>_retouched[-N].tif`。

### 4.2 通信协议真相核实
- `RapidRetouch`（v1.0.3）采用 **`rapidretouch-engine serve` 的 stdin/stdout JSON Lines 协议**（`server.py`，25 个方法白名单），初始化时 `os.dup(stdout)` 重定向 fd 1 到 stderr 防止第三方库污染协议流。
- 大图像传输：**全分辨率读写走本地文件路径**；**预览/缩略图/蒙版叠加走 sRGB 8-bit JPEG Base64 字符串**（无共享内存、无二进制帧）。
- **关键缺陷**：
  1. 会话编辑参数与画笔笔画**仅存内存**（`self.sessions`），`WRITE_SETTINGS_FILE = False`，子进程崩溃即全部丢失。
  2. `App.tsx` **无滑块参数 Undo/Redo 栈**（仅支持画笔级撤销）。
  3. 仅单图状态机 + 串行队列（靠 `Superseded` 异常取消过期渲染）。

### 4.3 核心算法与模型实现核实
- **人脸关键点**：`adapters/mediapipe_face.py`（MediaPipe Face Landmarker 478 点，全图 + `512px` 重叠切片检测小脸 + `1024px` 逐脸精定位，暗图 `gamma=0.6` 重试）。
- **皮肤/五官/人体分割**：`adapters/mediapipe_parts.py`（Selfie Multiclass 6 类）+ `tools/skin.py`（**无单独 face-parsing 模型**，注释明确因商用许可规避，改用脸颊/额头线性光 `(r,g)` 色度 Mahalanobis 距离模型）。
- **经典图像处理管线**（`tools/`）：`tone.py`（EV/WB/Dehaze/肤色保护 Vibrance/PCHIP 亮度曲线）、`skin.py`（痘痘曲率检出/双尺度磨皮/引导滤波保边/毛孔/油光/Hessian 皱纹/胡茬保护）、`eyes.py`（黑眼圈/眼袋/眼白/血丝/虹膜/眼神光/睫毛）、`mouth.py`（牙齿美白/唇色/饱和度/唇纹）、`backdrop_smooth.py`（Tukey biweight IRLS 光照拟合 + 4 阶非对称最小二乘 + Matting 保发丝 + 256px 块匹配颗粒）、`dodge_burn.py`（脸宽尺度光影分离）、`relight.py`（2D 椭圆径向渐变）、`fabric.py`（条纹/格纹方向一致性保护 + 褶皱阴影柔化）。
- **半成品/实验模块**：`tools/flyaways.py`（飞发消除，未接入 `server.py`，笔记称 3 轮失败暂停）、`tools/reflection.py`（眼镜反光，UI 标 alpha 有微弱残留）。
- **导出管线**：RapidRetouch `imageio.py`（16-bit zlib TIFF 含 ICC+XMP、JPEG Q100 4:4:4 含 ICC+EXIF）；**RapidOne `export.rs` 的 JPEG 导出缺失 ICC 与 EXIF**（需引以为戒）。

---

## 五、功能证据矩阵摘要（8 大模块）

| 模块 | RapidOne 主仓 | RapidRetouch v1.0.3 | HaloLab 可复用 | 建议阶段 |
| --- | --- | --- | --- | --- |
| **Tone**（7 项） | 全部已实现 | 6/7（缺独立 Contrast 滑块） | `color_recipe.rs` 已有 EV/WB/对比度/曲线基础，缺 Dehaze 与肤色保护 Vibrance | **M1** |
| **Skin**（8 项） | 仅部位分割蒙版在主仓；修皮在外部模块 | 全部已实现（经典 DSP） | 仅 YuNet 人脸框 | **M2**（基础）/ **M3**（分区与深纹） |
| **Eyes**（8 项） | 外部模块 | 全部已实现（无独立瞳孔细节滑块） | 无 | **M2**（基础）/ **M3**（虹膜/眼神光/睫毛） |
| **Mouth**（4 项） | 外部模块 | 全部已实现 | 无 | **M2** |
| **Backdrop**（5 项） | 主体分割（BiRefNet lite）在主仓 | 平滑/均匀/瑕疵/保护已实现；飞发未接入 | 无 | **M3**（平滑与保护）/ **M4**（飞发实验） |
| **Dodge & Burn / Relight**（4 项） | 3D Relight + 多种 Mask 在主仓 | 2D 塑形 + 径向 Relight + 手工画笔已实现 | 无 | **M2**（径向+画笔）/ **M3**（塑形）/ **M4**（3D） |
| **Clothes**（2 项） | 外部模块 | 褶皱已实现；局部明暗半成品 | 无 | **M4** |
| **Workflow**（9 项） | 完整（含 100 步全局 Undo + `.rpd` sidecar） | 缺滑块 Undo/Redo 与 sidecar 落盘 | 队列、LRU、预设与防覆盖可复用 | **M1**（骨架/Undo/导出） |

---

## 六、性能基线与内存/显存估算

| 分辨率 | 像素数 | RGB uint16 | RGB FP32（主管线） | RGBA FP32 |
| --- | --- | --- | --- | --- |
| **2048px 预览 (3:2)** | 2.80 MP | 16.0 MiB | **32.0 MiB** | 42.7 MiB |
| **24 MP 全尺寸** | 24.00 MP | 137.3 MiB | **274.7 MiB** | 366.2 MiB |
| **45 MP 全尺寸** | 45.44 MP | 260.0 MiB | **520.0 MiB** | 693.4 MiB |

- **精度约束**：`RapidRetouch` 开发笔记实测 FP16 中间缓存会在阈值工具引起 `±4.5/255` 漂移，阶段缓存须保持 **FP32**。
- **24 MP 并发内存峰值（15.9 GB RAM）**：单张约 7–10 GB（安全）；45 MP 全图无裁剪处理易达 12–15 GB 触发 swap，须限制导出并发（每张预留 1.4 GB）。
- **RTX 2060 (6 GB VRAM) 风险**：
  - `BiRefNet HR @2048`：**高危**，须降级 `1024px`（与 2048 蒙版一致度 99.8%，显存与耗时 1/4）或选用 `BiRefNet lite`。
  - `LaMa` 局部 crop（≤1024px）：**低危**。
  - `MediaPipe Face / Selfie`（CPU）：**零显存风险**。
  - `FLUX.2 Klein 4B`（5.1–9.3 GB+ VRAM）：**必 OOM，严禁默认启用**。
- **延迟参考（推算，待 M1/M2 实测校准）**：经典像素工具 24 MP 预览约 20–250 ms、全图导出约 2–4 s；BiRefNet @1024 GPU 0.3–2.5 s / CPU 6–10 s；LaMa 局部 GPU 0.1–0.5 s / CPU 1–3 s。
