# HaloLab Portrait Darkroom — 引擎通信协议规范（V1.0）

> 协议名称：`halolab-portrait-rpc`  
> 协议版本：`1.0.0`  
> 传输载体：Windows 独立子进程 `stdin` / `stdout` 二进制帧（复用 HaloLab `SpektraFrameDecoder` 已验证设计）  
> 核心原则：**大尺寸照片与全分辨率导出严禁通过 JSON/Base64 传像素；预览与蒙版优先二进制 payload 直返；所有请求带 `requestId`，耗时任务带 `jobId` 与进度/取消支持。**

---

## 一、帧格式（Wire Framing）

```text
+-------------------+--------------------+---------------------------+-------------------------+
| header_len (u32)  | payload_len (u32)  | header (UTF-8 JSON bytes) | payload (raw bytes)     |
| Little-Endian 4B  | Little-Endian 4B   | length = header_len       | length = payload_len    |
+-------------------+--------------------+---------------------------+-------------------------+
```

- **上限保护**：`header_len <= 16 MiB`、`payload_len <= 128 MiB`（超限立即断帧报错防 OOM）。
- **日志隔离**：`stdout` **只允许输出协议帧**；引擎所有日志、Panic、第三方库输出一律走 `stderr`（宿主保留最近 50 行环形缓冲用于错误诊断）。
- **字符集**：Header 固定 UTF-8 编码无 BOM JSON。
- **图像 payload 格式**：预览/缩略图/局部缩放图直接传连续 **`RGBA8`（非预乘，sRGB）** 字节流，长度严格等于 `width * height * 4`（Flutter 可直接 `ui.decodeImageFromPixels` 零解码上屏）；蒙版叠加图传 `R8` 单通道字节流（`width * height`）。

---

## 二、通用消息信封（Envelope）

### 2.1 请求（Host → Engine）
```json
{
  "protocol": "1.0.0",
  "type": "request",
  "requestId": "req-00042",
  "jobId": "job-export-001",
  "method": "generatePreview",
  "params": {}
}
```

### 2.2 响应（Engine → Host）
```json
{
  "protocol": "1.0.0",
  "type": "response",
  "requestId": "req-00042",
  "ok": true,
  "result": {},
  "error": null
}
```
失败时 `ok: false` 且 `error` 为：
```json
{
  "code": "GPU_OOM_FALLBACK",
  "message": "DirectML allocation failed; retrying on CPU.",
  "retryable": true,
  "detail": {}
}
```

### 2.3 异步事件（Engine → Host，无 `requestId` 或关联 `jobId`）
```json
{
  "protocol": "1.0.0",
  "type": "event",
  "event": "progress",
  "jobId": "job-export-001",
  "data": {
    "stage": "skin_smooth",
    "fraction": 0.45,
    "message": "正在处理皮肤纹理…"
  }
}
```
事件类型：`ready`、`progress`、`status`、`deviceChanged`、`modelStatus`、`warning`、`jobFinished`。

---

## 三、标准方法清单（11 个核心接口 + 辅助接口）

