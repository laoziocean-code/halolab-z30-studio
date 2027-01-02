#!/usr/bin/env python3
"""Assemble the all-in-one HaloLab Z30 foolproof release pack (Firmware + 64 Cams + Android APK + Windows Desktop).

Reads the baseline firmware/SD-card payload from the existing v28 foolproof zip,
upgrades Android APK to the latest dist build (if newer), embeds the portable
Windows Desktop Studio (with full 6/6 portrait ONNX models & launcher bat),
runs strict privacy/hygiene guards, generates SHA-256 checksums and README,
and writes the final zip archive.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import os
from pathlib import Path
import shutil
import sys
import time
import zipfile

WORKSPACE_ROOT = Path(__file__).resolve().parents[2]
STUDIO_ROOT = Path(__file__).resolve().parents[1]

DEFAULT_BASE_ZIP = WORKSPACE_ROOT / 'HaloLab-Z30-v28-20261231-完整傻瓜包.zip'
DEFAULT_DESKTOP_DIR = STUDIO_ROOT / 'dist' / 'HaloLabZ30Studio'
DEFAULT_MOBILE_APK = STUDIO_ROOT / 'dist' / 'HaloLab-Z30-Mobile-v0.5.4-arm64.apk'
DEFAULT_OUT_ZIP = WORKSPACE_ROOT / 'HaloLab-Z30-v28-20270102-完整傻瓜包.zip'

FORBIDDEN_FILENAMES = {
    'settings.json',
    '.env',
    '.ds_store',
    'thumbs.db',
    'desktop.ini',
}
FORBIDDEN_SUFFIXES = {'.log', '.tmp', '.bak', '.key', '.pem', '.p12'}

REQUIRED_DESKTOP_REL = [
    'halolab_z30_studio.exe',
    'flutter_windows.dll',
    'z30_core_api.dll',
    'z30_onnx_eye.dll',
    'onnxruntime.dll',
    'onnxruntime_providers_shared.dll',
    'data/app.so',
    'engines/portrait/halolab-portrait-engine.exe',
    'engines/portrait/runtime/DirectML.dll',
    'engines/portrait/runtime/onnxruntime.dll',
    'engines/portrait/runtime/onnxruntime_providers_shared.dll',
    'models/portrait/manifest.json',
    'models/portrait/face_detection_yunet_2023mar.onnx',
    'models/portrait/ocec_s.onnx',
    'models/portrait/selfie_multiclass_256x256.onnx',
    'models/portrait/face_landmarks_478.onnx',
    'models/portrait/BiRefNet_lite_fp16.onnx',
    'models/portrait/lama_fp32.onnx',
    'LICENSE',
    'LGPL-2.1-COMPLIANCE.md',
    'THIRD_PARTY_NOTICES.md',
    '使用指南.md',
]

LAUNCHER_BAT = """@echo off
chcp 65001 >nul
setlocal
set "APP_DIR=%~dp0"
if not exist "%APP_DIR%halolab_z30_studio.exe" goto :missing
if not exist "%APP_DIR%flutter_windows.dll" goto :missing
if not exist "%APP_DIR%z30_core_api.dll" goto :missing
if not exist "%APP_DIR%data\\app.so" goto :missing
if not exist "%APP_DIR%engines\\portrait\\halolab-portrait-engine.exe" goto :missing

start "" /D "%APP_DIR%" "%APP_DIR%halolab_z30_studio.exe"
exit /b 0

