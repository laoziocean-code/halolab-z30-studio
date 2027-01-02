# M1 阶段实施交接单（H → deepSeek）

> 签发方：**H（总规划师 / 监工与验收）**  
> 执行方：**deepSeek（唯一主要代码执行方）**  
> 工作区：`C:\Users\laoziocean\orca\workspaces\orca\halolab-z30-studio`  
> 目标分支：`laoziocean-code/orca`（**严禁**切换或改动 `main` 分支）  
> 合规基线：**方案 C（洁净室独立实现，维持 MIT）** — 严禁复制/直译 `RapidOne` / `RapidRetouch` 任何代码

---

## 一、环境与构建前置（已实测可用）

```powershell
# Rust 工具链（必须在同一 shell 会话内设置）
$env:RUSTUP_HOME = 'D:\devtools\rustup'
$env:CARGO_HOME  = 'D:\devtools\cargo'
$env:Path = "D:\devtools\cargo\bin;D:\devtools\flutter\bin;$env:Path"
# 已验证版本：rustc 1.100.1 / cargo 1.100.1 / Flutter 3.50.4 / Dart 3.14.4
# 硬件红线：C 盘仅剩 23.9 GB（CARGO_TARGET_DIR 可指向 D:\devtools\target_portrait 如需省空间）
```

---

## 二、严禁触碰的文件与红线

- **禁止修改**：`LICENSE`、`rust/Cargo.toml`、`rust/crates/z30_raw_cull/`、`scripts/build_android.ps1`、`app/android/`、`packages/z30_ptpip/`、`packages/z30_sd_card/`。
- **禁止修改**：`connect_page.dart`、`transfer_page.dart`、`color_studio_page.dart`、`pose_studio_page.dart`、`shutter_studio_page.dart`、`firmware_page.dart` 的核心逻辑。
- **禁止新增**：任何跨平台 Pub 插件或将桌面模型打入 `app/pubspec.yaml` 的 `assets:`。
- **禁止推送**远端仓库或发布 Release。

---

## 三、M1 任务清单（按序执行，逐项自测）

### M1-1：补齐既有 `rawler 0.8.0`（LGPL-2.1-only）合规声明
- 修改 `THIRD_PARTY_NOTICES.md`：新增 `rawler`（`LGPL-2.1-only`）条目，说明源码仓库、动态/可重链接义务及对应源码获取途径。
- 修改 `docs/license-audit.md`：在审计表追加 `crispin81/RapidOne`（`AGPL-3.0-only`）、`crispin81/RapidRetouch`（`AGPL-3.0-only`）、`microsoft/MoGe`（`CC BY-NC-SA 4.0` 禁用）、`rawler 0.8.0`（`LGPL-2.1-only`）。

### M1-2：抽离公共二进制帧协议 `app/lib/core/frame_rpc.dart`
- 从 `app/lib/core/spektra_host_client.dart` 抽离通用编解码器：
  - `FrameRpcDecoded`（`header: Map<String, dynamic>`, `payload: Uint8List`）
  - `FrameRpcDecoder`（沿用 `[u32 LE headerLen][u32 LE payloadLen][UTF-8 JSON][raw bytes]`；上限 `_maxHeaderBytes = 16 MiB` 或兼容 `32 MiB`、`_maxPayloadBytes = 128 MiB`）
  - `encodeFrameRpc(Map<String, dynamic> header, [Uint8List? payload])`
- 让 `spektra_host_client.dart` 复用 `frame_rpc.dart`，确保零行为回归。
- 新增 `app/test/frame_rpc_test.dart`：覆盖单帧、粘包、多段半包、超限 Header/Payload 拒绝、非法 JSON 报错。

### M1-3：创建独立 Rust Workspace `engines/portrait/` + Mock Engine
- 目录结构：
  ```text
  engines/portrait/
    Cargo.toml          # 独立 workspace，严禁并入 rust/Cargo.toml
    src/
      main.rs           # stdio 二进制帧主循环（日志全走 stderr）
      protocol.rs       # 帧编解码 + Envelope + ErrorCode（对齐 PORTRAIT_ENGINE_PROTOCOL.md）
      mock_engine.rs    # 11 个核心接口的真实行为 Mock 实现
  ```
- Mock Engine 必须真实实现：
  1. `initialize`（协商 `protocol: "1.0.0"`、`modelsDir`、`cacheDir`、`preferredDevice`）
  2. `getCapabilities`（返回模型占位清单、设备状态、支持格式）
  3. `importImage`（读取文件大小、SHA-256 指纹、尺寸校验，严禁修改原图）
  4. `createEditSession` / `applyAdjustment` / `updateMask`（内存状态 + revision 校验）
  5. `generatePreview`（返回合法 `RGBA8` binary payload，可按简单线性增益模拟曝光变化；支持新 `revision` 抢占旧任务返回 `SUPERSEDED`）
  6. `renderFullResolution`（返回占位高分尺寸或局部 tile）
  7. `exportImage`（**硬拦截** `dst == src` 返回 `OUTPUT_OVERWRITES_SOURCE`；写 `.tmp` 后原子重命名；推送 `progress` 事件）
  8. `cancelJob`（真实中断进行中的任务返回 `CANCELLED`）
  9. `shutdown`（平稳退出码 `0`）
  10. 测试注入：支持参数 `mockFault: "oom"`（触发 `GPU_OOM_FALLBACK` 事件与降级）和 `mockFault: "crash"`（异常退出码验证宿主零闪退）。
