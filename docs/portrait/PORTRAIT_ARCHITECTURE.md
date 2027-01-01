# HaloLab Portrait Darkroom — 总体技术架构设计

> 文档版本：V1.0（M0/M1 架构蓝本）  
> 适用目标：HaloLab Z30 Studio Windows 桌面端（严守 Android arm64 零污染）  
> 许可前提：基于**方案 C（洁净室独立实现，MIT）**设计

---

## 一、总体架构图

```mermaid
flowchart TB
    subgraph UI["Flutter 桌面端 (MIT · app/lib/)"]
        P1["CullPage / TransferPage / FilmDevelopPage"]
        P2["PortraitDarkroomPage (pageIndex: 9)"]
        ST["StudioState (sendPhotosToPortraitDarkroom)"]
        HIST["PortraitHistoryStack (100 步 Undo/Redo)"]
        CLI["PortraitEngineClient (Platform.isWindows 守卫)"]
        P1 -->|"送图队列"| ST
        ST --> P2
        P2 --> HIST
        P2 --> CLI
    end

    subgraph CORE["既有 Rust Core FFI (零变更边界)"]
        Z30["z30_core_api.dll / libz30_core_api.so\n(z30_raw_cull: NEF预览/EXIF/MD5/直方图)"]
        EYE["z30_onnx_eye.dll + ORT 1.32.0 CPU\n(暗房筛图专用, 零冲突隔离)"]
    end

    subgraph ENG["独立原生子进程 (Windows 专属 · engines/portrait/)"]
        EXE["halolab-portrait-engine.exe\n(Rust + classic DSP + ort DirectML/CPU)"]
        PIPE["非破坏性 FP32 阶段缓存管线\n(Tone -> Skin -> Eyes -> Mouth -> D&B -> Backdrop -> Clothes)"]
        IO["ImageIO & Metadata\n(16-bit TIFF + JPEG + ICC + EXIF/XMP)"]
        ORT["独立 ORT 运行时\n(DirectML 优先 / OOM 自动降级 CPU)"]
        EXE --> PIPE
        PIPE --> ORT
        PIPE --> IO
    end

    subgraph DISK["本地持久化与模型仓库"]
        SC["%APPDATA%\\HaloLabZ30Studio\\portrait_cache\\\n<sha1>.portrait.json (sidecar) + presets/"]
        MDL["用户可配置模型目录 (引导 D/E 盘)\nFaceLandmarker / SelfieMulticlass / BiRefNet-lite / LaMa"]
        SRC["原片目录 (严格只读)"]
        OUT["导出子目录 (.tmp 原子重命名, 禁覆盖原片)"]
    end

    CLI <-->|"stdin/stdout 二进制帧 RPC\n(u32 hdrLen + u32 payLen + JSON + raw bytes)"| EXE
    P2 -.->|"快速预览/EXIF/Hash"| Z30
    P2 <-->|"参数与画笔持久化"| SC
    EXE -->|"只读"| SRC
    EXE -->|"按需加载 + SHA-256 校验"| MDL
    IO -->|"原子写入"| OUT
```

---

## 二、为什么选择「独立原生进程（Rust + ORT）」而非 Python 或 FFI

| 对比维度 | Python + PyTorch 侧车（RapidRetouch 式） | 直接合入 `z30_core_api`（Rust FFI） | **独立原生进程 `halolab-portrait-engine.exe`（推荐）** |
| --- | --- | --- | --- |
| **C 盘 / 安装包体积** | ❌ ~6.9 GB（严重威胁仅剩 23.9 GB 的 C 盘） | ✅ 百 MB 级 | ✅ **百 MB 级**（重模型按需放 D/E 盘） |
| **Android 编译隔离** | ✅ 隔离 | ❌ 破坏 `z30_raw_cull` 零 C 依赖与 arm64 构建 | ✅ **完全隔离**（仅 `build_windows.ps1` 打包） |
| **ORT DLL / DirectML 冲突** | 🟡 双栈冗余 | ❌ 极易与 `z30_onnx_eye.dll` 冲突 | ✅ **独立子目录彻底隔离** |
| **崩溃 / GPU OOM 隔离** | ✅ 隔离 | ❌ 拖垮整个 HaloLab Studio | ✅ **主 UI 稳如磐石，可自动降级重启** |
| **关闭后显存/内存释放** | ✅ 退出即释放 | ❌ 进程常驻难彻底归还 | ✅ **离开/关闭即彻底释放** |
| **协议复用** | ❌ 需新写 JSON Lines + Base64 | 需新写大量 C ABI 绑定 | ✅ **直接复用 `spektra_host_client` 二进制帧协议** |

---

## 三、UI 与设计系统集成规范