:missing
echo.
echo ================================================================
echo   [启动失败] 未检测到完整的程序依赖文件！
echo ================================================================
echo   请先将整个压缩包完整解压到本地文件夹（例如 D:\\HaloLabZ30）
echo   再双击本启动脚本或 halolab_z30_studio.exe 运行。
echo   切勿在压缩包软件窗口内直接双击，也不要单独拖出 exe 文件！
echo ================================================================
echo.
pause
exit /b 1
""".replace('\n', '\r\n')


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest().upper()


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().upper()


def verify_desktop_hygiene(desktop_dir: Path) -> None:
    missing = [rel for rel in REQUIRED_DESKTOP_REL if not (desktop_dir / rel).is_file()]
    if missing:
        raise RuntimeError(f'Desktop dist missing required files:\n  - ' + '\n  - '.join(missing))

    bad_files: list[str] = []
    for p in desktop_dir.rglob('*'):
        if not p.is_file():
            continue
        lname = p.name.lower()
        if lname in FORBIDDEN_FILENAMES or p.suffix.lower() in FORBIDDEN_SUFFIXES:
            bad_files.append(str(p.relative_to(desktop_dir)))
    if bad_files:
        raise RuntimeError(f'Hygiene check failed (forbidden files in desktop dist):\n  - ' + '\n  - '.join(bad_files))

    manifest_txt = (desktop_dir / 'models' / 'portrait' / 'manifest.json').read_text(encoding='utf-8')
    if 'E:\\\\' in manifest_txt or 'D:\\\\' in manifest_txt or 'C:\\\\' in manifest_txt or 'laoziocean' in manifest_txt.lower():
        raise RuntimeError('Portrait manifest.json contains hardcoded local path!')


def build_readme(pack_date: str, checksums: dict[str, tuple[int, str]], apk_name: str, desktop_file_count: int, desktop_size_mb: float) -> str:
    def fmt_hash(key: str, label: str) -> str:
        size_b, digest = checksums[key]
        return f'- {label}: {size_b:,} 字节\n  SHA-256: {digest}'

    text = f"""HaloLab Z30 三端完整傻瓜分享包（固件 v28 + 64 模拟相机 + 手机 App v0.5.4 + Windows 桌面暗房）
============================================================================================

适用机身：仅限 Nikon Z30（原厂固件必须是 C 1.20）
手机系统：Android 9.0 及以上，arm64 架构
电脑系统：Windows 10 / 11 64 位（免安装绿色便携，含全套 6/6 本地免费 AI 模型；无 Z30 相机亦可独立当本地 AI 暗房使用）
打包时间：{pack_date}
开源声明：固件部分基于 Wonder Lantern Z30 二次开发（WLCL 2.0），并非 Wonder Lantern 官方发布；
          桌面端与手机端采用 MIT 协议独立开源，通过公开协议与固件解耦。
          上游仓库：https://github.com/WonderLantern/wonder-lantern-z30
          固件仓库：https://github.com/laoziocean-code/HaloLab-Z30
          客户端仓：https://github.com/laoziocean-code/halolab-z30-studio
          永久免费分享、零账号、零订阅、零后端，严禁商用倒卖。

【本版重大升级（{pack_date}）】
1. 新增「05-电脑桌面工作台_Windows版」（免安装绿色便携，共 {desktop_file_count} 个文件，约 {desktop_size_mb:.0f} MB）：
   - 通用本地 AI 暗房（不限相机品牌，导入 JPG / PNG / NEF 开箱即用）：
     · 暗房筛图：四层漏斗（Rust+EXIF 去重/HDR 保护 → 本地 YuNet+OCEC-S 闭眼识别 → 本地 NIMA 审美打分 → 按需视觉大模型精评），支持安全移入回收站与 XMP Sidecar 导出；
     · 色彩管理工作台：Lightroom 风格全套基础/曲线/HSL/色彩分级/裁剪拉直、分屏与并排对比、胶片预设库与 4 套 AI 调色方案，调完可一键送入人像暗房；
     · 人像暗房：随包完整内置 6/6 本地免费 DirectML AI 模型（YuNet / OCEC-S / 478 点人脸网格 / Selfie 多类分割 / BiRefNet 发丝精抠 / LaMa 消除画笔），4 档保留皮肤微纹理自然磨皮、防背景畸变瘦脸美体，全程离线运行、绝不上传原片；
   - Z30 专属工坊（默认折叠保持纯净暗房，点左下角「Z30 专属模式」一键展开）：
     · 读卡器 + 5GHz Wi-Fi 免驱传图归档、固件校验与无线热更、64 款模拟相机（云创 NP3 / 胶片 LUT 含 AI 仿色）、姿势框母库、快门与半按对焦音效工坊。
