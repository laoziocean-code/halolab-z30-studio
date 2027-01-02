# One-click Windows release builder for HaloLab Z30 Studio
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
if (Test-Path 'D:\devtools\flutter\bin') { $env:Path = 'D:\devtools\flutter\bin;' + $env:Path }
if (Test-Path 'D:\devtools\cargo\bin') {
  $env:RUSTUP_HOME = 'D:\devtools\rustup'
  $env:CARGO_HOME = 'D:\devtools\cargo'
  $env:Path = 'D:\devtools\cargo\bin;' + $env:Path
}
# Hard rule: never emit Cargo build artifacts into the C: worktree.
$env:CARGO_TARGET_DIR = 'D:\devtools\target_portrait'
New-Item -ItemType Directory -Force -Path $env:CARGO_TARGET_DIR | Out-Null
if (-not $env:PUB_CACHE -and (Test-Path 'D:\devtools')) { $env:PUB_CACHE = 'D:\devtools\pub_cache' }

Write-Host '=== [1/5] Rust core tests & release DLL ==='
cargo test --manifest-path "$Root\rust\Cargo.toml" --all-targets
if ($LASTEXITCODE -ne 0) { throw "cargo test failed with exit code $LASTEXITCODE" }
cargo build --manifest-path "$Root\rust\Cargo.toml" -p z30_core_api --release
if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }
$RustTargetDir = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { "$Root\rust\target" }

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

Write-Host '=== [4.5/5] Portrait Darkroom Engine (standalone Rust workspace) ==='
$PortraitManifest = "$Root\engines\portrait\Cargo.toml"
$PortraitExe = 'D:\devtools\target_portrait\release\halolab-portrait-engine.exe'
if (Test-Path $PortraitManifest) {
  $env:CARGO_TARGET_DIR = 'D:\devtools\target_portrait'
  cargo build --offline --manifest-path $PortraitManifest --release
  $portraitExit = $LASTEXITCODE
  if ($portraitExit -ne 0) { throw "portrait engine cargo build failed with exit code $portraitExit" }
  if (-not (Test-Path $PortraitExe)) { throw "portrait engine executable missing: $PortraitExe" }
}

Write-Host '=== [5/5] Assemble portable dist bundle ==='
$OutDir = "$Root\dist\HaloLabZ30Studio"
if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$OutDir\fixtures","$OutDir\manifests","$OutDir\models","$OutDir\engines\portrait","$OutDir\engines\portrait\runtime" | Out-Null
Copy-Item "$BuildRoot\app\build\windows\x64\runner\Release\*" $OutDir -Recurse -Force
Copy-Item "$RustTargetDir\release\z30_core_api.dll" $OutDir -Force
if ($PortraitExe -and (Test-Path $PortraitExe)) {
  Copy-Item $PortraitExe "$OutDir\engines\portrait\halolab-portrait-engine.exe" -Force
}
# Portrait ORT 1.24.4 + DirectML 1.15.4 runtime (isolated from host ORT 1.32.0).
$PortraitRuntimeDir = "$OutDir\engines\portrait\runtime"
$PortraitDmlDll = 'E:\HaloLabModels\runtime\directml\1.15.4\bin\x64-win\DirectML.dll'
$PortraitOrtNative = 'E:\HaloLabModels\runtime\ort_dml\1.24.4\runtimes\win-x64\native'
foreach ($dllPair in @(
  @($PortraitDmlDll, 'DirectML.dll'),
  @("$PortraitOrtNative\onnxruntime.dll", 'onnxruntime.dll'),
  @("$PortraitOrtNative\onnxruntime_providers_shared.dll", 'onnxruntime_providers_shared.dll')
)) {
  if (Test-Path $dllPair[0]) {
    Copy-Item $dllPair[0] (Join-Path $PortraitRuntimeDir $dllPair[1]) -Force
  } else {
    Write-Warning "Portrait runtime DLL missing (skipped): $($dllPair[0])"
  }
}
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
