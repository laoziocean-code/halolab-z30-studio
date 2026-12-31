# One-click Android arm64-v8a APK release builder for HaloLab Z30 Studio
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
if (Test-Path 'D:\devtools\flutter\bin') { $env:Path = 'D:\devtools\flutter\bin;' + $env:Path }
if (Test-Path 'D:\devtools\cargo\bin') {
  $env:RUSTUP_HOME = 'D:\devtools\rustup'
  $env:CARGO_HOME = 'D:\devtools\cargo'
  $env:Path = 'D:\devtools\cargo\bin;' + $env:Path
}
if (Test-Path 'C:\Program Files\Java\jdk-21') {
  $env:JAVA_HOME = 'C:\Program Files\Java\jdk-21'
  $env:Path = "$env:JAVA_HOME\bin;" + $env:Path
}
if (-not $env:ANDROID_HOME -and (Test-Path 'D:\devtools\android-sdk')) {
  $env:ANDROID_HOME = 'D:\devtools\android-sdk'
  $env:ANDROID_SDK_ROOT = 'D:\devtools\android-sdk'
}

$NdkRoot = Join-Path $env:ANDROID_HOME 'ndk\27.2.12479018'
if (-not (Test-Path $NdkRoot)) {
  $NdkDirs = Get-ChildItem (Join-Path $env:ANDROID_HOME 'ndk') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
  if ($NdkDirs) { $NdkRoot = $NdkDirs[0].FullName }
}
if (-not (Test-Path $NdkRoot)) { throw "Android NDK not found under $env:ANDROID_HOME\ndk" }

$ToolchainBin = Join-Path $NdkRoot 'toolchains\llvm\prebuilt\windows-x86_64\bin'
$Linker = Join-Path $ToolchainBin 'aarch64-linux-android24-clang.cmd'
if (-not (Test-Path $Linker)) { throw "Android NDK linker not found: $Linker" }

Write-Host "=== [1/3] Cross-compile Rust z30_core_api for aarch64-linux-android ==="
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = $Linker
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS = '-C link-arg=-Wl,-z,max-page-size=16384'
$env:CC_aarch64_linux_android = $Linker
$env:AR_aarch64_linux_android = Join-Path $ToolchainBin 'llvm-ar.exe'
cargo build --manifest-path "$Root\rust\Cargo.toml" -p z30_core_api --release --target aarch64-linux-android
if ($LASTEXITCODE -ne 0) { throw "Rust Android build failed: $LASTEXITCODE" }

$JniDir = "$Root\app\android\app\src\main\jniLibs\arm64-v8a"
New-Item -ItemType Directory -Force -Path $JniDir | Out-Null
Copy-Item "$Root\rust\target\aarch64-linux-android\release\libz30_core_api.so" "$JniDir\libz30_core_api.so" -Force

Write-Host "=== [2/3] Flutter Android arm64 release APK build ==="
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
flutter build apk --release --target-platform android-arm64
$rc = $LASTEXITCODE
Pop-Location
if ($rc -ne 0) { throw "flutter build apk failed: $rc" }

Write-Host "=== [3/3] Stage portable APK to dist/ ==="
$DistDir = "$Root\dist"
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
$PubspecText = Get-Content "$Root\app\pubspec.yaml" -Raw
$AppVer = '0.4.0'
if ($PubspecText -match '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)') { $AppVer = $Matches[1] }
$OutApk = "$DistDir\HaloLab-Z30-Mobile-v$AppVer-arm64.apk"
Copy-Item "$BuildRoot\app\build\app\outputs\flutter-apk\app-release.apk" $OutApk -Force
$BtDirs = Get-ChildItem (Join-Path $env:ANDROID_HOME 'build-tools') -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending
if ($BtDirs) {
  $Bt = $BtDirs[0].FullName
  if (Test-Path "$Bt\zipalign.exe") {
    & "$Bt\zipalign.exe" -c -P 16 4 $OutApk
    if ($LASTEXITCODE -ne 0) { throw "APK zipalign 16KB check failed" }
  }
  if (Test-Path "$Bt\apksigner.bat") {
    & "$Bt\apksigner.bat" verify --verbose $OutApk
    if ($LASTEXITCODE -ne 0) { throw "APK signature verify failed" }
  }
}
$SizeMB = [math]::Round((Get-Item $OutApk).Length / 1MB, 2)
Write-Host "ANDROID_BUILD_DONE: $OutApk ($SizeMB MB)"
