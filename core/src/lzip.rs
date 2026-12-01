//! LZIP support through macOS's system libarchive. No bundled runtime.
use super::*;
use std::{
    ffi::{CStr, CString, c_char, c_int, c_void},
    os::unix::ffi::OsStrExt,
};

#[link(name = "archive")]
unsafe extern "C" {
    fn archive_read_new() -> *mut c_void;
    fn archive_read_support_filter_all(a: *mut c_void) -> c_int;
    fn archive_read_support_format_all(a: *mut c_void) -> c_int;
    fn archive_read_support_format_raw(a: *mut c_void) -> c_int;
    fn archive_read_open_filename(a: *mut c_void, path: *const c_char, size: usize) -> c_int;
    fn archive_read_next_header(a: *mut c_void, entry: *mut *mut c_void) -> c_int;
    fn archive_read_data(a: *mut c_void, data: *mut c_void, size: usize) -> isize;
    fn archive_read_free(a: *mut c_void) -> c_int;
    fn archive_format(a: *mut c_void) -> c_int;
    fn archive_error_string(a: *mut c_void) -> *const c_char;
    fn archive_entry_pathname_utf8(e: *mut c_void) -> *const c_char;
    fn archive_entry_pathname(e: *mut c_void) -> *const c_char;
    fn archive_entry_symlink(e: *mut c_void) -> *const c_char;
    fn archive_entry_hardlink(e: *mut c_void) -> *const c_char;
    fn archive_entry_size(e: *mut c_void) -> i64;
    fn archive_entry_filetype(e: *mut c_void) -> libc::mode_t;
}

struct Reader(*mut c_void);
impl Drop for Reader {
    fn drop(&mut self) {
        unsafe {
            archive_read_free(self.0);
        }
    }
}
impl Reader {
    fn error(&self) -> String {
        let text = unsafe { archive_error_string(self.0) };
        if text.is_null() {
            return "LZIP 解压失败".into();
        }
        unsafe { CStr::from_ptr(text) }
            .to_string_lossy()
            .into_owned()
    }
}
pub fn supported(path: &Path) -> bool {
    path.extension()
        .is_some_and(|s| s.eq_ignore_ascii_case("lz") || s.eq_ignore_ascii_case("lzip"))
}
pub fn process(
    path: &Path,
    destination: Option<&Path>,
    member: Option<&str>,
    publish: bool,
) -> Result<Vec<Entry>> {
    let mut header = [0u8; 4];
    fs::File::open(path)
        .and_then(|mut file| file.read_exact(&mut header))
        .map_err(|e| e.to_string())?;
    if &header != b"LZIP" {
        return Err("不是有效的 LZIP 文件".into());
    }
    let path_c = CString::new(path.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
    let reader = Reader(unsafe { archive_read_new() });
    if reader.0.is_null() {
        return Err("无法初始化系统解压引擎".into());
    }
    unsafe {
        archive_read_support_filter_all(reader.0);
        archive_read_support_format_all(reader.0);
        archive_read_support_format_raw(reader.0);
    }
    if unsafe { archive_read_open_filename(reader.0, path_c.as_ptr(), 65536) } < 0 {
        return Err(reader.error());
    }
    let mut result = Vec::new();
    let mut buffer = [0u8; 65536];
    loop {
        if CANCELLED.load(Ordering::Relaxed) {
            return Err("任务已取消".into());
        }
        let mut raw = std::ptr::null_mut();
        let status = unsafe { archive_read_next_header(reader.0, &mut raw) };
        if status == 1 {
            break;
        }
        if status < 0 {
            return Err(reader.error());
        }
        let mut name = unsafe { archive_entry_pathname_utf8(raw) };
        if name.is_null() {
            name = unsafe { archive_entry_pathname(raw) };
        }
        if name.is_null() {
            return Err("压缩包文件名无法解码".into());
        }
        let name = if unsafe { archive_format(reader.0) } == 0x90000 {
            path.file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned()
        } else {
            unsafe { CStr::from_ptr(name) }
                .to_string_lossy()
                .into_owned()
        };
        let filetype = unsafe { archive_entry_filetype(raw) };
        let mut entry = Entry {
            path: name,
            size: unsafe { archive_entry_size(raw) }.max(0) as u64,
            packed: 0,
            directory: filetype == libc::S_IFDIR,
            encrypted: false,
            modified: String::new(),
            link: !unsafe { archive_entry_symlink(raw) }.is_null()
                || !unsafe { archive_entry_hardlink(raw) }.is_null(),
            symlink_target: None,
            hard_link: false,
        };
        if !safe_member(&entry.path)
            || entry.link
            || !matches!(filetype, libc::S_IFDIR | libc::S_IFREG)
        {
            return Err(format!("不安全的归档路径或链接：{}", entry.path));
        }
        if result.len() >= MAX_LIST_ENTRIES {
            return Err(format!(
                "文件数量超过 {MAX_LIST_ENTRIES}，已停止读取以控制内存"
            ));
        }
        let selected = member.is_none_or(|m| m == entry.path);
        let mut output = None;
        if let Some(root) = destination.filter(|_| selected) {
            let out = root.join(&entry.path);
            if entry.directory {
                fs::create_dir_all(&out).map_err(|e| e.to_string())?;
            } else {
                fs::create_dir_all(out.parent().unwrap()).map_err(|e| e.to_string())?;
                output = Some(
                    fs::OpenOptions::new()
                        .write(true)
                        .create_new(true)
                        .open(out)
                        .map_err(|e| e.to_string())?,
                );
            }
        }
        // Fully reading validates the compressed stream, including CRC.
        let mut read_bytes = 0u64;
        loop {
            if CANCELLED.load(Ordering::Relaxed) {
                return Err("任务已取消".into());
            }
            let count =
                unsafe { archive_read_data(reader.0, buffer.as_mut_ptr().cast(), buffer.len()) };
            if count == 0 {
                break;
            }
            if count < 0 {
                return Err(reader.error());
            }
            read_bytes += count as u64;
            if member.is_some() && selected && read_bytes > 64 * 1024 * 1024 {
                return Err("单文件预览上限为 64 MB".into());
            }
            if let Some(output) = output.as_mut() {
                output
                    .write_all(&buffer[..count as usize])
                    .map_err(|e| e.to_string())?;
            }
        }
        if !entry.directory {
            entry.size = read_bytes;
        }
        if publish {
            emit(json!({"event":"entry","entry":entry}));
        }
        result.push(entry);
    }
    Ok(result)
}
