# PTP/IP 与固件扩展协议契约（halolab-v24）

本文档冻结 `halolab-z30-studio v0.5.0` 与 `wonder-lantern-z30`（HaloLab 分支 `halolab-v24`，Loader v2.5）之间的通信契约。

## 1. 传输层与默认端口
- **Wi-Fi PTP/IP**：TCP 端口 `15740`，双通道（Command Channel + Event Channel）。
- **本地代理绕过**：桌面端在连接相机热点私网 IP（`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`）前应禁用 HTTP/SOCKS 代理并显式提示用户。
- **校验算法**：标准 **IEEE 802.3 CRC-32**（初始值 `0xFFFFFFFF`，反射多项式 `0xEDB88320`，最终按位取反 `^ 0xFFFFFFFF`），已与 `debug_ptp.py` 中 `crc_update` 逐指令核对。

## 2. 既有常驻通道（无需重刷 Loader）

来源：`wonder-lantern-z30/src/z30_extensions/features/card/debug_ptp.py`。

| Opcode | 名称 | 参数 | 响应 / 说明 |
| --- | --- | --- | --- |
| `0x9FF2` | `BeginWrite` | `(target_id, total_size, expected_crc32)` | `total_size` 范围 `(0, 64 MiB]`；创建同目录 `.TMP` 临时文件 |
| `0x9FF3` | `WriteChunk` | `(offset)` + Data Phase | 顺序分块写入，必须满足 `offset == written`；增量计算 CRC32 |
| `0x9FF4` | `CommitWrite` | 无 | 校验总字节数与 CRC32 一致后关闭句柄、`DELETE dst`、`RENAME tmp -> dst` |
| `0x9FF5` | `AbortWrite` | 无 | 关闭句柄并删除 `.TMP` 残留 |
| `0x9FF6` | `ReadFile` | `(file_id, offset, max_len)` | 读取白名单诊断/日志文件（如 `wl-log`、`wl-patch`） |

已有 `WRITE_TARGETS`（`target_id`）：
`0=A:\Z30\WL.PATCH`、`1=A:\EG209020.BIN`、`2=ZIMAGE`、`3=Z30.DTB`、`4=AUTORUN.SH`、`5=WIFI.CONF`、`6=CORE.ZMOD`、`7=TEST.PAT`、`8=WL.SKIP`。

> **重要限制**：`debug_ptp.py` 的 `MAX_FILE_SIZE = 64 * 1024 * 1024`（`67,108,864 B`），而实测全量 `LUT01.YF4` 为 `67,109,376 B`（多出 `512 B` 文件头），不能直接通过 `0x9FF2` 写入；必须走下方 `0x9F8x` 扩展通道或读卡器。

## 3. 新增 `WL.PATCH` 扩展回调契约（`0x9F80~0x9F84`）

`debug_ptp.py` 在 `DEBUG_STATE_CELL (0xC1832D40)` 所指状态块的偏移 `+0x60` 预留了 `S_EXT_HANDLER` 回调：
- **调用约定**：`r0 = opcode`；返回 `r0 != 0` 视为指向 7×`u32` PTP record 的指针，返回 `r0 == 0` 回落到原厂 `LOOKUP_CALL`。
- **互斥要求**：`0x9F81` 启动前需检查并避免与 `0x9FF2` 共享/冲突写入状态（建议单写会话互斥）。

| Opcode | 名称 | 参数 | 说明 |
| --- | --- | --- | --- |
| `0x9F80` | `WlExtGetCaps` | 无 | 返回 UTF-8 JSON 能力清单：`halolab_version`、`resident_id`、`max_file_bytes`（`83886080` = 80 MiB）、`pose_override`（bool）、以及各槽位现有文件大小与 CRC32 |
| `0x9F81` | `WlExtBeginWrite` | `(kind, slot, total_size, expected_crc32)` | `total_size` 范围 `(0, 80 MiB]`；按 `(kind, slot)` 映射到白名单目标与 `.TMP` |
| `0x9F82` | `WlExtWriteChunk` | `(offset)` + Data Phase | 顺序分块写并更新 IEEE CRC32；`offset != written` 返回 `0x201D INVALID_PARAMETER` |
| `0x9F83` | `WlExtCommitWrite` | 无 | 校验总长与 CRC32 → 原子删除旧文件并重命名 `.TMP`；若为 `POSE.BIN` 或 `CAM_NAMES.TXT`，置位热重载标志 |
| `0x9F84` | `WlExtAbortWrite` | 无 | 关闭句柄并清除 `.TMP` 残留 |
| `0x9F85` | `WlExtReload` | `(mask)` | 免重启热重载：`bit0=pose`, `bit1=np3`, `bit2=lut`, `bit3=cams`, `bit4=sound` |
| `0x9F86` | `WlExtStatLive` | `(kind, slot)` | 查询即时状态/文件信息 |
| `0x9F87` | `WlExtReadLive` | `(kind, slot, offset, len)` | 读取扩展文件/配置 |
| `0x9F88` | `WlExtParamGet` | 无 | 返回 64 B 参数快照（严格保持向后兼容，不改变既有偏移布局） |
| `0x9F89` | `WlExtParamSet` | `(param_id, value)` + 可选 Data Phase (`extra0/extra1`) | 设置运行时参数（见下表 `param_id 1..21`） |
| `0x9F8A` | `WlExtImenuGet` | 无 | 读取机身 i 菜单两页布局（2×12 格 + 第 1 页覆写表） |
| `0x9F8B` | `WlExtImenuSet` | Data Phase | 写回机身 i 菜单两页布局并实时生效 |
| `0x9F8C` | `WlExtSlotOp` | `(op, kind, slot_a, slot_b)` | 原子槽操作：`op=1` 删除并清 RAM 激活槽 + 重扫；`op=2` 同目录 `_SWP.TMP` 三步重命名交换（含回滚）并交换 RAM 指针 + 重扫；`kind: 1=NP3, 2=LUT`，槽位 `1..32` |
| `0x9F8D` | `WlExtModeLookGet` | 无 | 返回固定 64 B：`[0] enabled`, `[1] dial_mode`, `[2] pose_style_flags`, `[4..47] u32 slots[11]`, `[48..58] u8 cam_ids[11]` |

