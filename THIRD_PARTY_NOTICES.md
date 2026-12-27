# Third-Party Notices

HaloLab Z30 Studio is licensed under the MIT License (see [LICENSE](LICENSE)).

## Upstream / Referenced Components

### Miku-Z / z30-direct-isp-tool (MIT)
- Source: `compiler.py` (`EXPEED 6 Direct-ISP RGB65 compiler for Nikon Z30 (C 1.20)`) as included in `wonder-lantern-z30`.
- Copyright (c) 2026 Mikuder
- Copyright (c) 2026 Wonder Lantern Z30 contributors
- License: MIT License (`licenses/Z30-Direct-ISP-Tool-MIT.txt` in upstream repo).
- Used as the clean-room specification / MIT-compatible basis for `rust/crates/z30_lut_yf4` (Direct-ISP 1 KB `MP01`/`HS01`/`RG01` encoder).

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
- License: MIT License. Film emulation `.cube` LUTs are trilinearly resampled to `17³` in `presets_library/film/`.

### slaycamera / luts (CC-BY-4.0)
- Source: `https://github.com/slaycamera/luts`
- Credit: **slay — [slaycamera.com](https://www.slaycamera.com/)**
- License: Creative Commons Attribution 4.0 International (`CC-BY-4.0`). Five original cinematic `.cube` LUTs are trilinearly resampled to `17³` in `presets_library/film/`.

### darkyboys / gtg-color-grading (CC0-1.0)
- Source: `https://github.com/darkyboys/gtg-color-grading`
- License: CC0 1.0 Universal (Public Domain). Three `.cube` LUTs are trilinearly resampled to `17³` in `presets_library/film/`.

### SpektraFilm film LUT bundles (CC-BY-SA-4.0)
- Source: `https://github.com/andreavolpato/spektrafilm`
- Author: Andrea Volpato
- License: Creative Commons Attribution-ShareAlike 4.0 International (`CC-BY-SA-4.0`). The verbatim license text is preserved at `presets_library/licenses/SPEKTRAFILM_LICENSE.txt` and resampling changes are documented in `presets_library/licenses/CHANGELOG.txt`.

### Projects Referenced Strictly for Concepts / Protocol Design (NO code copied)
- `WonderLantern/wonder-lantern-z30` (`LicenseRef-Wonder-Lantern-Community` + MIT modules): protocol contract (`0x9FF2~0x9FF6`, `S_EXT_HANDLER`, `0x5047` pose table, `ZYF4` header specification).
- `mmattes/ptpip`, `libgphoto2` docs, `simeonpilgrim/nikon-firmware-tools`: PTP/IP wire framing reference.
- `RealCaCl2/ZTransfer`, `AchooLuv/NikonLink`, `erdemkosk/apertin`, `crispin81/RapidCulling` (AGPL-3.0), `YCX81/lut-to-np3` (AGPL-3.0-only): **design/UX reference only; zero source code copied.** See [docs/license-audit.md](docs/license-audit.md).

## Non-Affiliation Disclaimer
This project is an independent community tool and is not affiliated with, endorsed by, or supported by Nikon Corporation. Stock firmware files (e.g., `Z_30_0120.bin`) are never bundled or distributed in this repository.