- **视觉语言**：严格遵循 HaloLab 既有 Linear / Raycast 精密中性暗灰规范（`#0F1012` 画布、`#141518` 侧边栏、`#17181C` 哑光卡片、`#23252B` 1px 细边框、蓝绿/用户强调色点缀），复用 `HaloColors`、`LiquidGlassPanel`、`GlassButton`、`GlassCapsule`、`HaloPageHeader`，绝不照搬第三方软件界面。
- **导航接入**：
  - `app/lib/main.dart` 的 `pages` 末尾追加 `PortraitDarkroomPage`（`pageIndex: 9`）。
  - 桌面端 `_navItems`「工作台」组紧随「胶片冲印」新增「人像暗房」入口。
  - **必须重构 `_slotTop` 与分隔线定位**：从硬编码 `index < 4` / `_slotTop(3)` 改为按分组动态计算。
  - **不加入 `_mobileTabToPage`**，移动端不渲染桌面人像入口。
- **跨页联动**：`StudioState` 新增 `sendPhotosToPortraitDarkroom(List<String> paths)` 与 `consumePendingPortraitDarkroomPaths()`，在「暗房筛图」「传图归档」「胶片冲印」右键/工具栏按需增加入口按钮，零侵入原有业务逻辑。
- **页面布局（三栏暗房）**：
  - 左侧可折叠胶片条（多图队列、评级/已修徽章、批量选择）。
  - 中央画布（2048px 实时预览、100% 局部缩放平移、Before/After 分割对比/按住看原图、画笔叠加层、直方图浮窗）。
  - 右侧参数检查器（预设条、撤销/重做、按模块分组的折叠面板：Tone / Skin / Eyes / Mouth / Backdrop / D&B & Relight / Clothes，每项带小眼睛开关、每面板带整体 Opacity 滑块与局部对比按钮）。

---

## 四、核心引擎内部管线设计

### 4.1 阶段式 FP32 缓存管线（严禁中间缓存用 FP16）
依据审计实测，FP16 缓存会在痘痘/边缘等阈值判定工具上产生高达 `±4.5/255` 的历史漂移，因此阶段缓存统一使用 **FP32 RGB 线性光**：

1. **Decode & Orientation**：RAW（`.NEF`）走 16-bit 线性解码（保留相机白平衡，禁止自动提亮）；JPEG/TIFF 正确应用 EXIF Orientation 并经 LittleCMS/色域矩阵转至工作线性空间。
2. **Analysis（按需懒计算 & 缓存）**：
   - 人脸检测与 478 关键点（全图 + 重叠切片找小脸 + 逐脸精定位 + 暗图 gamma 重试）。
   - 人体部位 6 类分割（`background / hair / body_skin / face_skin / clothes / others`）。
   - 基于脸颊/额头采样的线性光 `(r,g)` 色度 Mahalanobis 皮肤精确模型（排除痣、胡茬、高光过曝、眼唇、帽檐）。
   - 主体/发丝软 alpha 蒙版（BiRefNet lite，`VRAM < 8GB` 固定 ≤1024px）。
3. **Classic DSP Stages（可独立开关 + 阶段 LRU 缓存）**：
   - `Stage 1: Tone`（线性 EV、白平衡色温/色调、Contrast、自适应暗雾 Dehaze、肤色保护 Vibrance、PCHIP 单调样条仅亮度曲线）
   - `Stage 2: Heal / Patch / LaMa`（仅对用户笔刷 bbox 局部裁剪 ≤1024px 推理，**未涂抹区域 max diff = 0**）
   - `Stage 3: Skin`（曲率痘痘检测与修复、引导滤波保边双尺度磨皮、线性色度均衡、毛孔/纹理控制、油光抑制、Hessian 细纹）
   - `Stage 4: Eyes & Mouth`（黑眼圈、眼袋频域 D&B、眼白邻近肤色参考提亮、血丝、虹膜/眼神光/睫毛、牙齿去黄、唇色/饱和度/唇纹）
   - `Stage 5: Dodge & Burn / Relight`（脸宽尺度光影塑形、高光/阴影衰减、2D 椭圆径向重打光）
   - `Stage 6: Backdrop`（Tukey biweight IRLS 光照拟合、4 阶非对称最小二乘亮度均匀、Matting 方程保发丝 + 确定性块噪声颗粒回填）
   - `Stage 7: Clothes`（仅阴影褶皱柔化 + 条纹/格纹方向一致性保护）
4. **Render / View 分离**：
   - 编辑预览固定长边 `2048px`，返回 RGBA8 内存帧直接渲染为 `ui.Image`（零磁盘 I/O）。
   - 放大查看走 `renderRegion`（仅渲染视口外扩 25% 缓冲 + 人脸包围盒裁剪，LRU 保留 2 块 tile）。
   - 全分辨率导出走全图管线（或必要时分块），不降画质。

