#!/usr/bin/env bash
# One-click macOS Apple Silicon (arm64) release builder & verifier for HaloLab Z30 Studio.
# Produces an unsandboxed, ad-hoc signed open-source DMG with:
#   - Flutter macOS desktop app (HaloLab Z30 Studio.app)
#   - Rust core FFI library (libz30_core_api.dylib)
#   - Local ONNX culling bridge (libz30_onnx_eye.dylib + libonnxruntime.dylib + YuNet/OCEC/NIMA)
#   - Standalone Portrait Darkroom engine (halolab-portrait-engine with CoreML/CPU ORT bridge)
#
# Optional env overrides:
#   HALOLAB_MACOS_ARCH=arm64|x86_64    (default: arm64)
#   HALOLAB_MACOS_ORT_VERSION=1.22.0   (default: 1.22.0)
#   HALOLAB_MACOS_ORT_DIR=<path>       (skip downloading ORT if provided)
#   HALOLAB_PORTRAIT_MODELS=<path>     (optional dir containing full 6/6 portrait ONNX models)
#   HALOLAB_SKIP_DMG=1                 (skip DMG creation for CI compile/smoke-only runs)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${HALOLAB_MACOS_ARCH:-arm64}"
if [[ "${ARCH}" == "x86_64" ]]; then
  RUST_TARGET="x86_64-apple-darwin"
  ORT_ARCH="x86_64"
else
  ARCH="arm64"
  RUST_TARGET="aarch64-apple-darwin"
  ORT_ARCH="arm64"
fi

ORT_VERSION="${HALOLAB_MACOS_ORT_VERSION:-1.22.0}"
ORT_CACHE_DIR="${ROOT}/.build_cache/ort"
mkdir -p "${ORT_CACHE_DIR}"

if [[ -n "${HALOLAB_MACOS_ORT_DIR:-}" && -d "${HALOLAB_MACOS_ORT_DIR}" ]]; then
  ORT_DIR="${HALOLAB_MACOS_ORT_DIR}"
else
  ORT_DIR="${ORT_CACHE_DIR}/onnxruntime-osx-${ORT_ARCH}-${ORT_VERSION}"
  if [[ ! -d "${ORT_DIR}/lib" ]]; then
    TGZ="${ORT_CACHE_DIR}/onnxruntime-osx-${ORT_ARCH}-${ORT_VERSION}.tgz"
    URL="https://github.com/microsoft/onnxruntime/releases/download/v${ORT_VERSION}/onnxruntime-osx-${ORT_ARCH}-${ORT_VERSION}.tgz"
    echo "=== Downloading ONNX Runtime ${ORT_VERSION} (osx-${ORT_ARCH}) ==="
    curl -fSL --retry 3 -o "${TGZ}" "${URL}"
    tar -xzf "${TGZ}" -C "${ORT_CACHE_DIR}"
    rm -f "${TGZ}"
  fi
fi

export HALOLAB_MACOS_ARCH="${ARCH}"
export HALOLAB_MACOS_ORT_DIR="${ORT_DIR}"
export HALOLAB_ORT_INCLUDE="${ORT_DIR}/include"
export MACOSX_DEPLOYMENT_TARGET=13.0

APP_VERSION="$(awk '/^version:/ {print $2}' "${ROOT}/app/pubspec.yaml" | cut -d'+' -f1 | tr -d '\r')"
APP_VERSION="${APP_VERSION:-0.5.4}"

echo "=== [1/7] Rust core tests & libz30_core_api.dylib (${RUST_TARGET}) ==="
rustup target add "${RUST_TARGET}" >/dev/null 2>&1 || true
cargo test --manifest-path "${ROOT}/rust/Cargo.toml" --all-targets
cargo build --manifest-path "${ROOT}/rust/Cargo.toml" -p z30_core_api --release --target "${RUST_TARGET}"
CORE_DYLIB="${ROOT}/rust/target/${RUST_TARGET}/release/libz30_core_api.dylib"
install_name_tool -id "@rpath/libz30_core_api.dylib" "${CORE_DYLIB}"

echo "=== [2/7] MIT ONNX culling bridge (libz30_onnx_eye.dylib) ==="
bash "${ROOT}/native/build_onnx_bridge_macos.sh"
ONNX_EYE_DYLIB="${ROOT}/native/build/libz30_onnx_eye.dylib"
ORT_DYLIB="${ROOT}/native/build/libonnxruntime.dylib"

