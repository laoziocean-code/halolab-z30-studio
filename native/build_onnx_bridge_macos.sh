#!/usr/bin/env bash
# Builds libz30_onnx_eye.dylib for macOS (arm64 by default; set HALOLAB_MACOS_ARCH=x86_64 for Intel).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCH="${HALOLAB_MACOS_ARCH:-arm64}"
ORT_ROOT="${HALOLAB_MACOS_ORT_DIR:?Set HALOLAB_MACOS_ORT_DIR to extracted onnxruntime-osx-* directory}"
OUT_DIR="${REPO_ROOT}/native/build"
SRC="${REPO_ROOT}/native/z30_onnx_eye.cpp"

mkdir -p "${OUT_DIR}"

ORT_LIB_DIR="${ORT_ROOT}/lib"
ORT_DYLIB="$(find "${ORT_LIB_DIR}" -maxdepth 1 -name 'libonnxruntime*.dylib' ! -type l | head -n 1)"
if [[ -z "${ORT_DYLIB}" ]]; then
  ORT_DYLIB="${ORT_LIB_DIR}/libonnxruntime.dylib"
fi
if [[ ! -f "${ORT_DYLIB}" ]]; then
  echo "ERROR: libonnxruntime.dylib not found under ${ORT_LIB_DIR}" >&2
  exit 1
fi

cp -f "${ORT_DYLIB}" "${OUT_DIR}/libonnxruntime.dylib"
chmod 755 "${OUT_DIR}/libonnxruntime.dylib"
install_name_tool -id "@rpath/libonnxruntime.dylib" "${OUT_DIR}/libonnxruntime.dylib"

clang++ -std=c++17 -O2 -fPIC -fvisibility=hidden \
  -arch "${ARCH}" -mmacosx-version-min=13.0 \
  -dynamiclib \
  -I"${ORT_ROOT}/include" \
  "${SRC}" \
  -L"${OUT_DIR}" -lonnxruntime \
  -Wl,-install_name,@rpath/libz30_onnx_eye.dylib \
  -Wl,-rpath,@loader_path \
  -o "${OUT_DIR}/libz30_onnx_eye.dylib"

# Normalize any versioned libonnxruntime reference to @loader_path/libonnxruntime.dylib
for dep in $(otool -L "${OUT_DIR}/libz30_onnx_eye.dylib" | awk 'NR>1 {print $1}' | grep 'libonnxruntime' || true); do
  install_name_tool -change "${dep}" "@loader_path/libonnxruntime.dylib" "${OUT_DIR}/libz30_onnx_eye.dylib"
done

echo "=== Built ${OUT_DIR}/libz30_onnx_eye.dylib (${ARCH}) ==="
otool -L "${OUT_DIR}/libz30_onnx_eye.dylib"