2. 手机伴侣 App 同步更新至 {apk_name}（v0.5.4+18）：内置精选 25 套 33³ 高精度胶片 LUT，改进模拟相机命名，并严格校验导入 LUT 域范围。
3. 延续 v28 合规高宽容度固件与 64 款模拟相机 SD 卡直拷包（32 云创 0ms 直出 + 32 修复版 DLTP v5 胶片 LUT + 机械快门音），开箱即拍。

【包里有什么】
- 00-先看我_安装与更新说明.txt                     （本说明）
- 01-64款模拟相机对照表.txt                        （C01..C32 云创 + F01..F32 胶片 LUT 清单）
- 02-第一步_首刷加载器_仅放BIN进SD卡根目录/
    - EG209020.BIN                                （Loader v2.5, 0x6926a9df）
- 03-第二步_删掉BIN后把里面全部文件拷进SD卡根目录/
    - Z30/WL.PATCH                                （halolab-v28-6926）
    - Z30/WL-LOADER.JSON
    - Z30/WL-CAMS.CFG                             （64 款模拟相机配置）
    - Z30/CAM_NAMES.TXT                           （64 行名称表）
    - Z30/NP3/B01..B32.YF4                        （32 款云创直出，0ms）
    - Z30/LUT/LUT01..32.YF4                       （32 款修复版 DLTP v5 胶片 LUT）
    - SHUTTER.WAV & SHUTTER/1..4.WAV
- 04-手机伴侣App_Android版/
    - {apk_name}
- 05-电脑桌面工作台_Windows版/
    - 点我启动_HaloLab_Z30_Studio.bat             （推荐双击，自动检查解压完整性）
    - halolab_z30_studio.exe                      （主程序，切勿单独拖出文件夹）
    - 使用指南.md                                  （桌面端完整功能与快捷键说明）
    - engines/portrait/                           （独立人像暗房引擎 + DirectML 1.15.4 / ORT 1.24.4 运行时）
    - models/portrait/                            （6/6 全量开源人像 AI 模型，含 BiRefNet 与 LaMa）
    - presets_library/ & pose_library/            （离线预设库与姿势框母库）
- 06-开源许可/                                    （固件 WLCL 2.0 + 客户端 MIT + LGPL-2.1 与第三方声明）

----------------------------------------------------------------
【怎么装（傻瓜三端指南）】
----------------------------------------------------------------
一、相机端（傻瓜两步）
  情况 A：已经刷过 Loader v2.5（0x6926a9df，如 v5.0 / v23+）的老用户
    1. 跳过「02-第一步」。
    2. 把「03-第二步」里的全部文件拷进 SD 卡根目录覆盖（强烈建议一并覆盖 Z30/LUT/ 以用上修复后的高宽容度 LUT；如有自定义改名表或快门声可先备份）。

  情况 B：第一次刷机的新用户
    1. 在相机「设定菜单 → 固件版本」确认是 C 1.20，电量大于 50%。
    2. 只把「02-第一步」里的 EG209020.BIN 放到 SD 卡根目录，开机进「设定菜单 → 固件版本 → 更新」，跑完关机。
    3. 务必删掉 SD 卡根目录的 EG209020.BIN！
    4. 把「03-第二步」里的全部文件和文件夹拷进 SD 卡根目录（不要多套一层父文件夹）。
    5. 开机看到加载成功提示即可。

二、手机端（Android）
  - 安装「04-手机伴侣App_Android版」里的 {apk_name}（授权未知来源，覆盖升级即可，无需账号）。

