//! FFI bindings for the minimal ORT 1.24.4 DirectML C API bridge
//! (native/portrait_ort_bridge.cpp). When the bridge was not compiled
//! (ort_bridge_unavailable cfg), all operations fail with a clear error so
//! the engine still builds and runs on CPU-only degraded paths.

#![allow(non_camel_case_types)]

use std::ffi::{c_char, CString};
use std::os::raw::{c_int, c_void};
use std::path::Path;

pub const BRIDGE_UNAVAILABLE: &str = "ORT bridge not compiled (headers/toolchain missing)";


#[repr(C)]
pub struct PortraitOrtSession {
    _private: [u8; 0],
}

extern "C" {
    fn portrait_ort_init(runtime_dir_override: *const u16) -> *const c_char;
    fn portrait_ort_version() -> *const c_char;
    fn portrait_ort_create_session(
        model_path: *const u16,
        device: *const c_char,
        used_device: *mut c_char,
        used_device_len: c_int,
    ) -> *mut PortraitOrtSession;
    fn portrait_ort_destroy_session(session: *mut PortraitOrtSession);
    fn portrait_ort_input_info(
        session: *mut PortraitOrtSession,
        name_buf: *mut c_char,
        name_len: c_int,
        dims: *mut i64,
        max_dims: c_int,
        out_rank: *mut c_int,
        out_is_float: *mut c_int,
    ) -> c_int;
    fn portrait_ort_input_info_at(
        session: *mut PortraitOrtSession,
        input_index: c_int,
        name_buf: *mut c_char,
        name_len: c_int,
        dims: *mut i64,
        max_dims: c_int,
        out_rank: *mut c_int,
        out_is_float: *mut c_int,
    ) -> c_int;
    fn portrait_ort_run_multi(
        session: *mut PortraitOrtSession,
        input_names: *const *const c_char,
        datas: *const *const f32,
        data_bytes: *const usize,
        dims_arr: *const *const i64,
        ranks: *const c_int,
        input_count: c_int,
        out_names: *mut *mut *mut c_char,
        out_data: *mut *mut *mut f32,
        out_dims: *mut *mut i64,
        out_ranks: *mut *mut c_int,
        out_count: *mut c_int,
    ) -> c_int;
    fn portrait_ort_run(
        session: *mut PortraitOrtSession,
        input_name: *const c_char,
        data: *const f32,
        data_bytes: usize,
        dims: *const i64,
        rank: c_int,
        out_names: *mut *mut *mut c_char,
        out_data: *mut *mut *mut f32,
        out_dims: *mut *mut i64,
        out_ranks: *mut *mut c_int,
        out_count: *mut c_int,
    ) -> c_int;
    fn portrait_ort_free_buffer(ptr: *mut c_void);
    fn portrait_ort_free_string(ptr: *mut c_char);
    fn portrait_ort_free_string_array(arr: *mut *mut c_char, count: c_int);
    fn portrait_ort_last_error() -> *const c_char;
    fn portrait_ort_shutdown();
}

fn to_wide(path: &Path) -> Vec<u16> {
    path.to_string_lossy().encode_utf16().collect::<Vec<u16>>()
        .into_iter()
        .chain(std::iter::once(0))
        .collect()
}

fn last_error() -> String {
    unsafe {
        let p = portrait_ort_last_error();
        if p.is_null() {
            return "unknown bridge error".to_string();
        }
        std::ffi::CStr::from_ptr(p).to_string_lossy().into_owned()
    }
}

pub struct OrtRuntime {
    pub version: String,
}

