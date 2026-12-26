# PTP/IP 与固件扩展协议契约

本文档冻结 `halolab-z30-studio` 与 `wonder-lantern-z30`（HaloLab 分支，Loader v2.5 `resident_id: 0x6926a9df`）之间的通信契约。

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

### `(kind, slot)` 白名单映射

| `kind` | 资源类型 | 允许 `slot` | 目标 SD 路径 | 推荐通路策略 |
| :---: | --- | --- | --- | --- |
| `1` | 云创 Direct-ISP | `1..16` | `A:\Z30\NP3\B{slot:02d}.YF4` | 默认 Wi-Fi 直推（1 KB，毫秒级） |
| `2` | 全量 3D LUT | `1..16` | `A:\Z30\LUT\LUT{slot:02d}.YF4` | 默认推荐读卡器；用户确认后允许 Wi-Fi 直推 |
| `3` | 模拟相机改名表 | `0` | `A:\Z30\CAM_NAMES.TXT` | 默认 Wi-Fi 直推 |
| `4` | 外挂姿势框表 | `0` | `A:\Z30\POSE.BIN` | 默认 Wi-Fi 直推 |
| `5` | 8 kHz / 48 kHz 快门音效 | `0..4` | `0 -> A:\SHUTTER.WAV`, `1..4 -> A:\SHUTTER\{slot}.WAV` | 默认 Wi-Fi 直推（8 kHz 16-bit mono PCM，≤1.08 s） |
| `6` | 姿势框动态名称表 | `0` | `A:\Z30\POSE_NAMES.TXT` | 默认 Wi-Fi 直推（UTF-8，≤ 4 KB） |

## 4. 错误码（沿用标准 PTP 响应码）
- `0x2001` `OK`
- `0x2002` `GENERAL_ERROR`（未挂载/写失败/CRC 不一致/会话忙）
- `0x2007` `INCOMPLETE_TRANSFER`
- `0x201D` `INVALID_PARAMETER`（越界 `kind`/`slot`/`offset`/超限大小）