echo "=== [3/7] Portrait Darkroom Engine (halolab-portrait-engine, CoreML/CPU ORT bridge mandatory) ==="
export HALOLAB_REQUIRE_ORT_BRIDGE=1
cargo test --manifest-path "${ROOT}/engines/portrait/Cargo.toml" --bins
cargo build --manifest-path "${ROOT}/engines/portrait/Cargo.toml" --release --target "${RUST_TARGET}"
PORTRAIT_BIN="${ROOT}/engines/portrait/target/${RUST_TARGET}/release/halolab-portrait-engine"
chmod +x "${PORTRAIT_BIN}"

echo "=== [4/7] Dart package tests & Flutter macOS Release build ==="
(cd "${ROOT}/packages/z30_ptpip" && dart pub get && dart test)
(cd "${ROOT}/packages/z30_sd_card" && dart pub get && dart test)
(cd "${ROOT}/app" && flutter pub get && flutter build macos --release)

APP_SRC="$(find "${ROOT}/app/build/macos/Build/Products/Release" -maxdepth 1 -name '*.app' | head -n 1)"
if [[ -z "${APP_SRC}" || ! -d "${APP_SRC}" ]]; then
  echo "ERROR: Built .app bundle not found under app/build/macos/Build/Products/Release" >&2
  exit 1
fi

echo "=== [5/7] Assemble HaloLab Z30 Studio.app bundle ==="
DIST_ROOT="${ROOT}/dist/macos_${ARCH}"
APP_DST="${DIST_ROOT}/HaloLab Z30 Studio.app"
rm -rf "${DIST_ROOT}"
mkdir -p "${DIST_ROOT}"
cp -R "${APP_SRC}" "${APP_DST}"

FW_DIR="${APP_DST}/Contents/Frameworks"
MACOS_DIR="${APP_DST}/Contents/MacOS"
RES_DIR="${APP_DST}/Contents/Resources"
mkdir -p "${FW_DIR}" "${RES_DIR}/models" "${RES_DIR}/fixtures" "${RES_DIR}/manifests" "${RES_DIR}/licenses"

cp -f "${CORE_DYLIB}" "${FW_DIR}/libz30_core_api.dylib"
cp -f "${ONNX_EYE_DYLIB}" "${FW_DIR}/libz30_onnx_eye.dylib"
cp -f "${ORT_DYLIB}" "${FW_DIR}/libonnxruntime.dylib"
cp -f "${PORTRAIT_BIN}" "${MACOS_DIR}/halolab-portrait-engine"
chmod 755 "${FW_DIR}/libz30_core_api.dylib" "${FW_DIR}/libz30_onnx_eye.dylib" "${FW_DIR}/libonnxruntime.dylib" "${MACOS_DIR}/halolab-portrait-engine"

# Built-in MIT/Apache-2.0 culling models (YuNet + OCEC-S + NIMA)
if [[ -d "${ROOT}/models" ]]; then
  cp -f "${ROOT}/models/"*.onnx "${RES_DIR}/models/" || true
fi

# Optional full 6/6 portrait models when provided
if [[ -n "${HALOLAB_PORTRAIT_MODELS:-}" && -d "${HALOLAB_PORTRAIT_MODELS}" ]]; then
  mkdir -p "${RES_DIR}/models/portrait"
  cp -R "${HALOLAB_PORTRAIT_MODELS}/." "${RES_DIR}/models/portrait/"
fi

# Shared assets, fixtures, docs & legal compliance notices
if [[ -d "${ROOT}/app/assets/presets_library" ]]; then
  cp -R "${ROOT}/app/assets/presets_library" "${RES_DIR}/presets_library"
elif [[ -d "${ROOT}/presets_library" ]]; then
  cp -R "${ROOT}/presets_library" "${RES_DIR}/presets_library"
fi
if [[ -d "${ROOT}/pose_library" ]]; then
  cp -R "${ROOT}/pose_library" "${RES_DIR}/pose_library"
fi
cp -f "${ROOT}/fixtures/golden_pose_table.bin" "${RES_DIR}/fixtures/"
cp -f "${ROOT}/fixtures/golden_vectors.json" "${RES_DIR}/fixtures/"
cp -f "${ROOT}/manifests/sample-catalog.json" "${RES_DIR}/manifests/"
cp -f "${ROOT}/docs/使用指南.md" "${RES_DIR}/使用指南.md"
cp -f "${ROOT}/LICENSE" "${RES_DIR}/LICENSE"
cp -f "${ROOT}/THIRD_PARTY_NOTICES.md" "${RES_DIR}/THIRD_PARTY_NOTICES.md"
[[ -f "${ROOT}/docs/LGPL-2.1-COMPLIANCE.md" ]] && cp -f "${ROOT}/docs/LGPL-2.1-COMPLIANCE.md" "${RES_DIR}/LGPL-2.1-COMPLIANCE.md"
[[ -f "${ORT_DIR}/LICENSE" ]] && cp -f "${ORT_DIR}/LICENSE" "${RES_DIR}/licenses/ORT-${ORT_VERSION}-LICENSE.txt"
[[ -f "${ORT_DIR}/ThirdPartyNotices.txt" ]] && cp -f "${ORT_DIR}/ThirdPartyNotices.txt" "${RES_DIR}/licenses/ORT-${ORT_VERSION}-ThirdPartyNotices.txt"

