# One-click Windows release builder for HaloLab Z30 Studio
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
if (Test-Path 'D:\devtools\flutter\bin') { $env:Path = 'D:\devtools\flutter\bin;' + $env:Path }
if (Test-Path 'D:\devtools\cargo\bin') {
  $env:RUSTUP_HOME = 'D:\devtools\rustup'
  $env:CARGO_HOME = 'D:\devtools\cargo'
  $env:Path = 'D:\devtools\cargo\bin;' + $env:Path
}

Write-Host '=== [1/5] Rust core tests & release DLL ==='
cargo test --manifest-path "$Root\rust\Cargo.toml" --all-targets
if ($LASTEXITCODE -ne 0) { throw "cargo test failed with exit code $LASTEXITCODE" }
cargo build --manifest-path "$Root\rust\Cargo.toml" -p z30_core_api --release
if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }

Write-Host '=== [2/5] MIT ONNX eye-state bridge DLL ==='
$OrtLibDir = 'D:\devtools\ort\onnxruntime-win-x64-1.32.0\lib'
if ((Test-Path "$Root\native\build_onnx_bridge.ps1") -and (Test-Path "$OrtLibDir\onnxruntime.lib")) {
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$Root\native\build_onnx_bridge.ps1"
}

Write-Host '=== [3/5] Dart package tests ==='
Push-Location "$Root\packages\z30_ptpip"; dart test; Pop-Location
Push-Location "$Root\packages\z30_sd_card"; dart test; Pop-Location

Write-Host '=== [4/5] Flutter Windows release build (via ASCII junction) ==='
$BuildRoot = $Root
if ($Root -match '[^\x00-\x7F]') {
  $Link = 'D:\devtools\halolab_studio_link'
  if (-not (Test-Path $Link)) {
    cmd.exe /c "mklink /J `"$Link`" `"$Root`"" | Out-Null
  }
  $BuildRoot = $Link
}
Push-Location "$BuildRoot\app"
flutter pub get
flutter build windows --release
Pop-Location
if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed with exit code $LASTEXITCODE" }

Write-Host '=== [5/5] Assemble portable dist bundle ==='
$OutDir = "$Root\dist\HaloLabZ30Studio"
if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$OutDir\fixtures","$OutDir\manifests","$OutDir\models" | Out-Null
Copy-Item "$BuildRoot\app\build\windows\x64\runner\Release\*" $OutDir -Recurse -Force
Copy-Item "$Root\rust\target\release\z30_core_api.dll" $OutDir -Force
if (Test-Path "$Root\native\build\z30_onnx_eye.dll") {
  Copy-Item "$Root\native\build\z30_onnx_eye.dll" $OutDir -Force
}
if (Test-Path "$OrtLibDir\onnxruntime.dll") {
  Copy-Item "$OrtLibDir\onnxruntime.dll" $OutDir -Force
}
if (Test-Path "$OrtLibDir\onnxruntime_providers_shared.dll") {
  Copy-Item "$OrtLibDir\onnxruntime_providers_shared.dll" $OutDir -Force
}
if (Test-Path "$Root\models") {
  Copy-Item "$Root\models\*.onnx" "$OutDir\models\" -Force -ErrorAction SilentlyContinue
}
if (Test-Path "$Root\app\assets\presets_library") {
  Copy-Item "$Root\app\assets\presets_library" "$OutDir\presets_library" -Recurse -Force
} elseif (Test-Path "$Root\presets_library") {
  Copy-Item "$Root\presets_library" "$OutDir\presets_library" -Recurse -Force
}
if (Test-Path "$Root\pose_library") {
  Copy-Item "$Root\pose_library" "$OutDir\pose_library" -Recurse -Force
}
Copy-Item "$Root\fixtures\golden_pose_table.bin" "$OutDir\fixtures\" -Force
Copy-Item "$Root\fixtures\golden_vectors.json" "$OutDir\fixtures\" -Force
Copy-Item "$Root\manifests\sample-catalog.json" "$OutDir\manifests\" -Force
Copy-Item "$Root\docs\使用指南.md" "$OutDir\使用指南.md" -Force

Write-Host "BUILD_DONE: $OutDir\halolab_z30_studio.exe"