三、电脑端（Windows 10 / 11 64 位）
  1. 务必先把整个压缩包完整解压到本地磁盘文件夹（例如 D:\\HaloLabZ30\\），切勿在压缩包软件里直接双击！
  2. 打开「05-电脑桌面工作台_Windows版」，双击「点我启动_HaloLab_Z30_Studio.bat」或「halolab_z30_studio.exe」即可免安装运行。
  3. 需要连 Z30 传图/写卡/换配方/改姿势框与快门音时，点左侧栏底部「Z30 专属模式」开关即可展开全部机内工坊。
  4. 所有个人配置均保存在本机 %APPDATA%\\HaloLabZ30Studio\\settings.json，不会写入本文件夹，分享给朋友零隐私风险。

----------------------------------------------------------------
【直出色彩 & 与 RAW 套 LUT 对比小贴士（重要！）】
----------------------------------------------------------------
- 机内「照片 LUT」是在 JPEG 编码前叠加的，拍照时不会像云创一样自动切回「标准」优化校准。
  如果相机设在「鲜艳 / 风景 / 黑炭 / 单色」或开着「动态 D-Lighting (ADL)」，相当于双重拉反差、双重加饱和，和电脑上用 RAW 套 LUT 的观感就会差很多。
- 建议设置：使用照片 LUT 时，原厂优化校准设为「标准」或「中性」，关闭「动态 D-Lighting (ADL)」。
- 自行导入 .cube 时，请确认是 sRGB/Rec.709 输入、[0, 1] 标准域的 3D LUT；Log 域（如 N-Log / S-Log3）LUT 不适用于照片直出。
- 要零延迟直出，请优先使用 32 款云创模拟相机（C01..C32）；胶片 LUT 拍后若提示正在显影，等待 3-5 秒即可，勿抠电池。

【回退与避坑】
- 临时回原厂：删掉 SD 卡 Z30 文件夹重启即可。
- 彻底卸载：用尼康官方 Z_30_0120.bin 覆盖升级一次。
- 新功能（如 5GHz STA、按模式记忆风格、姿势框样式等）仍在持续实机验证中，若无线不稳定可切回相机自带热点。

