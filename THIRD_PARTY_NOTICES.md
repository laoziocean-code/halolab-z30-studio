# Third-Party Notices

HaloLab Z30 Studio is an independent companion workbench licensed under the MIT License (see [LICENSE](LICENSE)). It interacts with Nikon Z30 cameras running **Wonder Lantern Z30** / **HaloLab Z30** strictly over public PTP/IP opcodes and file format contracts, and is **not** an official Wonder Lantern or Nikon release.

## Upstream / Referenced Components

### Miku-Z / z30-direct-isp-tool (MIT historical snapshot)
- Source: `compiler.py` (`EXPEED 6 Direct-ISP RGB65 compiler for Nikon Z30 (C 1.20)`) from the historical MIT-licensed snapshot prior to commit `3643d75`.
- Copyright (c) 2026 Mikuder
- Copyright (c) 2026 Wonder Lantern Z30 contributors
- License: MIT License (`licenses/Z30-Direct-ISP-Tool-MIT.txt` in upstream repo).
- Used as the clean-room specification / MIT-compatible basis for `rust/crates/z30_lut_yf4` (Direct-ISP 1 KB `MP01`/`HS01`/`RG01` encoder).
- **Upstream license update note (2026-12-30)**: Upstream `Miku-Z/z30-direct-isp-tool` switched commits from `3643d75` onward to *Z30 Direct-ISP Community License 2.0* (aligned with WLCL 2.0), and `Miku-Z/z30-flexible-color-whitebox` is licensed under GPL-3.0. This MIT repository does **not** incorporate code from `3643d75` onward or from the GPL-3.0 / MIT-NC white-box repositories.

### OpenCV Zoo YuNet (`face_detection_yunet_2023mar.onnx`, MIT)
- Source: `https://github.com/opencv/opencv_zoo`
- License: MIT License. Used via local ONNX Runtime for offline face detection & 5-point landmarks in Darkroom Culling.

### PINTO0309 / OCEC (`ocec_s.onnx`, MIT)
- Source: `https://github.com/PINTO0309/OCEC`
- License: MIT License. Used via local ONNX Runtime for offline open/closed eye state estimation.

### Idealo / NIMA MobileNet Aesthetic (`nima_mobilenet_aesthetic.onnx`, Apache-2.0)
- Source: `https://github.com/idealo/image-quality-assessment` (ONNX export: `https://huggingface.co/cromsc/nima-mobilenet-aesthetic`)
- License: Apache License 2.0. Used via local ONNX Runtime for offline aesthetic score pre-screening (AVA 1..10 distribution).

### Microsoft ONNX Runtime (`onnxruntime.dll`, MIT)
- Source: `https://github.com/microsoft/onnxruntime`
- License: MIT License. Dynamically loaded C runtime for offline model inference.

### Symphonia (`symphonia`, MPL-2.0)
- Source: `https://github.com/pdeljanov/Symphonia`
- License: Mozilla Public License 2.0 (`MPL-2.0`). Pure-Rust media decoding library used in `rust/crates/z30_audio` for WAV/MP3/FLAC/OGG/M4A shutter sound import without bundling FFmpeg.

### YahiaAngelo / Film-Luts (MIT)
- Source: `https://github.com/YahiaAngelo/Film-Luts`
- License: MIT License. Curated film emulation `.cube` LUTs are trilinearly resampled to `17³` in `presets_library/film/`.

### shisongsong/lut-studio (MIT)
- Source: `https://github.com/shisongsong/lut-studio` (v1.1.0 `lut-archive-64-luts.zip`)
- Copyright (c) 2026 shisongsong
- License: MIT License. Five healthy `33³` `.cube` LUTs (`wl33_fuji-pro400h`, `wl33_fuji-acros-100`, `wl33_kodak-trix-400`, `wl33_leica-mono`, `wl33_airy-day`) are bundled in `presets_library/film/`.