- 依赖保持极简（仅 `serde`、`serde_json`、`sha2` 或等价 MIT/Apache-2.0 crate），严禁引入任何 GPL/AGPL crate。
- 编写 `cargo test` 覆盖帧编解码、防覆盖、取消抢占、OOM/错误码。

### M1-4：新建 `app/lib/core/portrait_engine_client.dart`
- 全部进程启动/探测逻辑用 `if (!Platform.isWindows)` 守卫（Android AOT 零报错）。
- 按 `PORTRAIT_ENGINE_PROTOCOL.md` 实现 11 个核心方法的强类型 Dart 封装：
  - 懒启动；`Process.start(..., runInShell: false)`；探测顺序：用户配置 → `<exeDir>\engines\portrait\halolab-portrait-engine.exe` → 开发构建产物路径。
  - `stderr` 保留最近 50 行环形缓冲。
  - 每个请求带 `requestId` 与独立超时；耗时任务带 `jobId` 与 `cancelJob`。
  - 监听 `stdout.onDone` / `exitCode`，立即 fail 所有 pending completer，防止 UI 挂死。
  - `shutdown()` 发送关闭指令后 `exitCode.timeout(2s)`，超时强杀 `kill()`。
  - 自动检测 `GPU_OOM_FALLBACK` 与崩溃事件并回调 UI 提示/支持一键重启恢复。
- 新增 `app/test/portrait_engine_client_test.dart`（可对 Mock Engine 做集成测试，或测试协议序列化/超时/取消逻辑）。

### M1-5：UI 骨架、`StudioState` 送图队列、Undo 栈与 `.portrait.json`
- 新增 `app/lib/features/portrait/`：
  - `portrait_models.dart`（编辑参数结构、模块开关 `disabled`、面板 `opacity`、比例坐标画笔、`.portrait.json` `schemaVersion: 1` 读写）
  - `portrait_history.dart`（100 步快照 Undo/Redo 栈，连续滑块拖动 800ms 自动合并）
  - `portrait_sidecar_store.dart`（存 `%APPDATA%\HaloLabZ30Studio\portrait_cache\<sha1>.portrait.json`，原子写 `.tmp` + rename）
- 新增 `app/lib/features/portrait_darkroom_page.dart`：
  - 严格沿用 `HaloColors` / `LiquidGlassPanel` / `GlassButton` / `GlassCapsule` / `HaloPageHeader`（Linear/Raycast 暗灰风格）。
  - 三栏布局：左侧胶片条、中央画布（Before/After 对比、预览缩放、状态/降级提示）、右侧模块面板（Tone/Skin/Eyes/Mouth/Backdrop/D&B/Clothes 占位控件、单项开关、Undo/Redo、导出与引擎重启按钮）。
- 修改 `app/lib/core/studio_state.dart`：仿 `sendPhotosToFilmDevelop` 新增 `sendPhotosToPortraitDarkroom(List<String>)` / `consumePendingPortraitDarkroomPaths()`（不改动原有字段语义）。
- 修改 `app/lib/main.dart`：
  - `pages` 末尾追加 `PortraitDarkroomPage`（`pageIndex: 9`）。
  - `_navItems`「工作台」组紧随「胶片冲印」追加「人像暗房」（`pageIndex: 9`）。
  - **动态化 `_slotTop(int index)`**（L190-193）和「工坊」分隔标题 `Positioned`（L667-677），消除硬编码 `index < 4` 与 `_slotTop(3)`。
  - **不加入** `_mobileTabToPage`（移动端完全隐藏）。

### M1-6：构建脚本（仅 Windows）与自检
- `scripts/build_windows.ps1`：按需追加编译 `engines/portrait/` 并拷贝 `halolab-portrait-engine.exe` 至 `dist\HaloLabZ30Studio\engines\portrait\`（保留既有全部步骤不变）。
- **必须跑通并如实贴出结果**：
  1. `cargo test`（`engines/portrait/`）
  2. `flutter test`（`app/`）
  3. `flutter analyze`（至少无新增 error/warning）
  4. `scripts/build_windows.ps1`（完整便携包）
  5. `scripts/build_android.ps1`（验证 Android arm64 零污染）
  6. `git status` + `git diff --stat`

---

## 四、H 验收标准（交回后由独立审查 Agent 核验）

1. 无任何 AGPL/GPL 源码复制或依赖混入；`rawler` LGPL-2.1 声明已补齐。
2. Mock Engine 端到端跑通：打开照片 → 调整曝光预览更新 → 连续拖动取消抢占 → Undo/Redo → 崩溃/重启自动恢复 `.portrait.json` → 防覆盖原图拦截 → 原子导出成功。
3. 原有 9 个页面、相机连接、暗房筛图、胶片冲印与 Android APK 编译全部无回归。
4. 如实报告所有测试通过/失败结果，严禁虚报。
