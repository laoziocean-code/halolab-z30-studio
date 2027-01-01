$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$OrtRoot = 'D:\devtools\ort\onnxruntime-win-x64-1.32.0'
$VsDev = 'D:\devtools\VSBuildTools\Common7\Tools\Launch-VsDevShell.ps1'
$Src = Join-Path $RepoRoot 'native\z30_onnx_eye.cpp'
$OutDir = Join-Path $RepoRoot 'native\build'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# Clean up bulky PDBs & zip cache to protect D: drive space
Remove-Item 'D:\devtools\ort\ort.zip' -Force -ErrorAction SilentlyContinue
Get-ChildItem "$OrtRoot\lib" -Filter '*.pdb' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

& $VsDev -Arch amd64 -SkipAutomaticLocation | Out-Null
Push-Location $OutDir
cl.exe /nologo /LD /O2 /EHsc /std:c++17 /utf-8 "/I$OrtRoot\include" "$Src" /Fe:"$OutDir\z30_onnx_eye.dll" /link "/LIBPATH:$OrtRoot\lib" onnxruntime.lib
$code = $LASTEXITCODE
Pop-Location
if ($code -ne 0) { throw "cl.exe failed with exit code $code" }
Get-Item "$OutDir\z30_onnx_eye.dll" | Select-Object FullName, Length