| 方法名 | 类别 | 超时建议 | 说明与关键参数 / 返回值 |
| --- | --- | --- | --- |
| **`initialize`** | 生命周期 | 30 s | 握手协商协议版本、配置 `modelsDir` / `cacheDir` / `preferredDevice`（`auto`/`gpu`/`cpu`）/ `ramBudgetMb` / `vramLimitMb`。返回 `engineVersion`、实际后端 `activeDevice`、协议兼容状态。 |
| **`getCapabilities`** | 探测 | 10 s | 返回已就绪/缺失的 AI 模型清单、版本、SHA-256、许可证摘要、支持的格式（JPEG/TIFF/NEF）、最大推荐显存分辨率（如 `birefnetMaxEdge: 1024`）、支持的模块开关列表。 |
| **`importImage`** | 素材 | 60 s | 参数：`path`（只读本地路径）、`generateThumbnail`（可选）。解析尺寸、EXIF Orientation、色彩空间、ICC 概况、原始 SHA-256 指纹与是否 RAW；**绝不修改原图**。 |
| **`createEditSession`** | 会话 | 30 s | 参数：`sessionId`、`sourcePath`、`initialState`（从 `.portrait.json` 恢复的参数与画笔，允许为空）。支持按 `sessionId` 独立管理多图会话（LRU 释放非活跃像素缓存）。 |
| **`applyAdjustment`** | 编辑 | 30 s | 参数：`sessionId`、`revision`、`params`（完整或增量 patch，含 Tone/Skin/Eyes/Mouth/Backdrop/DodgeBurn/Relight/Clothes 及 `disabled[]`/`opacity`）。仅更新状态并标记脏阶段，不立即强制全图渲染。 |
| **`updateMask`** | 画笔/蒙版 | 30 s | 参数：`sessionId`、`target`（`subject`/`face`/`neck`/`body`/`clothes`/`dodgeBurn`/`heal`/`patch`）、`op`（`addStroke`/`undo`/`clear`/`replace`）、比例坐标 `[0,1]` 笔画（含 `radius`/`hardness`/`opacity`/`mode`）。 |
| **`applyRepair`**（M3b） | 局部修复 | 300 s | 非破坏修复图层：`tool`（`remove`/`patch`）、`op`（`apply`/`undo`/`clear`/`replace`）、`strokes`、`dx`/`dy`、`layers`、`includeRgba`。`remove` 仅提取局部 ROI 缩放至 512×512 送懒加载 LaMa（Apache-2.0，`lama_fp32.onnx`；ORT DML 1.24.4 在 `MatMul_5` 报 `0x80070057`，故默认直接创建 CPU 会话并返回 `usedDevice: "cpu"`，`HALOLAB_PORTRAIT_FORCE_LAMA_DML=1` 可强制探测 DirectML，DML 内核/OOM 失败仍自动回退 CPU 并复用 CPU 会话；YuNet/Selfie/BiRefNet 等其余模型默认仍走 DirectML），`patch` 零模型源偏移高频纹理克隆+目标低频泊松场融合+宽 smoothstep 羽化；修复足迹外 `outsideMaskMaxAbsDiff == 0`，不改写原图，图层持久化于 sidecar 顶层 `repairLayers`。`generatePreview.includeRepairs`（默认 true）控制是否叠加修复图层。 |
| **`generatePreview`** | 预览 | 120 s | 参数：`sessionId`、`revision`、`maxEdge`（默认 `2048`）、可选 `region`（归一化视口 `{x,y,w,h}` 与 `scale` 用于 100% 局部细节渲染）、`includeMaskOverlay`（可选）。通过 **binary payload** 直返 `RGBA8` 帧及 `width`/`height`/`colorSpace`/`stageTimingsMs`。支持新 revision 抢占取消旧预览（返回 `SUPERSEDED`）。 |
| **`renderFullResolution`** | 全分辨率 | 300 s | 参数：`sessionId`、`jobId`、`region`（可选裁剪框，用于 1:1 细节检查或校验）、`outputFormat`（`tempTiff`/`rgbaTile`）。返回临时文件路径或局部 tile payload。 |
| **`exportImage`** | 导出 | 600 s | 参数：`sessionId`、`jobId`、`outputPath`（**禁等于源路径**）、`format`（`jpeg`/`tiff16`）、`quality`（JPEG 1–100）、`subsampling`（`444`/`420`）、`tiffCompression`（`none`/`deflate`）、`colorSpace`（`srgb`/`keep`）、`preserveExif`（默认 `true`）、`preserveIcc`（默认 `true`）。内部写 `.tmp` 后原子重命名。 |
| **`cancelJob`** | 控制 | 5 s | 参数：`jobId` 或 `requestId`。向正在执行的分析/预览/导出任务投递协作取消令牌，立即中断并清理临时文件。 |
| **`shutdown`** | 生命周期 | 5 s | 释放所有 ONNX Session、GPU 显存与临时文件，平稳退出（进程退出码 `0`）。宿主等待 2 s 未退出则强制 `kill()`。 |

### 辅助接口（M2–M4 按需启用）
- `detectFaces`：返回检测到的人脸框与关键点摘要（归一化坐标），供 UI 绘制选人框与自动定位 Relight。
- `getHistogram`：返回预览/原图 64-bin 或 256-bin 亮度/RGB 直方图。
- `closeSession`：主动释放指定 `sessionId` 的像素与人脸窗口缓存。
- `downloadModel` / `verifyModels` / `importModelPack`：离线包校验与模型按需下载进度推送。

---

## 四、关键交互时序示例（拖动滑块与取消抢占）

