# One-click Windows release builder for HaloLab Studio / Z30 Studio
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
if (Test-Path 'D:\devtools\flutter\bin') { $env:Path = 'D:\devtools\flutter\bin;' + $env:Path }
if (Test-Path 'D:\devtools\cargo\bin') {
  $env:RUSTUP_HOME = 'D:\devtools\rustup'
  $env:CARGO_HOME = 'D:\devtools\cargo'
  $env:Path = 'D:\devtools\cargo\bin;' + $env:Path
}
if (-not $env:PUB_CACHE -and (Test-Path 'D:\devtools')) { $env:PUB_CACHE = 'D:\devtools\pub_cache' }

$RustTargetDir = if ($env:HALOLAB_RUST_TARGET_DIR) { $env:HALOLAB_RUST_TARGET_DIR } elseif (Test-Path 'D:\devtools') { 'D:\devtools\target_rust' } else { "$Root\rust\target" }
$PortraitTargetDir = if ($env:HALOLAB_PORTRAIT_TARGET_DIR) { $env:HALOLAB_PORTRAIT_TARGET_DIR } elseif (Test-Path 'D:\devtools') { 'D:\devtools\target_portrait' } else { "$Root\engines\portrait\target" }
New-Item -ItemType Directory -Force -Path $RustTargetDir, $PortraitTargetDir | Out-Null

Write-Host '=== [1/5] Rust core tests & release DLL ==='
$env:CARGO_TARGET_DIR = $RustTargetDir
cargo test --manifest-path "$Root\rust\Cargo.toml" --all-targets
if ($LASTEXITCODE -ne 0) { throw "cargo test failed with exit code $LASTEXITCODE" }
cargo build --manifest-path "$Root\rust\Cargo.toml" -p z30_core_api --release
if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }

Write-Host '=== [2/5] MIT ONNX eye-state bridge DLL ==='
$OrtHostRoot = if ($env:HALOLAB_HOST_ORT_DIR) { $env:HALOLAB_HOST_ORT_DIR } else { 'D:\devtools\ort\onnxruntime-win-x64-1.32.0' }
$OrtLibDir = "$OrtHostRoot\lib"
if ((Test-Path "$Root\native\build_onnx_bridge.ps1") -and (Test-Path "$OrtLibDir\onnxruntime.lib")) {
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$Root\native\build_onnx_bridge.ps1"
}

Write-Host '=== [3/5] Dart package tests ==='
Push-Location "$Root\packages\z30_ptpip"; dart test; Pop-Location
if ($LASTEXITCODE -ne 0) { throw "z30_ptpip dart test failed" }
Push-Location "$Root\packages\z30_sd_card"; dart test; Pop-Location
if ($LASTEXITCODE -ne 0) { throw "z30_sd_card dart test failed" }