impl OrtRuntime {
    /// Initialize the bridge. `runtime_dir_override` may be empty.
    pub fn init(runtime_dir_override: &Path) -> Result<Self, String> {
        #[cfg(ort_bridge_unavailable)]
        {
            return Err(BRIDGE_UNAVAILABLE.to_string());
        }
        #[cfg(not(ort_bridge_unavailable))]
        {
            let wide: Vec<u16> = if runtime_dir_override.as_os_str().is_empty() {
                vec![0u16]
            } else {
                to_wide(runtime_dir_override)
            };
            let err_ptr = unsafe { portrait_ort_init(wide.as_ptr()) };
            if !err_ptr.is_null() {
                let err = unsafe { std::ffi::CStr::from_ptr(err_ptr) }
                    .to_string_lossy()
                    .into_owned();
                return Err(err);
            }
            let vptr = unsafe { portrait_ort_version() };
            let version = if vptr.is_null() {
                "unknown".to_string()
            } else {
                unsafe { std::ffi::CStr::from_ptr(vptr) }
                    .to_string_lossy()
                    .into_owned()
            };
            Ok(OrtRuntime { version })
        }
    }

    pub fn shutdown() {
        #[cfg(not(ort_bridge_unavailable))]
        {
            unsafe { portrait_ort_shutdown() };
        }
    }
}

// OrtRuntime is process-global: dropping a ModelBundle (e.g. GPU->CPU fallback)
// must NOT shut down the shared ORT env or unload DLLs used by other sessions.
// Shutdown happens only on explicit process shutdown / exit.

pub struct OrtModel {
    session: *mut PortraitOrtSession,
    pub input_name: String,
    pub input_dims: Vec<i64>,
    pub used_device: String,
}

impl OrtModel {
    pub fn open(model_path: &Path, device: &str) -> Result<Self, String> {
        #[cfg(ort_bridge_unavailable)]
        {
            return Err(BRIDGE_UNAVAILABLE.to_string());
        }
        #[cfg(not(ort_bridge_unavailable))]
        {
            let model_wide = to_wide(model_path);
            let device_c = CString::new(device).unwrap();
            let mut used = [0i8; 16];
            let session = unsafe {
                portrait_ort_create_session(
                    model_wide.as_ptr(),
                    device_c.as_ptr(),
                    used.as_mut_ptr(),
                    used.len() as c_int,
                )
            };
            if session.is_null() {
                return Err(last_error());
            }
            let mut name_buf = [0i8; 64];
            let mut dims = [0i64; 8];
            let mut rank = 0i32;
            let mut is_float = 0i32;
            let rc = unsafe {
                portrait_ort_input_info(
                    session,
                    name_buf.as_mut_ptr(),
                    name_buf.len() as c_int,
                    dims.as_mut_ptr(),
                    dims.len() as c_int,
                    &mut rank,
                    &mut is_float,
                )
            };
            if rc != 0 {
                unsafe { portrait_ort_destroy_session(session) };
                return Err(last_error());
            }
            let name_bytes = unsafe { std::slice::from_raw_parts(name_buf.as_ptr() as *const u8, name_buf.len()) };
            let input_name = String::from_utf8_lossy(&name_bytes[..name_bytes.iter().position(|&b| b == 0).unwrap_or(0)])
                .into_owned();
            let input_dims = dims[..rank.max(0) as usize].to_vec();
            let used_bytes = unsafe { std::slice::from_raw_parts(used.as_ptr() as *const u8, used.len()) };
            let used_device = String::from_utf8_lossy(&used_bytes[..used_bytes.iter().position(|&b| b == 0).unwrap_or(0)])
                .into_owned();
            Ok(OrtModel {
                session,
                input_name,
                input_dims,
                used_device,
            })
        }
    }

    pub fn device(&self) -> &str {
        &self.used_device
    }