### `param_id 1..21` 与 5 GHz STA 统一映射

USB PTP (`ptp_ext.c`) 与 5 GHz STA (`halolab_sta.c`) 共用同一套参数与槽操作后端：

- `HL_CMD_SLOT_OP = 0x17` ↔ `0x9F8C`（受 `wr_active` 互斥保护，忙时返回 `HL_ST_BUSY`）
- `HL_CMD_MODELOOK_GET = 0x18` ↔ `0x9F8D`
- `param_id 1..18`：既有参数（LUT 槽 `1`、LUT 浓度 `2`、视频色调 `3`、实况照片 `8`、模拟相机 `9`、姿势框槽位 `10`、一键人像配方 `14`、Fn1/Fn2 绑定 `16/17` 等）
- `param_id 19`：`mode_look_enabled`（`0/1` 跨模式色彩记忆总开关）
- `param_id 20`：`mode_look_bind`（`value = dial_mode | (cam_id << 8)`，可选 8 B `extra0` 携带 29-bit 滤镜快照；`cam_id=0` 为独立滤镜，`1..64` 为模拟相机）
- `param_id 21`：`pose_style_flags`（`bit0` 水平镜像，`bits1..2` 线框色 `0=白/1=暖金/2=青/3=红`，`bits3..4` 缩放 `0=100%/1=115%/2=85%`）

### `WL.CFG` 记录位图（`WML0..2` / `WMC0` / `WPG1`）

- **`WML0` / `WML1` / `WML2`（29-bit 模式记忆槽快照）**：
  - `bit0` valid；`bits1..6` LUT 槽 `0..32`；`bits7..10` LUT 强度 `0..9`；`bits11..16` NP3 槽 `0..32`；`bits17..20` 胶片颗粒风格 `0..4`；`bits21..23` 颗粒强度 `0..5`；`bit24` 颗粒写 NEF；`bits25..26` 柔焦风格；`bits27..28` 柔焦强度。
  - 11 个拨盘索引：`0=P, 1=S, 2=A, 3=M, 4=AUTO, 5=SCENE, 6=U1_legacy, 7=U1, 8=U2, 9=U3, 10=U2_legacy`。
- **`WMC0`（`0x30434D57`，16 B）**：`u8 cam_id[0..10]`（`0`=独立滤镜，`1..64`=HaloLab 模拟相机 `id+1`）+ 5 B 填充。
- **`pose_guide` 运行时样式字（64 B 状态块）**：复用 `st[ST_ORIENT]`（`+8`）存储 `style` 位图，新增 `ST_LAST_STYLE = 14`（`+56`）确保擦除时按旧颜色/镜像/缩放零残影清屏。

### `(kind, slot)` 白名单映射

| `kind` | 资源类型 | 允许 `slot` | 目标 SD 路径 | 推荐通路策略 |
| :---: | --- | --- | --- | --- |
| `1` | 云创 Direct-ISP | `1..32` | `A:\Z30\NP3\B{slot:02d}.YF4` | 默认 Wi-Fi 直推（1 KB，毫秒级） |
| `2` | 全量 3D LUT | `1..32` | `A:\Z30\LUT\LUT{slot:02d}.YF4` | 默认推荐读卡器；用户确认后允许 Wi-Fi 直推 |
| `3` | 模拟相机改名表 | `0` | `A:\Z30\CAM_NAMES.TXT` | 默认 Wi-Fi 直推 |
| `4` | 外挂姿势框表 | `0` | `A:\Z30\POSE.BIN` | 默认 Wi-Fi 直推（建议 ≤ 55 KiB） |
| `5` | 8 kHz / 48 kHz 快门音效 | `0..4` | `0 -> A:\SHUTTER.WAV`, `1..4 -> A:\SHUTTER\{slot}.WAV` | 默认 Wi-Fi 直推（8 kHz 16-bit mono PCM，≤1.08 s） |
| `6` | 姿势框动态名称表 | `0` | `A:\Z30\POSE_NAMES.TXT` | 默认 Wi-Fi 直推（UTF-8，≤ 4 KB） |
| `7` | 模拟相机全参数表 | `0` | `A:\Z30\WL-CAMS.CFG` | 默认 Wi-Fi 直推（v2 548 B） |

## 4. 错误码（沿用标准 PTP 响应码）
- `0x2001` `OK`
- `0x2002` `GENERAL_ERROR`（未挂载/写失败/CRC 不一致/会话忙）
- `0x2007` `INCOMPLETE_TRANSFER`
- `0x201D` `INVALID_PARAMETER`（越界 `kind`/`slot`/`offset`/超限大小）
