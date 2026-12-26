# 核心二进制文件格式契约

所有多字节整数均为 **Little-Endian（小端序）**。

## 1. `.YF4` 文件家族（Magic: `0x3446595A` `'ZYF4'`）

文件头前 16 字节（`<4I`）：
- `+0x00 u32 magic`：`0x3446595A`（ASCII `"ZYF4"`）
- `+0x04 u32 version`：`1`（线性全量 / Direct-ISP 实机头）、`4`（DLTC）、`5`（DLTP）
- `+0x08 u32 header_len`：`512`（标准）或 `1024`（扩展）
- `+0x0C u32 payload_len`：有效载荷字节数

已实测的 3 种规格：

| 类型 | 典型路径 | `version` | 文件总大小 | 载荷说明 |
| --- | --- | :---: | :---: | --- |
| **Direct-ISP 1 KB** | `Z30/NP3/B01~B16.YF4` | `1`（`payload_len=0`） | **`1,024 B`** | 512 B 标准头（含 `MP01` @ `0x60`、`HS01` @ `0xF0`）+ 512 B `RG01` 等扩展区（3×65 点 12-bit RGB 曲线） |
| **全量线性 3D LUT** | `Z30/LUT/LUT01~LUT16.YF4`（HaloLab v4.0 实测） | `1` | **`67,109,376 B`** | 512 B 头 + `256^3 * u32`（`67,108,864 B`）；索引 `(Cr<<16)\|(Cb<<8)\|Y`；值 `Y\|(Cb<<8)\|(Cr<<16)` |
| **DLTP 压缩 3D LUT** | 上游 `photo_lut.py` DLTP v5 | `5` | `17,306,112 B`（1024 B 含 `MP01/HS01/RG01` 头）或 `17,305,600 B`（512 B 头） | 头 + `DLTC_PAYLOAD_BYTES (17,304,064)` + `DLTP_TRAILER_BYTES (1,024)`；条目经 `[Y, 0, 255-Cb, 255-Cr]` 置换 |

> **实现注意**：Rust `z30_lut_yf4` 必须同时支持 `Direct-ISP 1 KB` 和 `Linear v1 (67,109,376 B)`，并按 `photo_lut.py` 预留 `DLTP v5` 编码接口与回归测试向量。

## 2. 扩展块 Magic（位于 `YF4` 头部）
- `MP01` (`0x3130504D`)：`144 B` @ `0x60`，`3×3` 线性 CMAT + 17 点回退曲线 + 5 锚点 `Y2C_GAIN`
- `HS01` (`0x31305348`)：`264 B` @ `0xF0`，32 扇区 YCbCr HSL 矩阵（`8 + 32*8`）
- `RG01` (`0x31304752`)：`400 B` 3×65 点 12-bit RGB 曲线（取景 65 点 / 静止图 129 点）
- Flags 位：`MIPU_FLAG_VALID=1`, `MIPU_FLAG_BW=2`, `MIPU_FLAG_DIRECT_ISP=4`, `MIPU_FLAG_RGB65=8`

## 3. 外挂姿势框覆盖表（`Z30/POSE.BIN`）

与 `wonder-lantern-z30/src/z30_extensions/host/pose_guide.py` 的 `0x5047` 二进制表完全一致：

- **Header**：
  - `u16 magic = 0x5047`（`'GP'`，字节序 `47 50`）
  - `u16 count`（非 OFF 姿势数量，如 `30`）
  - `u16 offsets[count]`（相对文件起始的字节偏移）
- **Pose Record**（位于每个 `offsets[i]` 处）：
  - `u16 seg_count`（线段数量）
  - `u16 pad = 0`
  - `u16 coords[seg_count * 4]`（每段 `x0, y0, x1, y1`，归一化整数范围 `0..1000`）
- **固件侧安全校验**（加载 `A:\Z30\POSE.BIN`）：
  1. 文件存在且长度位于 `[8, 65536]` 字节（实测默认 30 套黄金表为 **`32,072 B`**，`3,986` 条线段）；
  2. `magic == 0x5047` 且 `1 <= count <= 60`（推荐与菜单对齐保持 `30`）；
  3. 每个 `offsets[i]` 严格位于 `[4 + 2*count, file_len - 4]` 且为 2 字节对齐；
  4. 每个记录满足 `offsets[i] + 4 + seg_count * 8 <= file_len`。
  5. 任一校验失败则静默回退固件内置 `tpl_addr`，绝不崩溃。

## 4. `Z30/CAM_NAMES.TXT`
- ASCII 编码，按槽位行定义 32 款模拟相机显示名，单名最长 `16` 字符。

## 5. `SHUTTER.WAV` 与 `SHUTTER/1..4.WAV`
- 当前 HaloLab / Wonder Lantern 固件规格：**8000 Hz**、16-bit signed LE、单声道（mono）标准 44 字节头 PCM WAV，非空且最长 **1.08 秒**（不含额外 RIFF 块）；Studio 同时提供 **48000 Hz** 开关以兼容早期 HaloLab v4 固件。

## 6. XMP Sidecar（筛图导出）
- 遵循 Adobe XMP 通用命名（如 `DSC_0001.xmp` 或 `DSC_0001.NEF.xmp`，提供设置项兼容 Lightroom / Capture One / Darktable）：
  - `xmp:Rating`：`0..5`
  - `xmp:Label`：颜色标签（可选）
  - `photoshop:Urgency` / `xmpDM:good` 或 `xmp:Rating=-1`（淘汰标记兼容开关）