    pub fn input_info_at(&self, index: i32) -> Result<(String, Vec<i64>), String> {
        #[cfg(ort_bridge_unavailable)]
        {
            let _ = index;
            return Err(BRIDGE_UNAVAILABLE.to_string());
        }
        #[cfg(not(ort_bridge_unavailable))]
        {
            let mut name_buf = [0i8; 64];
            let mut dims = [0i64; 8];
            let mut rank = 0i32;
            let mut is_float = 0i32;
            let rc = unsafe {
                portrait_ort_input_info_at(
                    self.session, index as c_int, name_buf.as_mut_ptr(), name_buf.len() as c_int,
                    dims.as_mut_ptr(), dims.len() as c_int, &mut rank, &mut is_float,
                )
            };
            if rc != 0 { return Err(last_error()); }
            let bytes = unsafe { std::slice::from_raw_parts(name_buf.as_ptr() as *const u8, name_buf.len()) };
            let name = String::from_utf8_lossy(&bytes[..bytes.iter().position(|&b| b == 0).unwrap_or(0)]).into_owned();
            let d = dims[..rank.max(0) as usize].to_vec();
            Ok((name, d))
        }
    }

    pub fn run_multi(&self, inputs: &[(&str, &[f32], &[i64])]) -> Result<Vec<OrtOutputs>, String> {
        #[cfg(ort_bridge_unavailable)]
        {
            let _ = inputs;
            return Err(BRIDGE_UNAVAILABLE.to_string());
        }
        #[cfg(not(ort_bridge_unavailable))]
        {
            if inputs.is_empty() { return Err("empty inputs".to_string()); }
            let name_cstrs: Vec<CString> = inputs.iter().map(|(n, _, _)| CString::new(*n).unwrap()).collect();
            let name_ptrs: Vec<*const c_char> = name_cstrs.iter().map(|s| s.as_ptr()).collect();
            let data_ptrs: Vec<*const f32> = inputs.iter().map(|(_, d, _)| d.as_ptr()).collect();
            let data_bytes: Vec<usize> = inputs.iter().map(|(_, d, _)| d.len() * 4).collect();
            let dims_ptrs: Vec<*const i64> = inputs.iter().map(|(_, _, dims)| dims.as_ptr()).collect();
            let ranks: Vec<c_int> = inputs.iter().map(|(_, _, dims)| dims.len() as c_int).collect();
            let mut out_names: *mut *mut c_char = std::ptr::null_mut();
            let mut out_data: *mut *mut f32 = std::ptr::null_mut();
            let mut out_dims: *mut i64 = std::ptr::null_mut();
            let mut out_ranks: *mut c_int = std::ptr::null_mut();
            let mut out_count: c_int = 0;
            let rc = unsafe {
                portrait_ort_run_multi(
                    self.session, name_ptrs.as_ptr(), data_ptrs.as_ptr(), data_bytes.as_ptr(),
                    dims_ptrs.as_ptr(), ranks.as_ptr(), inputs.len() as c_int,
                    &mut out_names, &mut out_data, &mut out_dims, &mut out_ranks, &mut out_count,
                )
            };
            if rc != 0 { return Err(last_error()); }
            Ok(unsafe { collect_outputs(out_names, out_data, out_dims, out_ranks, out_count) })
        }
    }

