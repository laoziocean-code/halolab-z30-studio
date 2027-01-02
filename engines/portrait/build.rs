// build.rs — compiles the minimal ORT 1.24.4 DirectML C API bridge
// (engines/portrait/native/portrait_ort_bridge.cpp) with MSVC and links the
// resulting object statically. The bridge never links onnxruntime.lib — all
// ORT entry points are resolved with GetProcAddress at runtime, keeping the
// portrait engine process isolated from the host app's ORT 1.32.0.
// If the toolchain or the API-24 headers are unavailable, a cfg fallback keeps
// `cargo build`/`cargo test` green (the engine then reports GPU unavailable).

use std::env;
use std::fs;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rustc-check-cfg=cfg(ort_bridge_unavailable)");
    println!("cargo:rerun-if-changed=native/portrait_ort_bridge.cpp");
    println!("cargo:rerun-if-changed=native/portrait_ort_bridge.h");
    println!("cargo:rerun-if-env-changed=HALOLAB_REQUIRE_ORT_BRIDGE");
    println!("cargo:rerun-if-env-changed=HALOLAB_ALLOW_NO_ORT_BRIDGE");

    let is_release = env::var("PROFILE").ok().as_deref() == Some("release");
    let allow_no_bridge = env::var("HALOLAB_ALLOW_NO_ORT_BRIDGE").ok().as_deref() == Some("1");
    let require_bridge = env::var("HALOLAB_REQUIRE_ORT_BRIDGE").ok().as_deref() == Some("1")
        || (is_release && !allow_no_bridge);

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    fs::create_dir_all(&out_dir).unwrap();

    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os != "windows" {
        build_posix_bridge(&manifest_dir, &out_dir, &target_os, require_bridge);
        return;
    }

    // 1) Locate the ORT API-24 headers (1.24.4 DirectML build first).
    let mut include_candidates: Vec<PathBuf> = Vec::new();
    if let Ok(dir) = env::var("HALOLAB_ORT_INCLUDE") {
        for part in dir.split(';') {
            if !part.trim().is_empty() {
                include_candidates.push(PathBuf::from(part.trim()));
            }
        }
    }
    include_candidates.push(PathBuf::from(
        r"E:\HaloLabModels\runtime\ort_dml\1.24.4\build\native\include",
    ));
    include_candidates.push(PathBuf::from(
        r"D:\devtools\ort\onnxruntime-win-x64-1.32.0\include",
    ));

    let include_dir = match include_candidates
        .iter()
        .find(|p| {
            p.join("onnxruntime_c_api.h")
                .is_file()
                && fs::read_to_string(p.join("onnxruntime_c_api.h"))
                    .map(|t| t.lines().any(|l| l.trim() == "#define ORT_API_VERSION 24"))
                    .unwrap_or(false)
        })
        .cloned()
    {
        Some(dir) => dir,
        None => {
            if require_bridge {
                panic!("ORT API-24 headers not found (set HALOLAB_ORT_INCLUDE or install ORT DML 1.24.4). Refusing to build a release binary without AI bridge.");
            }
            println!("cargo:warning=ORT API-24 headers not found; building without the native bridge");
            println!("cargo:rustc-cfg=ort_bridge_unavailable");
            return;
        }
    };

    // 2) Locate MSVC via vswhere.
    let program_files_x86 =
        env::var("ProgramFiles(x86)").unwrap_or_else(|_| r"C:\Program Files (x86)".to_string());
    let vswhere = PathBuf::from(&program_files_x86).join(
        "Microsoft Visual Studio/Installer/vswhere.exe",
    );
    let vs_install = match Command::new(&vswhere)
        .args([
            "-latest",
            "-products",
            "*",
            "-requires",
            "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
            "-property",
            "installationPath",
        ])
        .output()
    {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout).trim().to_string(),
        _ => String::new(),
    };
    let vcvarsall = if !vs_install.is_empty() {
        PathBuf::from(&vs_install).join("VC/Auxiliary/Build/vcvarsall.bat")
    } else {
        PathBuf::from(r"D:\devtools\VSBuildTools\VC\Auxiliary\Build\vcvarsall.bat")
    };
    if !vcvarsall.is_file() {
        if require_bridge {
            panic!("vcvarsall.bat not found ({}); refusing to build a release binary without AI bridge.", vcvarsall.display());
        }
        println!("cargo:warning=vcvarsall.bat not found ({}); building without the native bridge", vcvarsall.display());
        println!("cargo:rustc-cfg=ort_bridge_unavailable");
        return;
    }

    // 3) Compile + archive via a generated batch file (robust quoting).
    let obj = out_dir.join("portrait_ort_bridge.obj");
    let lib = out_dir.join("portrait_ort_bridge.lib");
    let bat = out_dir.join("build_bridge.bat");
    let bat_content = format!(
        "@echo off\n\
chcp 65001 >nul\n\
call \"{vcvars}\" x64 >nul 2>&1\n\
cl /nologo /c /std:c++17 /O2 /MD /EHsc /utf-8 /I\"{inc}\" /Fo\"{obj}\" \"native\\portrait_ort_bridge.cpp\"\n\
if errorlevel 1 exit /b 1\n\
lib /nologo /OUT:\"{lib}\" \"{obj}\"\n\
if errorlevel 1 exit /b 1\n\
",
        vcvars = vcvarsall.display(),
        inc = include_dir.display(),
        obj = obj.display(),
        lib = lib.display(),
    );
    fs::write(&bat, bat_content).unwrap();

    let status = Command::new("cmd")
        .args(["/C", &bat.to_string_lossy()])
        .current_dir(&manifest_dir)
        .status();
    let compiled = matches!(status, Ok(s) if s.success()) && lib.is_file();
    if !compiled {
        if require_bridge {
            panic!("ORT bridge compilation failed; refusing to build a release binary without AI bridge.");
        }
        println!("cargo:warning=ORT bridge compilation failed; building without the native bridge");
        println!("cargo:rustc-cfg=ort_bridge_unavailable");
        return;
    }

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-lib=static=portrait_ort_bridge");
    println!("cargo:rerun-if-env-changed=HALOLAB_ORT_INCLUDE");
}