```mermaid
sequenceDiagram
    participant UI as Flutter UI
    participant C as PortraitEngineClient
    participant E as halolab-portrait-engine.exe

    UI->>C: 拖动磨皮滑块 (rev=12)
    C->>E: applyAdjustment(rev=12) + generatePreview(rev=12, 2048px)
    UI->>C: 快速继续拖动 (rev=13)
    C->>E: cancelJob(rev=12) / applyAdjustment(rev=13) + generatePreview(rev=13)
    E-->>C: response(rev=12, ok=false, code=SUPERSEDED)
    E-->>C: event(progress, rev=13, 0.5)
    E-->>C: response(rev=13, ok=true) + payload(RGBA8 2048x1365)
    C->>UI: ui.decodeImageFromPixels() 上屏
```

---

## 五、标准错误码表

| 错误码 | 含义 | 可重试 | 宿主处理策略 |
| --- | --- | --- | --- |
| `PROTOCOL_MISMATCH` | 协议主版本不兼容 | 否 | 提示引擎版本过旧，禁用操作并引导升级 |
| `INVALID_PARAMS` | 参数缺失/越界/类型错误 | 否 | 记录日志并展示可读提示 |
| `SOURCE_NOT_FOUND` / `READ_ERROR` | 原图不存在或损坏 | 否 | 若为 RAW 可回退 `extractNefJpeg` 提示用户 |
| `OUTPUT_OVERWRITES_SOURCE` | 目标路径与原图相同 | 否 | **硬拦截**，提示更换输出文件名/目录 |
| `MODEL_MISSING` | 对应 AI 模型未就绪 | 否 | 弹出模型下载 / 离线包导入引导，保留经典工具可用 |
| `MODEL_HASH_MISMATCH` | 模型 SHA-256 校验失败 | 是 | 标记损坏并提示重新下载/导入 |
| `GPU_OOM_FALLBACK` | GPU 显存不足触发降级 | 是 | 提示已自动切换 `1024px` 或 `CPU` 模式并继续完成 |
| `MEMORY_PRESSURE` | 系统内存低于安全阈值 | 是 | 释放非活跃缓存，降并发至 1 重试 |
| `SUPERSEDED` | 已被更新的预览请求取代 | 否 | 静默丢弃，不报错误提示 |
| `CANCELLED` | 用户主动取消任务 | 否 | 清理进度条，保留原会话状态 |
| `INTERNAL_ERROR` | 引擎内部未捕获异常 | 视情况 | 保留 stderr 末尾 50 行，支持一键重启引擎且自动恢复 `.portrait.json` |

---

## 六、Mock Engine 契约（M1 必做）

为在未完成全部 AI/DSP 算法前端到端跑通集成骨架，M1 须实现符合本协议全部 11 个核心接口的 **Mock Engine**（可先由最小 Rust 二进制实现，直接遵循真实二进制帧协议）：
- 返回真实的 `initialize` / `getCapabilities`（含模拟 GPU/CPU 与模型状态）。
- `generatePreview` 读取原图缩至 `2048px` 并应用简单线性曝光/饱和度/翻转/水印标记返回 `RGBA8` payload。
- `exportImage` 验证防覆盖、原子 `.tmp` 写入与进度事件，支持 `cancelJob` 真实中断。
- 支持注入测试命令模拟 `GPU_OOM_FALLBACK` 与进程崩溃退出，验证宿主 UI 自动恢复能力与零闪退。

---

## 七、向后兼容与版本演进

- 采用 SemVer（`MAJOR.MINOR.PATCH`）：`MAJOR` 变更代表帧格式或必填字段破坏性修改；`MINOR` 允许新增可选方法与可选 JSON 字段（未知字段忽略）。
- `.portrait.json` sidecar 独立维护 `schemaVersion: 1`，升级时提供确定性迁移函数，保证旧修图工程长期可打开。
- M3b sidecar 顶层可选 `repairLayers: [{tool: 'remove'|'patch', strokes: [...], dx: int, dy: int}]`：仅记录局部修复笔画与源偏移，会话恢复时基于原始 `Arc<Rgb16Image>` 重放，不修改源文件。
- `exportImage.parallelStrips`（默认 `true`）、`bandRows`（默认 `288`）与 `maxInFlight`（默认 `4`，限制 `1..=4`）使用 `rayon` 分批并发渲染并压缩条带，严格按条带索引顺序写入 TIFF 或拼接 JPEG 像素。
- `applyRepair` 增量 `apply` 仅对当前已修复图层结果追加新图层计算；`undo`/`clear`/`replace` 或会话恢复时从原始 `Arc<Rgb16Image>` 确定性重放。