Write-Host '=== [4/5] Flutter Windows release build (via verified ASCII junction) ==='
$BuildRoot = $Root
if ($Root -match '[^\x00-\x7F]') {
  $Link = if ($env:HALOLAB_ASCII_JUNCTION) { $env:HALOLAB_ASCII_JUNCTION } else { 'D:\devtools\halolab_studio_link' }
  if (Test-Path $Link) {
    $linkItem = Get-Item -LiteralPath $Link -Force
    $targetNow = ($linkItem.Target | Select-Object -First 1)
    if ($targetNow -ne $Root) {
      cmd.exe /c "rmdir `"$Link`"" | Out-Null
    }
  }
  if (-not (Test-Path $Link)) {
    cmd.exe /c "mklink /J `"$Link`" `"$Root`"" | Out-Null
  }
  $BuildRoot = $Link
}
Push-Location "$BuildRoot\app"
flutter pub get
flutter build windows --release
$flutterExit = $LASTEXITCODE
Pop-Location
if ($flutterExit -ne 0) { throw "flutter build windows failed with exit code $flutterExit" }

Write-Host '=== [4.5/5] Portrait Darkroom Engine (standalone Rust workspace, ORT bridge mandatory) ==='
$PortraitManifest = "$Root\engines\portrait\Cargo.toml"
$PortraitExe = "$PortraitTargetDir\release\halolab-portrait-engine.exe"
if (Test-Path $PortraitManifest) {
  $env:CARGO_TARGET_DIR = $PortraitTargetDir
  $env:HALOLAB_REQUIRE_ORT_BRIDGE = '1'
  cargo build --offline --manifest-path $PortraitManifest --release
  $portraitExit = $LASTEXITCODE
  if ($portraitExit -ne 0) { throw "portrait engine cargo build failed with exit code $portraitExit" }
  if (-not (Test-Path $PortraitExe)) { throw "portrait engine executable missing: $PortraitExe" }
}

Write-Host '=== [5/5] Assemble portable dist bundle (with full 6/6 portrait models & licenses) ==='
Get-Process -Name 'halolab_z30_studio','halolab-portrait-engine' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 400
$OutDir = "$Root\dist\HaloLabZ30Studio"
if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path "$OutDir\fixtures","$OutDir\manifests","$OutDir\models","$OutDir\models\portrait","$OutDir\engines\portrait","$OutDir\engines\portrait\runtime","$OutDir\licenses" | Out-Null
Copy-Item "$BuildRoot\app\build\windows\x64\runner\Release\*" $OutDir -Recurse -Force
Copy-Item "$RustTargetDir\release\z30_core_api.dll" $OutDir -Force
Copy-Item $PortraitExe "$OutDir\engines\portrait\halolab-portrait-engine.exe" -Force

# Portrait ORT 1.24.4 + DirectML 1.15.4 runtime (mandatory, isolated from host ORT 1.32.0).
$PortraitRuntimeDir = "$OutDir\engines\portrait\runtime"
$DmlRoot = if ($env:HALOLAB_PORTRAIT_DML_DIR) { $env:HALOLAB_PORTRAIT_DML_DIR } else { 'E:\HaloLabModels\runtime\directml\1.15.4' }
$OrtDmlRoot = if ($env:HALOLAB_PORTRAIT_ORT_DIR) { $env:HALOLAB_PORTRAIT_ORT_DIR } else { 'E:\HaloLabModels\runtime\ort_dml\1.24.4' }
$PortraitDmlDll = "$DmlRoot\bin\x64-win\DirectML.dll"
$PortraitOrtNative = "$OrtDmlRoot\runtimes\win-x64\native"
foreach ($dllPair in @(
  @($PortraitDmlDll, 'DirectML.dll'),
  @("$PortraitOrtNative\onnxruntime.dll", 'onnxruntime.dll'),
  @("$PortraitOrtNative\onnxruntime_providers_shared.dll", 'onnxruntime_providers_shared.dll')
)) {
  if (-not (Test-Path $dllPair[0])) {
    throw "Required portrait runtime DLL missing: $($dllPair[0])"
  }
  Copy-Item $dllPair[0] (Join-Path $PortraitRuntimeDir $dllPair[1]) -Force
}

# Bundle ALL 6/6 full portrait models (MIT/Apache-2.0, including BiRefNet发丝抠图 & LaMa消除画笔).
$PortraitModelsSrc = if ($env:HALOLAB_PORTRAIT_MODELS) { $env:HALOLAB_PORTRAIT_MODELS } else { 'E:\HaloLabModels\portrait' }
$AllPortraitModels = @(
  'face_detection_yunet_2023mar.onnx',
  'ocec_s.onnx',
  'selfie_multiclass_256x256.onnx',
  'face_landmarks_478.onnx',
  'BiRefNet_lite_fp16.onnx',
  'lama_fp32.onnx'
)
foreach ($mFile in $AllPortraitModels) {
  $srcFile = Join-Path $PortraitModelsSrc $mFile
  if (-not (Test-Path $srcFile)) {
    throw "Required portrait model missing: $srcFile"
  }
  Copy-Item $srcFile (Join-Path "$OutDir\models\portrait" $mFile) -Force
}
$ManifestSrc = Join-Path $PortraitModelsSrc 'manifest.json'
if (-not (Test-Path $ManifestSrc)) {
  throw "Portrait model manifest.json missing: $ManifestSrc"
}
$manifestObj = Get-Content -Raw -Path $ManifestSrc -Encoding UTF8 | ConvertFrom-Json
if ($manifestObj.PSObject.Properties.Name -contains 'modelsDir') {
  $manifestObj.modelsDir = '.\models\portrait'
}
$manifestJson = $manifestObj | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText("$OutDir\models\portrait\manifest.json", $manifestJson, (New-Object System.Text.UTF8Encoding($false)))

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

# License & legal compliance files (MIT + LGPL-2.1 rawler guide + DirectML & ORT notices)
Copy-Item "$Root\LICENSE" "$OutDir\LICENSE" -Force
Copy-Item "$Root\THIRD_PARTY_NOTICES.md" "$OutDir\THIRD_PARTY_NOTICES.md" -Force
if (Test-Path "$Root\docs\LGPL-2.1-COMPLIANCE.md") {
  Copy-Item "$Root\docs\LGPL-2.1-COMPLIANCE.md" "$OutDir\LGPL-2.1-COMPLIANCE.md" -Force
}
foreach ($noticePair in @(
  @("$DmlRoot\LICENSE.txt", 'DirectML-LICENSE.txt'),
  @("$DmlRoot\ThirdPartyNotices.txt", 'DirectML-ThirdPartyNotices.txt'),
  @("$OrtDmlRoot\LICENSE", 'ORT-DML-1.24.4-LICENSE.txt'),
  @("$OrtDmlRoot\ThirdPartyNotices.txt", 'ORT-DML-1.24.4-ThirdPartyNotices.txt'),
  @("$OrtHostRoot\LICENSE", 'ORT-Host-1.32.0-LICENSE.txt'),
  @("$OrtHostRoot\ThirdPartyNotices.txt", 'ORT-Host-1.32.0-ThirdPartyNotices.txt')
)) {
  if (Test-Path $noticePair[0]) {
    Copy-Item $noticePair[0] (Join-Path "$OutDir\licenses" $noticePair[1]) -Force
  }
}

Write-Host "BUILD_DONE: $OutDir\halolab_z30_studio.exe"