    pub fn run(&self, data: &[f32], dims: &[i64]) -> Result<Vec<OrtOutputs>, String> {
        #[cfg(ort_bridge_unavailable)]
        {
            return Err(BRIDGE_UNAVAILABLE.to_string());
        }
        #[cfg(not(ort_bridge_unavailable))]
        {
            if data.is_empty() || dims.is_empty() {
                return Err("empty tensor".to_string());
            }
            let input_name = CString::new(self.input_name.as_str()).unwrap();
            let mut out_names: *mut *mut c_char = std::ptr::null_mut();
            let mut out_data: *mut *mut f32 = std::ptr::null_mut();
            let mut out_dims: *mut i64 = std::ptr::null_mut();
            let mut out_ranks: *mut c_int = std::ptr::null_mut();
            let mut out_count: c_int = 0;
            let rc = unsafe {
                portrait_ort_run(
                    self.session,
                    input_name.as_ptr(),
                    data.as_ptr(),
                    data.len() * 4,
                    dims.as_ptr(),
                    dims.len() as c_int,
                    &mut out_names,
                    &mut out_data,
                    &mut out_dims,
                    &mut out_ranks,
                    &mut out_count,
                )
            };
            if rc != 0 {
                return Err(last_error());
            }
            let count = out_count as usize;
            let mut outputs = Vec::with_capacity(count);
            let mut flat = Vec::new();
            let mut cursor = 0usize;
            for i in 0..count {
                unsafe {
                    let name_ptr = *out_names.add(i);
                    let name = if name_ptr.is_null() {
                        String::new()
                    } else {
                        std::ffi::CStr::from_ptr(name_ptr).to_string_lossy().into_owned()
                    };
                    let rank = *out_ranks.add(i);
                    let dim_slice =
                        std::slice::from_raw_parts(out_dims.add(cursor) as *const i64, rank as usize);
                    flat.extend_from_slice(dim_slice);
                    cursor += rank as usize;
                    let total: usize = dim_slice.iter().map(|&d| d.max(1) as usize).product();
                    let data_ptr = *out_data.add(i);
                    let buf = if data_ptr.is_null() || total == 0 {
                        Vec::new()
                    } else {
                        std::slice::from_raw_parts(data_ptr, total).to_vec()
                    };
                    outputs.push(OrtOutputs {
                        name,
                        dims: dim_slice.to_vec(),
                        data: buf,
                    });
                }
            }
            unsafe {
                portrait_ort_free_string_array(out_names, out_count);
                for i in 0..count {
                    portrait_ort_free_buffer(*out_data.add(i) as *mut c_void);
                }
                portrait_ort_free_buffer(out_data as *mut c_void);
                portrait_ort_free_buffer(out_dims as *mut c_void);
                portrait_ort_free_buffer(out_ranks as *mut c_void);
            }
            Ok(outputs)
        }
    }
}


// Safety: ORT C++ sessions allow concurrent Run calls from multiple threads;
// all session creation/destruction is serialized inside the native bridge.
unsafe impl Send for OrtModel {}
unsafe impl Sync for OrtModel {}

unsafe fn collect_outputs(
    out_names: *mut *mut c_char,
    out_data: *mut *mut f32,
    out_dims: *mut i64,
    out_ranks: *mut c_int,
    out_count: c_int,
) -> Vec<OrtOutputs> {
    let count = out_count.max(0) as usize;
    let mut outputs = Vec::with_capacity(count);
    let mut cursor = 0usize;
    for i in 0..count {
        let name_ptr = *out_names.add(i);
        let name = if name_ptr.is_null() { String::new() } else { std::ffi::CStr::from_ptr(name_ptr).to_string_lossy().into_owned() };
        let rank = (*out_ranks.add(i)).max(0);
        let dim_slice = std::slice::from_raw_parts(out_dims.add(cursor), rank as usize);
        cursor += rank as usize;
        let total: usize = dim_slice.iter().map(|&d| d.max(1) as usize).product();
        let data_ptr = *out_data.add(i);
        let buf = if data_ptr.is_null() || total == 0 { Vec::new() } else { std::slice::from_raw_parts(data_ptr, total).to_vec() };
        outputs.push(OrtOutputs { name, dims: dim_slice.to_vec(), data: buf });
    }
    portrait_ort_free_string_array(out_names, out_count);
    for i in 0..count { portrait_ort_free_buffer(*out_data.add(i) as *mut c_void); }
    portrait_ort_free_buffer(out_data as *mut c_void);
    portrait_ort_free_buffer(out_dims as *mut c_void);
    portrait_ort_free_buffer(out_ranks as *mut c_void);
    outputs
}

#[derive(Debug, Clone)]
pub struct OrtOutputs {
    pub name: String,
    pub dims: Vec<i64>,
    pub data: Vec<f32>,
}

impl Drop for OrtModel {
    fn drop(&mut self) {
        #[cfg(not(ort_bridge_unavailable))]
        {
            if self.session.is_null() {
                return;
            }
            unsafe { portrait_ort_destroy_session(self.session) };
            self.session = std::ptr::null_mut();
        }
    }
}