----------------------------------------------------------------
【核心文件校验（SHA-256）】
----------------------------------------------------------------
{fmt_hash('EG209020.BIN', 'EG209020.BIN')}
{fmt_hash('WL.PATCH', 'Z30/WL.PATCH (magic=WLCP, fmt=2, resident_id=0x6926a9df)')}
{fmt_hash('WL-LOADER.JSON', 'Z30/WL-LOADER.JSON')}
{fmt_hash('APK', apk_name)}
{fmt_hash('DESKTOP_EXE', '05-电脑桌面工作台_Windows版/halolab_z30_studio.exe')}
{fmt_hash('CORE_DLL', '05-电脑桌面工作台_Windows版/z30_core_api.dll')}
{fmt_hash('PORTRAIT_EXE', '05-电脑桌面工作台_Windows版/engines/portrait/halolab-portrait-engine.exe')}
{fmt_hash('MODEL_BIREFNET', '05-电脑桌面工作台_Windows版/models/portrait/BiRefNet_lite_fp16.onnx')}
{fmt_hash('MODEL_LAMA', '05-电脑桌面工作台_Windows版/models/portrait/lama_fp32.onnx')}
"""
    return text.replace('\n', '\r\n')


def main() -> int:
    ap = argparse.ArgumentParser(description='Build all-in-one HaloLab Z30 foolproof zip with Windows Desktop Studio')
    ap.add_argument('--base-zip', type=Path, default=DEFAULT_BASE_ZIP)
    ap.add_argument('--desktop-dir', type=Path, default=DEFAULT_DESKTOP_DIR)
    ap.add_argument('--mobile-apk', type=Path, default=DEFAULT_MOBILE_APK)
    ap.add_argument('--out-zip', type=Path, default=DEFAULT_OUT_ZIP)
    ap.add_argument('--pack-date', default='2027-01-02')
    ap.add_argument('--compress-level', type=int, default=6)
    args = ap.parse_args()

    t0 = time.perf_counter()
    base_zip: Path = args.base_zip.resolve()
    desktop_dir: Path = args.desktop_dir.resolve()
    mobile_apk: Path = args.mobile_apk.resolve()
    out_zip: Path = args.out_zip.resolve()

    if not base_zip.is_file():
        raise FileNotFoundError(f'Base zip not found: {base_zip}')
    if not mobile_apk.is_file():
        raise FileNotFoundError(f'Mobile APK not found: {mobile_apk}')
    verify_desktop_hygiene(desktop_dir)

    root_folder = out_zip.stem
    desktop_files = sorted(p for p in desktop_dir.rglob('*') if p.is_file())
    desktop_bytes = sum(p.stat().st_size for p in desktop_files)
    desktop_mb = desktop_bytes / (1024 * 1024)
    print(f'[OK] Hygiene verified: {len(desktop_files)} desktop files ({desktop_mb:.2f} MB)')

    checksums: dict[str, tuple[int, str]] = {}
    checksums['APK'] = (mobile_apk.stat().st_size, sha256_file(mobile_apk))
    checksums['DESKTOP_EXE'] = ((desktop_dir / 'halolab_z30_studio.exe').stat().st_size, sha256_file(desktop_dir / 'halolab_z30_studio.exe'))
    checksums['CORE_DLL'] = ((desktop_dir / 'z30_core_api.dll').stat().st_size, sha256_file(desktop_dir / 'z30_core_api.dll'))
    checksums['PORTRAIT_EXE'] = (
        (desktop_dir / 'engines/portrait/halolab-portrait-engine.exe').stat().st_size,
        sha256_file(desktop_dir / 'engines/portrait/halolab-portrait-engine.exe'),
    )
    checksums['MODEL_BIREFNET'] = (
        (desktop_dir / 'models/portrait/BiRefNet_lite_fp16.onnx').stat().st_size,
        sha256_file(desktop_dir / 'models/portrait/BiRefNet_lite_fp16.onnx'),
    )
    checksums['MODEL_LAMA'] = (
        (desktop_dir / 'models/portrait/lama_fp32.onnx').stat().st_size,
        sha256_file(desktop_dir / 'models/portrait/lama_fp32.onnx'),
    )

    tmp_zip = out_zip.with_suffix('.zip.tmp')
    if tmp_zip.exists():
        tmp_zip.unlink()

    with zipfile.ZipFile(base_zip, 'r') as zin, zipfile.ZipFile(
        tmp_zip, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=args.compress_level
    ) as zout:
        # 1) Copy baseline firmware, 64-cam pack, camera table, and firmware licenses verbatim.
        copied_base = 0
        for info in zin.infolist():
            if info.is_dir():
                continue
            parts = info.filename.split('/', 1)
            rel = parts[1] if len(parts) > 1 else parts[0]

            if rel.startswith('00-先看我_'):
                continue
            if rel.startswith('04-手机伴侣App_Android版/'):
                continue

            data = zin.read(info.filename)
            if rel.endswith('/EG209020.BIN'):
                checksums['EG209020.BIN'] = (len(data), sha256_bytes(data))
            elif rel.endswith('/Z30/WL.PATCH'):
                checksums['WL.PATCH'] = (len(data), sha256_bytes(data))
            elif rel.endswith('/Z30/WL-LOADER.JSON'):
                checksums['WL-LOADER.JSON'] = (len(data), sha256_bytes(data))

            if rel.startswith('05-开源许可/'):
                sub = rel.split('/', 1)[1]
                mapped = {
                    'LICENSE': '06-开源许可/FIRMWARE-WLCL-2.0-LICENSE',
                    'NOTICE': '06-开源许可/FIRMWARE-NOTICE',
                    'THIRD_PARTY_NOTICES.md': '06-开源许可/FIRMWARE-THIRD_PARTY_NOTICES.md',
                }.get(sub, f'06-开源许可/{sub}')
                arcname = f'{root_folder}/{mapped}'
            else:
                arcname = f'{root_folder}/{rel}'

            zi = zipfile.ZipInfo(arcname, date_time=info.date_time)
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = info.external_attr
            zout.writestr(zi, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=args.compress_level)
            copied_base += 1
        print(f'[OK] Copied {copied_base} baseline firmware/SD/license entries from {base_zip.name}')

        # 2) Write updated README (00-先看我_安装与更新说明.txt).
        readme_text = build_readme(
            pack_date=args.pack_date,
            checksums=checksums,
            apk_name=mobile_apk.name,
            desktop_file_count=len(desktop_files) + 1,  # +1 for launcher bat
            desktop_size_mb=desktop_mb,
        )
        now_tuple = datetime.now().timetuple()[:6]
        zi_readme = zipfile.ZipInfo(f'{root_folder}/00-先看我_安装与更新说明.txt', date_time=now_tuple)
        zi_readme.compress_type = zipfile.ZIP_DEFLATED
        zout.writestr(zi_readme, readme_text.encode('utf-8'), compress_type=zipfile.ZIP_DEFLATED, compresslevel=args.compress_level)

        # 3) Write latest Android APK (04-手机伴侣App_Android版/).
        apk_arc = f'{root_folder}/04-手机伴侣App_Android版/{mobile_apk.name}'
        # APKs are already zip-compressed; ZIP_STORED avoids wasting CPU for ~0% savings.
        zout.write(mobile_apk, arcname=apk_arc, compress_type=zipfile.ZIP_STORED)
        print(f'[OK] Added Android APK: {mobile_apk.name} ({mobile_apk.stat().st_size / (1024*1024):.2f} MB)')

        # 4) Write Windows Desktop Studio (05-电脑桌面工作台_Windows版/) + launcher bat.
        desktop_prefix = f'{root_folder}/05-电脑桌面工作台_Windows版'
        zi_bat = zipfile.ZipInfo(f'{desktop_prefix}/点我启动_HaloLab_Z30_Studio.bat', date_time=now_tuple)
        zi_bat.compress_type = zipfile.ZIP_DEFLATED
        zout.writestr(zi_bat, LAUNCHER_BAT.encode('utf-8'), compress_type=zipfile.ZIP_DEFLATED, compresslevel=args.compress_level)

        for idx, fpath in enumerate(desktop_files, 1):
            rel_posix = fpath.relative_to(desktop_dir).as_posix()
            arc = f'{desktop_prefix}/{rel_posix}'
            # Already-compressed media files use STORED for speed & no inflation.
            ctype = zipfile.ZIP_STORED if fpath.suffix.lower() in {'.jpg', '.jpeg', '.png', '.webp', '.zip'} else zipfile.ZIP_DEFLATED
            zout.write(fpath, arcname=arc, compress_type=ctype)
            if idx % 200 == 0 or idx == len(desktop_files):
                print(f'  [Desktop {idx}/{len(desktop_files)}] packed...', flush=True)

        # 5) Add Studio-side licenses to 06-开源许可/.
        for src_name, dst_name in [
            ('LICENSE', 'STUDIO-MIT-LICENSE'),
            ('LGPL-2.1-COMPLIANCE.md', 'STUDIO-LGPL-2.1-COMPLIANCE.md'),
            ('THIRD_PARTY_NOTICES.md', 'STUDIO-THIRD_PARTY_NOTICES.md'),
        ]:
            src_f = desktop_dir / src_name
            if src_f.is_file():
                zout.write(src_f, arcname=f'{root_folder}/06-开源许可/{dst_name}', compress_type=zipfile.ZIP_DEFLATED)

    if out_zip.exists():
        out_zip.unlink()
    tmp_zip.replace(out_zip)

    dt = time.perf_counter() - t0
    out_mb = out_zip.stat().st_size / (1024 * 1024)
    print(f'[DONE] Built {out_zip} ({out_mb:.2f} MB) in {dt:.1f}s')
    print(f'ZIP_SHA256={sha256_file(out_zip)}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
