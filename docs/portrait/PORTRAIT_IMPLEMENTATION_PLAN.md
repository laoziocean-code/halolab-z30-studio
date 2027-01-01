# HaloLab Portrait Darkroom — 分阶段实施计划与任务 DAG

> 文档版本：V1.0  
> 角色约束：**H**（规划/审查/验收） · **ORCA**（任务协调/门禁/跟踪） · **deepSeek**（**唯一主要代码执行方**，禁止多 Agent 并行改同一文件） · **独立审计 Agent**（只读审查与测试验证）  
> 前置红线：未经 **M0 合规决策门**确认，不得复制任何第三方 AGPL 源码、不得修改 `LICENSE`、不得推送远端或发布 Release。

---

## 一、里程碑总览

```mermaid
flowchart LR
    M0["M0: 审计与合规决策门\n(已完成审计, 待拍板)"]
    M1["M1: 集成骨架与 Mock 引擎\n(UI/RPC/Sidecar/Undo/隔离)"]
    M2["M2: 基础人像精修\n(Tone/Skin/Eyes/Mouth/画笔)"]
    M3["M3: 专业人像精修\n(部位分割/Backdrop/D&B/批量)"]
    M4["M4: 完整交付与发布\n(LaMa/衣物/离线包/回归/打包)"]

    M0 --> M1 --> M2 --> M3 --> M4
```

---

## 二、M0 决策门（当前状态：审计完成，等待确认）

| 决策项 | 选项 | 推荐 | 影响范围 |
| --- | --- | --- | --- |
| **D1. 许可合规方案** | A（AGPL）/ B（额外授权）/ **C（洁净室独立实现）** | **C** | 决定全部引擎与算法代码来源 |
| **D2. 引擎运行时选型** | Python PyTorch 侧车 / Rust FFI / **独立原生进程（Rust + ORT DirectML/CPU）** | **独立原生进程** | C 盘体积、DLL 隔离、Android 安全 |
| **D3. 既有 `rawler` LGPL-2.1 声明** | 补齐声明文档 / 暂缓 | **M1 同步补齐** | `THIRD_PARTY_NOTICES.md`、`docs/license-audit.md` |
| **D4. 模型存储默认策略** | 强制 C 盘 / **检测 C 盘 < 15GB 时引导 D/E 盘 + 支持离线包导入** | **引导 D/E 盘 + 离线包** | 保护仅剩 23.9 GB 的 C 盘 |
| **D5. 交接 deepSeek 方式** | 因当前会话未直连外部 `deepSeek` CLI，请在决策确认后指示是由当前会话直接切到 deepSeek 工作区交接，还是生成任务单交给 `DeepSeek Harness` 执行 | 待用户明确 | 严格守住“deepSeek 唯一代码执行方”规则 |

---

## 三、任务 DAG 与详细验收标准

### 阶段 M0：技术与许可证审计（当前阶段）
| ID | 任务 | 负责人 | 前置 | 状态 | 验收标准 |
| --- | --- | --- | --- | --- | --- |
| M0-1 | HaloLab Studio 架构只读审计 | 架构审计 Agent | — | ✅ 完成 | 输出结构、边界、5 问结论及行号证据 |
| M0-2 | RapidOne / RapidRetouch 源码只读审计 | 引擎审计 Agent | — | ✅ 完成 | 核实外部模块边界、JSON Lines 协议真相与算法位置 |
| M0-3 | 许可证与模型权重合规审计 | 合规审计 Agent | — | ✅ 完成 | 识别 `AGPL-3.0-only`、`MoGe-2`、`clarity_unet_disp.bin` 与 `rawler` 缺口 |
| M0-4 | 功能证据矩阵与性能基线审计 | 性能审计 Agent | — | ✅ 完成 | 8 大模块矩阵 + RTX 2060 / 16GB / C 盘估算 |
| M0-5 | 产出 5 份规划文档并提交决策门 | H / ORCA | M0-1~4 | ✅ 完成 | 5 份 Markdown 落盘 `docs/portrait/` |
| M0-6 | **用户确认 D1–D5 决策门** | 用户 | M0-5 | ⏳ 待确认 | 明确许可方案、引擎形态与代码执行交接方式 |

### 阶段 M1：集成骨架与 Mock Engine（安全无侵权，可独立先行）
> 验收目标：Studio 新增「人像暗房」桌面页面，端到端打通二进制帧 RPC、Mock 渲染、Sidecar 持久化、100 步 Undo/Redo 与异常恢复；Android 构建零报错；现有模块零回归。