### Wonder Lantern Z30 Built-in 3D LUTs (WLCL 2.0)
- Source: `WonderLantern/wonder-lantern-z30` (`src/z30_extensions/builtin_luts.zip`)
- License: **Wonder Lantern Community License 2.0** (`LicenseRef-Wonder-Lantern-Community-2.0`, not covered by this repository's MIT License). Twenty healthy `33³`/`32³` `.cube` LUTs (`wl33_*.cube`, excluding CC BY-SA `spektra-*` and heavy-clipping looks) are bundled in `presets_library/film/` for free companion distribution alongside the firmware.

### slaycamera / luts (CC-BY-4.0)
- Source: `https://github.com/slaycamera/luts`
- Credit: **slay — [slaycamera.com](https://www.slaycamera.com/)**
- License: Creative Commons Attribution 4.0 International (`CC-BY-4.0`). Three healthy original cinematic `.cube` LUTs (`slay_fade`, `slay_film`, `slay_portrait`) are trilinearly resampled to `17³` in `presets_library/film/` (`slay_amber` and `slay_neon` removed due to heavy clipping).

### darkyboys / gtg-color-grading (CC0-1.0)
- Source: `https://github.com/darkyboys/gtg-color-grading`
- License: CC0 1.0 Universal (Public Domain). One healthy `.cube` LUT (`gtg_gtg_color_science_desaturator_5beff8.cube`) is trilinearly resampled to `17³` in `presets_library/film/` (two heavy-clipping variants removed).

### HaloLab Original LUT, Sample, Pose & Audio Assets (MIT)
- `presets_library/film/hl_portrait_*.cube` (10 curated portrait `.cube` LUTs)
- `app/assets/presets/video_lut/*.cube` (10 mathematically generated N-Log / HLG / SDR video LUTs, including `09_nlog_warm_hk.cube` and `10_nlog_film_bw.cube`)
- `app/assets/presets/samples/sample_02_portrait.jpg`, `sample_03_night.jpg`, `sample_04_landscape.jpg` (3 original AI-generated MIT test photographs resized to 960×640, ≤ 120 KB each)
- `app/assets/pose_library/pose_library_manifest.json` packs `food_cafe`, `arch_street`, `couple_duo` (90 procedurally generated MIT vector composition guides with spoken coaching tips)
- `app/lib/core/half_press_synth.dart` (6 procedural half-press focus sound synthesizers)
- `rust/crates/z30_audio` built-in procedural mechanical shutter presets

### Optional Local Host Integration (NO bundled third-party code or LUTs)
- `app/lib/core/spektra_host_client.dart` talks to an optional user-hosted local SpektraFilm service over HTTP only; no `andreavolpato/spektrafilm` code or `.cube` LUT files are bundled in `halolab-z30-studio` v0.4.0+.

### Projects Referenced Strictly for Concepts / Protocol Design (NO code copied)
- `WonderLantern/wonder-lantern-z30` (**WLCL 2.0**, `LicenseRef-Wonder-Lantern-Community-2.0` + historical MIT/WLCL 1.0): protocol contract (`0x9FF2~0x9FF6`, `S_EXT_HANDLER`, `0x5047` pose table, `ZYF4` header specification).
- `laoziocean-code/HaloLab-Z30` (**WLCL 2.0**): derivative firmware extensions (`0x9F80~0x9F87` PTP/IP extensions, 64 camera profile slots, 5 GHz STA discovery).
- `mmattes/ptpip`, `libgphoto2` docs, `simeonpilgrim/nikon-firmware-tools`: PTP/IP wire framing reference.
- `RealCaCl2/ZTransfer`, `AchooLuv/NikonLink`, `erdemkosk/apertin`, `crispin81/RapidCulling` (AGPL-3.0), `YCX81/lut-to-np3` (AGPL-3.0-only): **design/UX reference only; zero source code copied.** See [docs/license-audit.md](docs/license-audit.md).

## Non-Affiliation Disclaimer
This project is an independent community tool and is not affiliated with, endorsed by, or supported by Nikon Corporation or the official Wonder Lantern project. Stock firmware files (e.g., `Z_30_0120.bin`) and patched loader binaries (`EG209020.BIN`) are never bundled or distributed in this repository.
