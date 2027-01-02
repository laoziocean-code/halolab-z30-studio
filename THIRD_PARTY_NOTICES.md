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
- Source: `https://github.com/opencv/opencv_zoo` (`models/face_detection_yunet/`).
- License: the model directory ships its own `models/face_detection_yunet/LICENSE` — **MIT License**, `Copyright (c) 2020 Shiqi Yu <shiqi.yu@gmail.com>` (verified 2027-01-01). The repository-level `opencv/opencv_zoo` `LICENSE` is Apache-2.0 and covers the zoo tooling, not this model file.
- Upstream training repository `ShiqiYu/libfacedetection.train` exposes no GitHub-detected license field; redistribution of `face_detection_yunet_2023mar.onnx` is governed by the MIT `LICENSE` bundled in the `opencv_zoo` model directory.
- Used via local ONNX Runtime for offline face detection & 5-point landmarks in Darkroom Culling.

### PINTO0309 / OCEC (`ocec_s.onnx`, MIT)
- Source: `https://github.com/PINTO0309/OCEC`
- License: MIT License. Used via local ONNX Runtime for offline open/closed eye state estimation.

### Idealo / NIMA MobileNet Aesthetic (`nima_mobilenet_aesthetic.onnx`, Apache-2.0)
- Source: `https://github.com/idealo/image-quality-assessment` (ONNX export: `https://huggingface.co/cromsc/nima-mobilenet-aesthetic`)
- License: Apache License 2.0. Used via local ONNX Runtime for offline aesthetic score pre-screening (AVA 1..10 distribution).

### LaMa Inpainting (`lama_fp32.onnx`, Apache-2.0) and Places2 Attribution (CC BY 4.0)
- Model source: `https://huggingface.co/Carve/LaMa-ONNX` (`lama_fp32.onnx`, fixed 512×512 input, opset 17), a port of big-LaMa (`https://github.com/advimman/lama`, export implementation `https://github.com/Carve-Photos/lama`).
- License: Apache License 2.0 (`license: apache-2.0` on the model card; original LaMa repository LICENSE). SHA-256 `1FAEF5301D78DB7DDA502FE59966957EC4B79DD64E16F03ED96913C7A4EB68D6`, size 208,044,816 bytes.
- Training dataset attribution: **Places2** dataset, MIT CSAIL (`http://places2.csail.mit.edu/`), attributed under **Creative Commons Attribution 4.0 International (CC BY 4.0)** (`https://creativecommons.org/licenses/by/4.0/`).
- Local deployment: placed by the user at `E:\HaloLabModels\portrait\lama_fp32.onnx` (`required: false` in `manifest.json`); weights are never committed to git. Loaded lazily on first Remove execution only; classic Patch never loads it.
- MI-GAN note: although Picsart's MI-GAN code repository is MIT, its official README states pretrained weights are excluded from MIT and restricted by NVIDIA StyleGAN2 (research/evaluation non-commercial) and Co-Mod-GAN terms. HaloLab therefore does not bundle or use MI-GAN weights and selects LaMa (Apache-2.0) for commercial-compatible MIT distribution.

### Rayon (`rayon` 1.12.0, MIT OR Apache-2.0)
- Source: `https://github.com/rayon-rs/rayon` (`Cargo.lock` records `rayon 1.12.0` and `rayon-core 1.13.0`).
- License: dual-licensed MIT or Apache-2.0. Used for bounded parallel portrait band rendering and TIFF strip compression (maximum 4 in-flight strips, ordered atomic output).

### Microsoft ONNX Runtime (`onnxruntime.dll`, MIT)
- Source: `https://github.com/microsoft/onnxruntime`
- License: MIT License. Dynamically loaded C runtime for offline model inference.

### Symphonia (`symphonia`, MPL-2.0)
- Source: `https://github.com/pdeljanov/Symphonia`
- License: Mozilla Public License 2.0 (`MPL-2.0`). Pure-Rust media decoding library used in `rust/crates/z30_audio` for WAV/MP3/FLAC/OGG/M4A shutter sound import without bundling FFmpeg.