fn build_posix_bridge(
    manifest_dir: &PathBuf,
    out_dir: &PathBuf,
    target_os: &str,
    require_bridge: bool,
) {
    println!("cargo:rerun-if-env-changed=HALOLAB_ORT_INCLUDE");
    println!("cargo:rerun-if-env-changed=HALOLAB_MACOS_ORT_DIR");

    let mut include_candidates: Vec<PathBuf> = Vec::new();
    if let Ok(dir) = env::var("HALOLAB_ORT_INCLUDE") {
        for part in dir.split(|c| c == ':' || c == ';') {
            if !part.trim().is_empty() {
                include_candidates.push(PathBuf::from(part.trim()));
            }
        }
    }
    if let Ok(ort_root) = env::var("HALOLAB_MACOS_ORT_DIR") {
        let trimmed = ort_root.trim();
        if !trimmed.is_empty() {
            include_candidates.push(PathBuf::from(trimmed).join("include"));
        }
    }
    include_candidates.push(PathBuf::from("/opt/homebrew/include/onnxruntime"));
    include_candidates.push(PathBuf::from("/usr/local/include/onnxruntime"));

    let include_dir = match include_candidates
        .iter()
        .find(|p| p.join("onnxruntime_c_api.h").is_file())
        .cloned()
    {
        Some(dir) => dir,
        None => {
            if require_bridge {
                panic!("ONNX Runtime headers not found (set HALOLAB_ORT_INCLUDE or HALOLAB_MACOS_ORT_DIR). Refusing to build release binary without AI bridge.");
            }
            println!("cargo:warning=ONNX Runtime headers not found; building without the native bridge");
            println!("cargo:rustc-cfg=ort_bridge_unavailable");
            return;
        }
    };

    let src = manifest_dir.join("native/portrait_ort_bridge.cpp");
    let obj = out_dir.join("portrait_ort_bridge.o");
    let lib = out_dir.join("libportrait_ort_bridge.a");

    let mut cxx = Command::new("clang++");
    cxx.args(["-std=c++17", "-O2", "-fPIC", "-c"]);
    if target_os == "macos" {
        let arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_else(|_| "aarch64".to_string());
        let mac_arch = if arch == "x86_64" { "x86_64" } else { "arm64" };
        cxx.args(["-arch", mac_arch, "-mmacosx-version-min=13.0"]);
    }
    cxx.arg(format!("-I{}", include_dir.display()))
        .arg("-o")
        .arg(&obj)
        .arg(&src);

    let cxx_ok = matches!(cxx.status(), Ok(s) if s.success()) && obj.is_file();
    if !cxx_ok {
        if require_bridge {
            panic!("clang++ failed to compile portrait_ort_bridge.cpp");
        }
        println!("cargo:warning=clang++ compilation failed; building without the native bridge");
        println!("cargo:rustc-cfg=ort_bridge_unavailable");
        return;
    }

    let ar_ok = matches!(
        Command::new("ar").args(["rcs"]).arg(&lib).arg(&obj).status(),
        Ok(s) if s.success()
    ) && lib.is_file();
    if !ar_ok {
        if require_bridge {
            panic!("ar failed to archive libportrait_ort_bridge.a");
        }
        println!("cargo:warning=ar archive failed; building without the native bridge");
        println!("cargo:rustc-cfg=ort_bridge_unavailable");
        return;
    }

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-lib=static=portrait_ort_bridge");
    if target_os == "macos" {
        println!("cargo:rustc-link-lib=c++");
    } else {
        println!("cargo:rustc-link-lib=stdc++");
        println!("cargo:rustc-link-lib=dl");
    }
}