### 4.2 非破坏性持久化与撤销/重做
- **参数 Sidecar（`.portrait.json`）**：默认写入 `%APPDATA%\HaloLabZ30Studio\portrait_cache\<sha1(path+size+mtime)>.portrait.json`，包含版本、`engineVersion`、`sourceFingerprint`、全模块滑块值、单项开关 `disabled[]`、面板透明度、比例坐标画笔/蒙版笔画（确保预览与全图坐标一致）。**引擎崩溃重启后自动恢复**。
- **全局 Undo/Redo 栈**：在 Flutter 端实现类似 100 步快照栈（滑块连续拖动 800ms 合并为一步），覆盖滑块、开关、预设、粘贴、画笔与局部蒙版。
- **预设系统**：独立 JSON 存 `%APPDATA%\HaloLabZ30Studio\portrait_presets\`（不含画笔与裁剪）。

### 4.3 GPU / CPU 回退与内存保护
- **模型推理设备策略**：`DirectML`（探测有效 adapter）→ OOM/异常自动释放缓存并重试一次 → 仍失败则永久降级 `CPU`（向 UI 上报 `deviceFallback` 事件）。
- **显存保护（RTX 2060 6GB）**：
  - 启动/推理前通过 DXGI `IDXGIAdapter3::QueryVideoMemoryInfo` 检查可用显存。
  - `VRAM < 8GB` 时 BiRefNet 强制 `1024px`，像素级网络采用 `512px tile + 64px overlap`。
  - 严禁加载 4B+ 生成式大模型到默认流程。
- **内存预算（15.9 GB RAM）**：
  - 阶段缓存 ≤ 4% RAM（~650 MB）、人脸裁剪缓存 ≤ 6% RAM（~970 MB）、背景缓存 ≤ 8% RAM（~1.3 GB）、8-bit 蒙版 ≤ 3% RAM（~490 MB）、zoom tile 保留 2 块。
  - 导出并发数按 `floor(availableRam / 1.4GB)` 限流（16 GB 机器上限 2 并发）。
  - 可用内存低于 `max(8%, 1GB)` 时主动清空非活跃 LRU 缓存。

### 4.4 模型管理与离线支持
- **目录优先级**：用户自定义目录 → 环境变量 `HALOLAB_PORTRAIT_MODELS` → `<exe_dir>\engines\portrait\models\` → 默认推荐数据盘（**若检测到 C 盘可用 < 15 GB，首次引导默认建议选择 D/E 盘**）。
- **校验与离线**：支持断点续传下载 + SHA-256 校验 + **「导入离线模型包（.zip）」**入口；无网状态下经典 Tone/局部基础工具不受阻塞，仅提示缺失的 AI 模型功能不可用。

### 4.5 色彩与元数据导出契约
- **16-bit TIFF**：经典小端 TIFF（支持 deflate/无压缩），内嵌 **sRGB ICC v2 profile**（或保留原图 ICC）、300 PPI、完整复制 EXIF / GPS / XMP（修正 Orientation 避免二次旋转）。
- **JPEG**：Q95（可选项 Q100 4:4:4），**必须内嵌 ICC 与完整 EXIF**（修复 RapidOne 导出 JPEG 丢 ICC/EXIF 的问题）。
- **安全写盘**：强制校验 `norm(dst) != norm(src)`，一律先写 `.tmp` 再原子 `rename`，写完验证原图未修改。

---

## 五、目录规划与改动边界

| 路径 | 动作 | 负责方 | 平台影响 |
| --- | --- | --- | --- |
| `app/lib/features/portrait_darkroom_page.dart` | 新增 | deepSeek | 仅桌面渲染 |
| `app/lib/features/portrait/`（控制器、Undo 栈、面板组件、Sidecar 模型） | 新增 | deepSeek | 纯 Dart，双端可编译 |
| `app/lib/core/portrait_engine_client.dart` | 新增 | deepSeek | `Platform.isWindows` 守卫 |
| `app/lib/core/frame_rpc.dart` | 抽离公共二进制帧编解码（供 `spektra` 与 `portrait` 共用） | deepSeek | 纯 Dart |
| `app/lib/core/studio_state.dart` | 轻量追加送图队列方法 | deepSeek | 无破坏 |
| `app/lib/main.dart` | 追加 `pageIndex: 9` + 动态化 `_slotTop` | deepSeek | 移动端不挂入口 |
| `engines/portrait/` | 新建独立 Rust workspace（与 `rust/` 解耦） | deepSeek | 仅 Windows 构建 |
| `scripts/build_windows.ps1` | 追加编译/拷贝 `engines/portrait/` | deepSeek | 仅 Windows |
| `scripts/build_android.ps1` / `app/android/` / `rust/Cargo.toml` | **禁止修改** | — | 零影响 |
| `packages/z30_ptpip/` / `z30_sd_card/` / 相机固件仓 | **禁止修改** | — | 零影响 |