### rawler (`rawler` 0.8.0, LGPL-2.1-only)
- Source: `https://github.com/dnglab/dnglab` (`rawler` crate, version `0.8.0`, declared as `license = "LGPL-2.1"`).
- License: GNU Lesser General Public License v2.1 only (`LGPL-2.1-only`). Used in `rust/crates/z30_raw_cull` for reading Nikon NEF/RAW metadata and embedded previews inside the native core library (`z30_core_api.dll` / `libz30_core_api.so`).
- Compliance & relinking obligation: The Flutter UI communicates with `z30_core_api` via a dynamic library boundary (Dart FFI) rather than statically merging `rawler` into the MIT-licensed Dart/Flutter application code. End users retain the right to replace or relink the dynamically loaded library containing `rawler` with a modified LGPL-2.1-compatible version. Corresponding unmodified upstream source code for `rawler 0.8.0` is available from `https://github.com/dnglab/dnglab` and `https://crates.io/crates/rawler/0.8.0`. This project does not restrict reverse engineering for debugging modifications to the LGPL-2.1 component.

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
- `app/lib/core/spektra_host_client.dart` talks to an optional user-hosted local Spektra Studio native host (`spektralab-host.exe`) strictly over **stdio binary-frame RPC** — `[u32 LE headerLen][u32 LE payloadLen][UTF-8 JSON header][raw payload]` as implemented by `encodeSpektraFrame` / `SpektraFrameDecoder`, **not HTTP**. No `andreavolpato/spektrafilm` code or `.cube` LUT files are bundled in `halolab-z30-studio` v0.4.0+.

### Projects Referenced Strictly for Concepts / Protocol Design (NO code copied)
- `WonderLantern/wonder-lantern-z30` (**WLCL 2.0**, `LicenseRef-Wonder-Lantern-Community-2.0` + historical MIT/WLCL 1.0): protocol contract (`0x9FF2~0x9FF6`, `S_EXT_HANDLER`, `0x5047` pose table, `ZYF4` header specification).
- `laoziocean-code/HaloLab-Z30` (**WLCL 2.0**): derivative firmware extensions (`0x9F80~0x9F87` PTP/IP extensions, 64 camera profile slots, 5 GHz STA discovery).
- `mmattes/ptpip`, `libgphoto2` docs, `simeonpilgrim/nikon-firmware-tools`: PTP/IP wire framing reference.
- `RealCaCl2/ZTransfer`, `AchooLuv/NikonLink`, `erdemkosk/apertin`, `crispin81/RapidCulling` (AGPL-3.0), `crispin81/RapidOne` (AGPL-3.0-only), `crispin81/RapidRetouch` (AGPL-3.0-only), `microsoft/MoGe` / MoGe-2 (CC BY-NC-SA 4.0, strictly prohibited for bundling or commercial/derived code), `YCX81/lut-to-np3` (AGPL-3.0-only): **design/UX reference only; zero source code or weights copied.** See [docs/license-audit.md](docs/license-audit.md).

## Portrait Darkroom (HaloLab Portrait Darkroom) — Reference & Model Compliance

> Scope: the Windows-only `halolab-portrait-engine.exe` (clean-room MIT workspace `engines/portrait/`). Code repositories, model weights and training datasets are audited separately; no weights or runtime DLLs are committed to this repository (user-provided under `E:\HaloLabModels\portrait`).

### Explicitly prohibited (no code, no weights, no derivatives)
- `crispin81/RapidOne` — **AGPL-3.0-only** (Copyright Chris Cork, `README.md` `## Licence`). Design/UX reference only.
- `crispin81/RapidRetouch` — **AGPL-3.0-only** (default branch `master` carries `LICENSE`). Design/UX reference only.
- `MoGe-2` pretrained weights (`Ruicheng/moge-2-vits-normal`, `moge-2-vitb-normal`, `moge-2-vitl-normal` and their `-onnx` exports; `microsoft/MoGe` repo license metadata `Other`) — **CC BY-NC-SA 4.0** per the HuggingFace model card (`license: cc-by-nc-sa-4.0`, non-commercial). Prohibited. Third-party mirrors tagging `license:mit` are unauthorized re-uploads and confer no rights.
- `clarity_unet_disp.bin` / `clarity_unet_ref.bin` (only found in `crispin81/RapidOne` `src-tauri/models/`) — AGPL-derived in-house weights with unverifiable provenance (reportedly trained on Lightroom renders); prohibited.
- `Depth Anything V2` Base / Large / Giant — **CC-BY-NC-4.0**; prohibited (only `Small` is Apache-2.0).
- Face-parsing models trained on `CelebAMask-HQ` (non-commercial research license) or `FFHQ-Retouch` (FFHQ images are CC BY-NC-SA 4.0) — commercial grey zone; prohibited.