# Re-sign inside-out with ad-hoc signature so Apple Silicon never SIGKILLs modified Mach-O binaries
# and dylibs never receive app entitlements (keeps `codesign --verify --deep --strict` clean).
echo "=== Ad-hoc signing assembled bundle (inside-out) ==="
for dylib in "${FW_DIR}"/*.dylib; do
  [[ -f "${dylib}" ]] && codesign --force --sign - "${dylib}"
done
for fw in "${FW_DIR}"/*.framework; do
  [[ -d "${fw}" ]] && codesign --force --sign - "${fw}"
done
codesign --force --sign - --entitlements "${ROOT}/app/macos/Runner/Release.entitlements" "${MACOS_DIR}/halolab-portrait-engine"
codesign --force --sign - --entitlements "${ROOT}/app/macos/Runner/Release.entitlements" "${APP_DST}"

echo "=== [6/7] End-to-end macOS bundle verification & real inference smoke tests ==="
python3 "${ROOT}/scripts/verify_macos_bundle.py" --app "${APP_DST}" --arch "${ARCH}"

if [[ "${HALOLAB_SKIP_DMG:-0}" == "1" ]]; then
  echo "BUILD_DONE (DMG skipped): ${APP_DST}"
  exit 0
fi

echo "=== [7/7] Create distributable DMG with Gatekeeper guidance ==="
DMG_STAGE="${DIST_ROOT}/dmg_stage"
rm -rf "${DMG_STAGE}"
mkdir -p "${DMG_STAGE}"
cp -R "${APP_DST}" "${DMG_STAGE}/HaloLab Z30 Studio.app"
ln -s /Applications "${DMG_STAGE}/Applications"

cat > "${DMG_STAGE}/首次打开放行说明.txt" <<'EOF'
HaloLab Z30 Studio (macOS 开源免公证版本 · MIT License)
========================================================

本软件永久免费开源、零账号、无后端，因未购买 Apple 付费开发者公证，首次在 macOS 上打开时系统可能提示「无法验证开发者」或「已损坏，无法打开」。

【放行方法（任选其一，仅首次需要）】

方法 1 · 一行终端命令（最推荐）：
1. 先将「HaloLab Z30 Studio.app」拖入「Applications（应用程序）」文件夹。
2. 打开「终端 (Terminal)」，粘贴并回车执行：
   xattr -cr "/Applications/HaloLab Z30 Studio.app"
3. 此后双击图标即可正常启动。

方法 2 · 系统设置放行：
1. 拖入「应用程序」并尝试双击一次。
2. 打开「系统设置 → 隐私与安全性」，拉到底部找到 HaloLab Z30 Studio，点击「仍要打开」。

【人像暗房大模型（可选）】
- 本地 4 层漏斗 AI 筛图（YuNet 人脸 + OCEC-S 闭眼 + NIMA 审美）已随包内置，开箱即用。
- 如需使用完整人像暗房 6 合 1 精修模型，可将模型放入：
  ~/Library/Application Support/HaloLabZ30Studio/models/portrait/
  或在「人像暗房」页面顶部点击目录选择器直接指定模型文件夹。

【反馈排障】
如遇连机、读卡器或推理异常，请点击左下角「运行日志 → 复制诊断报告」，将报告粘贴至 GitHub Issue 或群聊即可秒定位。
EOF

DMG_OUT="${ROOT}/dist/HaloLab-Z30-Studio-v${APP_VERSION}-macOS-${ARCH}.dmg"
rm -f "${DMG_OUT}"
hdiutil create -volname "HaloLab Z30 Studio ${APP_VERSION}" \
  -srcfolder "${DMG_STAGE}" \
  -ov -format UDZO -imagekey zlib-level=9 \
  "${DMG_OUT}"

shasum -a 256 "${DMG_OUT}"
echo "BUILD_DONE: ${DMG_OUT}"