| ID | 任务 | 负责人 | 前置 | 验收标准 |
| --- | --- | --- | --- | --- |
| M1-1 | 补齐 `rawler 0.8.0`（LGPL-2.1-only）声明文档 | deepSeek | M0-6 (D3) | `THIRD_PARTY_NOTICES.md` 与 `docs/license-audit.md` 记录完整合规义务 |
| M1-2 | 抽离公共二进制帧协议 `app/lib/core/frame_rpc.dart` | deepSeek | M0-6 | 单元测试覆盖粘包/半包/超限保护；`spektra_host_client` 行为不变 |
| M1-3 | 新建 `engines/portrait/` 独立 Rust workspace + **Mock Engine** | deepSeek | M0-6 | 实现 `PORTRAIT_ENGINE_PROTOCOL.md` 全部 11 个核心接口、取消抢占、原子导出与 OOM/崩溃注入开关 |
| M1-4 | 新建 `PortraitEngineClient`（`Platform.isWindows` 守卫） | deepSeek | M1-2, M1-3 | 懒启动、串行/取消、stderr 环形缓冲、2s 超时强杀、自动重启恢复 |
| M1-5 | 新建 `PortraitDarkroomPage` + `StudioState` 送图队列 + 动态化 `main.dart` `_slotTop` | deepSeek | M1-4 | Linear/Raycast 暗灰风格；`pageIndex: 9`；移动端隐藏入口；Before/After + 100 步 Undo/Redo + `.portrait.json` 自动落盘 |
| M1-6 | 独立审查与双端构建回归测试 | 独立审查 Agent | M1-5 | `cargo test`、`flutter test`、`build_windows.ps1`、`build_android.ps1` 全绿；原有页面零回归 |

### 阶段 M2：基础人像精修（MVP 可用版）
> 验收目标：真实离线可用，完成单张人像从 Tone → 皮肤基础精修 → 眼部/口部 → 径向 Relight → 手工画笔 → 保 ICC/EXIF 的 JPEG/16-bit TIFF 导出。

| ID | 任务 | 负责人 | 前置 | 验收标准 |
| --- | --- | --- | --- | --- |
| M2-1 | 真实 ImageIO 与色彩/元数据管线（RAW 16-bit、EXIF Orientation 1–8、ICC、JPEG Q95/Q100 & 16-bit TIFF 导出） | deepSeek | M1-6 | `exiftool`/解析器断言 EXIF/GPS/ICC/300PPI 完整保留；防覆盖原图测试通过 |
| M2-2 | **Tone 模块**（EV、色温、色调、Contrast、Dehaze、肤色保护 Vibrance、PCHIP 仅亮度曲线 + 64-bin 直方图） | deepSeek | M2-1 | 肤色角漂移 ≈ 0；sRGB/AdobeRGB/P3 显示一致；2048px 预览 < 50 ms |
| M2-3 | 集成合规模型：MediaPipe Face Landmarker（478 点）+ 切片检测 + 线性光 `(r,g)` 色度皮肤模型 | deepSeek | M2-1 | 覆盖侧脸/戴帽/暗图/竖图回归图集，无假阳性误检，模型 SHA-256 校验通过 |
| M2-4 | **Skin 基础模块**（痘痘/瑕疵曲率修复、双尺度磨皮、引导滤波保边、肤色均匀、纹理/毛孔控制、油光） | deepSeek | M2-3 | FP32 缓存无漂移；默认档保留毛孔与痣、胡茬变化明显低于脸颊 |
| M2-5 | **Eyes 基础 + Mouth 全套 + 2D 径向 Relight + 手工局部画笔** | deepSeek | M2-3 | 黑眼圈/眼袋/眼白/血丝/细纹、牙齿去黄/唇部 4 项均生效且自然无发灰 |
| M2-6 | M2 独立画质审查与基准测试（RTX 2060 + CPU） | 独立审查 Agent | M2-2~5 | 形成首轮延迟/内存/显存实测表与样片对比问题清单 |

### 阶段 M3：专业人像精修与工作流
> 验收目标：加入人像部位分割、棚拍背景平滑与发丝保护、面部光影塑形、批量处理与预设。