### Whitelisted candidates (MIT / Apache-2.0 compatible)
- `opencv_zoo` YuNet `face_detection_yunet_2023mar.onnx` — MIT (model directory `LICENSE`), already bundled.
- `PINTO0309/OCEC` `ocec_s.onnx` — MIT, already bundled.
- `google-ai-edge/mediapipe` **Face Landmarker** (478 landmarks, `.task` bundle) — Apache-2.0 (Apache-2.0 mirrors such as `litert-community/MediaPipe-FaceLandmarker`); any ONNX conversion must retain the Apache-2.0 notice.
- **Active M2b Face Landmarker 478 ONNX**: `face_landmarks_478.onnx` (4,921,016 B, SHA-256 `3CDFB2D9D9B3CFEA1420E399E4A580B020083F91440CA68D3682BD0F2626A2E3`), Apache-2.0 (© Google, converted from official MediaPipe `face_landmarker.task` via tf2onnx opset 13 by `t9749/mediapipe-face-landmarker-onnx`, pinned commit `5c3cc92b90fee044d05504404ed52983b3fd8eab`, upstream `https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker`). Input `input_12` float32 NHWC `[1,256,256,3]` RGB `[0,1]`; outputs `Identity` `[1,1,1,1434]` (478×xyz crop pixels), `Identity_1` `[1,1,1]` face-presence logit, `Identity_2` `[1]`. Stored only on `E:\HaloLabModels\portrait\` (never committed to git).
- `MediaPipe Selfie Multiclass 256` (`selfie_multiclass_256x256.tflite` 15.6 MB / Apache-2.0 ONNX export 15.7 MB) — Apache-2.0; 6-class background/hair/body-skin/face-skin/clothes/other segmentation.
- `MediaPipe Hand Landmarker` / `Pose Landmarker` — Apache-2.0 (neck and hand region guidance).
- `ZhengPeng7/BiRefNet` `BiRefNet_lite` (ONNX fp16 109 MB) — MIT; `BiRefNet_HR` also MIT but 424 MB fp32 and high VRAM risk on 6 GB cards.
- `advimman/lama` / `Carve/LaMa-ONNX` (`lama_fp32.onnx` 198 MB) — Apache-2.0; **Places2 training data is CC BY 4.0 and requires attribution**.
- `Picsart-AI-Research/MI-GAN` — code repository MIT only; **pretrained weights are NOT covered by MIT** (restricted by NVIDIA StyleGAN2 non-commercial research/evaluation and Co-Mod-GAN terms). MI-GAN weights are prohibited / not bundled / not used; LaMa is used instead (see LaMa section above).
- `depth-anything/Depth-Anything-V2-Small-hf` — Apache-2.0 (replaces MoGe-2 depth for relight/backdrop).
- `microsoft/onnxruntime` — MIT; `Microsoft.AI.DirectML` 1.15.4 runtime — Microsoft DirectML license (`LICENSE.txt` permits redistribution inside applications; `LICENSE-CODE.txt` is MIT). Runtime DLLs are downloaded by the user, never committed.

## Non-Affiliation Disclaimer
This project is an independent community tool and is not affiliated with, endorsed by, or supported by Nikon Corporation or the official Wonder Lantern project. Stock firmware files (e.g., `Z_30_0120.bin`) and patched loader binaries (`EG209020.BIN`) are never bundled or distributed in this repository.