| ID | 任务 | 负责人 | 前置 | 验收标准 |
| --- | --- | --- | --- | --- |
| M3-1 | 集成 **MediaPipe Selfie Multiclass 256**（面/颈/身体/头发/衣物 6 类） | deepSeek | M2-6 | 面/颈/身体独立调参生效；帽子/发丝不误修 |
| M3-2 | 集成 **BiRefNet lite**（ONNX DirectML/CPU，`VRAM < 8GB` 固定 ≤1024px） | deepSeek | M3-1 | RTX 2060 无 OOM；自动降级 CPU 提示清晰；Matting 边缘无光晕 |
| M3-3 | **Backdrop 背景修饰**（IRLS 光照拟合、亮度均匀/增减、256px 块匹配颗粒） | deepSeek | M3-2 | 深/浅背景发丝过渡带无明显色溢或黑边 |
| M3-4 | **Dodge & Burn 塑形 + 虹膜/眼神光/睫毛进阶 + 细纹分区** | deepSeek | M3-1 | 顺光/逆光分层自然，保留 limbal ring |
| M3-5 | **批量处理、预设库、参数复制/粘贴** | deepSeek | M3-1 | 多图后台队列导出（16GB RAM 限并发 ≤2），支持中断取消 |
| M3-6 | M3 独立审查与并发压测 | 独立审查 Agent | M3-2~5 | 24 MP 多图批量导出内存不超 12 GB，零崩溃 |

### 阶段 M4：完整交付、离线包与发布准备
> 验收目标：补齐局部消除、衣物褶皱、模型管理/离线包与安装包整合，完成全量回归。

| ID | 任务 | 负责人 | 前置 | 验收标准 |
| --- | --- | --- | --- | --- |
| M4-1 | 集成 **LaMa ONNX** 局部污点/物体消除（严格限制 crop ≤1024px + Places2 CC BY 4.0 署名） | deepSeek | M3-6 | 未涂抹区域 **max abs diff = 0**；RTX 2060 低显存安全 |
| M4-2 | **Clothes 服装修饰**（轻微褶皱阴影柔化 + 条纹/格纹方向保护 + 局部明暗） | deepSeek | M3-6 | 条纹/格纹不被糊平 |
| M4-3 | 模型管理 UI + 离线 `.zip` 模型包导入 + C 盘低空间引导 | deepSeek | M4-1 | 断网全功能离线可用（预置模型）且默认可存 D/E 盘 |
| M4-4 | 性能优化 + `scripts/build_windows.ps1` 完整便携包整合 | deepSeek | M4-1~3 | 输出可运行 Windows 便携包，验证无外部环境依赖 |
| M4-5 | 全量回归测试 + 画质黄金样片验收 + 交付报告 | 独立审查 Agent / H | M4-4 | 覆盖既有全部 Studio 功能 + GPU/CPU 双模式实测报告（未通过项如实披露） |

---

## 四、核心风险与缓解清单

| 风险 | 等级 | 缓解措施 |
| --- | --- | --- |
| **AGPL 传染风险** | 极高 | 强制 M0-6 决策门，推荐方案 C 洁净室实现，独立审查 agent 核查无复制痕迹 |
| **非商用模型误混入（MoGe-2 / DA-V2 Large / InsightFace）** | 高 | 模型注册表硬编码 `license` + `sha256` 白名单，CI 校验 |
| **C 盘仅剩 23.9 GB 爆盘** | 高 | 放弃 PyTorch 侧车；模型目录支持自定义并默认提示 D/E 盘；构建缓存可指向 D 盘 |
| **RTX 2060 6 GB 显存 OOM** | 高 | DXGI 可用显存探测 + BiRefNet ≤1024px + 512px tile + 自动降级 CPU 重试 |
| **FP16 缓存导致画质漂移** | 中 | 强制 FP32 阶段缓存；单测验证滑块拖动顺序无关性（diff < 1/255） |
| **JPEG/TIFF 导出丢失 ICC/EXIF** | 中 | 单元测试强制校验所有关键 EXIF/GPS/ICC/Orientation 标签 |
| **Android 编译被污染** | 中 | `engines/portrait/` 与 `rust/` 物理分离；`build_android.ps1` 零修改且每阶段必跑验证 |
| **原图被覆盖或进程崩溃丢编辑** | 高 | 硬拦截 `dst == src`；`.tmp` 原子重命名；`.portrait.json` 实时落盘 |
| **既有 `rawler 0.8.0` LGPL-2.1 声明缺失** | 中 | 纳入 M1-1 一并修复 |
| **外部 `RapidRetouch-module` 源码未检出** | 低 | 仅影响对 RapidOne README 宣称项的参考对比；若走方案 C 则完全不受影响 |
