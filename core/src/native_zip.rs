//! Streaming ZIP with compatible Deflate or optional Zstandard and
//! compatible ZipCrypto (or optional AES-256) passwords. Bounded
//! payload/output buffers; no whole-file allocations.
use super::*;
use std::io::BufWriter;
use std::os::unix::fs::PermissionsExt;
use zip::{
    AesMode, CompressionMethod, ZipArchive, ZipWriter, unstable::write::FileOptionsExt,
    write::SimpleFileOptions,
};

pub struct Item {
    path: PathBuf,
    name: String,
    metadata: fs::Metadata,
    symlink_target: Option<PathBuf>,
}

pub fn is_zip(path: &Path) -> bool {
    let mut header = [0; 4];
    fs::File::open(path)
        .and_then(|mut f| f.read_exact(&mut header))
        .is_ok()
        && header[..2] == *b"PK"
}

fn open_archive(path: &Path) -> Result<(ZipArchive<fs::File>, Option<Staging>)> {
    if path.extension().is_some_and(|s| s == "001") {
        let stage = staging(&std::env::temp_dir())?;
        let merged = stage.0.join("joined.zip");
        let mut output = fs::File::create(&merged).map_err(|e| e.to_string())?;
        let stem = path.with_extension("");
        let mut volume = 1;
        loop {
            let part = PathBuf::from(format!("{}.{volume:03}", stem.display()));
            if !part.exists() {
                break;
            }
            copy_stream(
                fs::File::open(&part).map_err(|e| e.to_string())?,
                &mut output,
            )?;
            volume += 1;
        }
        drop(output);
        let archive = ZipArchive::new(fs::File::open(&merged).map_err(|e| e.to_string())?)
            .map_err(zip_error)?;
        return Ok((archive, Some(stage)));
    }
    Ok((
        ZipArchive::new(fs::File::open(path).map_err(|e| e.to_string())?).map_err(zip_error)?,
        None,
    ))
}

fn zip_error(e: zip::result::ZipError) -> String {
    match e {
        zip::result::ZipError::InvalidPassword => "PASSWORD:密码错误，或压缩包需要密码".into(),
        _ => e.to_string(),
    }
}

fn copy_stream(mut input: impl Read, mut output: impl Write) -> Result<()> {
    let mut buffer = [0u8; 65536];
    loop {
        if CANCELLED.load(Ordering::Relaxed) {
            return Err("任务已取消".into());
        }
        let count = input.read(&mut buffer).map_err(|e| e.to_string())?;
        if count == 0 {
            break;
        }
        output
            .write_all(&buffer[..count])
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn matches(pattern: &str, name: &str) -> bool {
    let chars: Vec<_> = name.chars().collect();
    let mut state = vec![false; chars.len() + 1];
    state[0] = true;
    for token in pattern.chars() {
        let mut next = vec![false; chars.len() + 1];
        if token == '*' {
            next[0] = state[0];
        }
        for i in 0..chars.len() {
            next[i + 1] = if token == '*' {
                state[i + 1] || next[i]
            } else {
                state[i] && (token == '?' || token == chars[i])
            };
        }
        state = next;
    }
    state[chars.len()]
}

/// Archive entry names use `/` as the separator. Escape characters that
/// archive consumers may interpret as a Windows drive or path separator, and
/// escape `%` so the mapping remains reversible and collision-free.
fn safe_archive_name(name: &str) -> String {
    let mut output = String::with_capacity(name.len());
    for character in name.chars() {
        match character {
            '%' => output.push_str("%25"),
            ':' => output.push_str("%3A"),
            '\\' => output.push_str("%5C"),
            '\n' => output.push_str("%0A"),
            '\r' => output.push_str("%0D"),
            '\0' => output.push_str("%00"),
            _ => output.push(character),
        }
    }
    output
}

fn zip_time(metadata: &fs::Metadata) -> zip::DateTime {
    let seconds = metadata
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|t| t.as_secs() as libc::time_t)
        .unwrap_or(0);
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe {
        libc::localtime_r(&seconds, &mut tm);
    }
    zip::DateTime::from_date_and_time(
        (tm.tm_year + 1900) as u16,
        (tm.tm_mon + 1) as u8,
        tm.tm_mday as u8,
        tm.tm_hour as u8,
        tm.tm_min as u8,
        tm.tm_sec as u8,
    )
    .unwrap_or_default()
}
fn system_time(time: zip::DateTime) -> Option<SystemTime> {
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    tm.tm_year = i32::from(time.year()) - 1900;
    tm.tm_mon = i32::from(time.month()) - 1;
    tm.tm_mday = i32::from(time.day());
    tm.tm_hour = i32::from(time.hour());
    tm.tm_min = i32::from(time.minute());
    tm.tm_sec = i32::from(time.second());
    tm.tm_isdst = -1;
    let seconds = unsafe { libc::mktime(&mut tm) };
    if seconds < 0 {
        None
    } else {
        Some(UNIX_EPOCH + std::time::Duration::from_secs(seconds as u64))
    }
}

struct WarningThrottle {
    emitted: usize,
    suppressed: usize,
}

impl WarningThrottle {
    fn new() -> Self {
        Self {
            emitted: 0,
            suppressed: 0,
        }
    }
    fn warn(&mut self, message: String) {
        if self.emitted < MAX_WARNING_EVENTS {
            emit(json!({"event":"warning", "message":message}));
            self.emitted += 1;
        } else {
            self.suppressed += 1;
        }
    }
    fn finish(&mut self) {
        if self.suppressed > 0 {
            let count = self.suppressed;
            self.suppressed = 0;
            emit(json!({
                "event":"warning",
                "count":count,
                "message":format!("另有 {count} 项已移除或不支持的内容已跳过")
            }));
        }
    }
}

fn walk_sources(
    r: &Request,
    paths: &[PathBuf],
    common: &Path,
    mut visit: impl FnMut(PathBuf, String, String, fs::Metadata, Option<PathBuf>) -> Result<()>,
) -> Result<Vec<String>> {
    let roots: HashSet<&Path> = paths.iter().map(PathBuf::as_path).collect();
    let mut queue: Vec<PathBuf> = paths.to_vec();
    let mut skipped = Vec::new();
    let mut warnings = WarningThrottle::new();
    while let Some(path) = queue.pop() {
        if CANCELLED.load(Ordering::Relaxed) {
            return Err("任务已取消".into());
        }
        let source_name = path
            .strip_prefix(common)
            .map_err(|e| e.to_string())?
            .to_string_lossy()
            .into_owned();
        if r.excludes.iter().any(|pattern| {
            if pattern.contains('/') {
                matches(pattern, &source_name)
            } else {
                source_name.split('/').any(|part| matches(pattern, part))
            }
        }) {
            continue;
        }
        let archive_name = safe_archive_name(&source_name);
        if !safe_member(&archive_name) {
            return Err(format!(
                "不支持打包不安全的文件路径：{source_name}。请重命名该文件/文件夹，或添加排除规则。"
            ));
        }
        let metadata = match fs::symlink_metadata(&path) {
            Ok(meta) => meta,
            Err(e) if e.kind() == io::ErrorKind::NotFound && !roots.contains(path.as_path()) => {
                warnings.warn(format!("已跳过压缩过程中移除的文件：{source_name}"));
                skipped.push(source_name);
                continue;
            }
            Err(e) => return Err(e.to_string()),
        };
        let symlink_target = if metadata.file_type().is_symlink() {
            let target = match fs::read_link(&path) {
                Ok(target) => target,
                Err(e)
                    if e.kind() == io::ErrorKind::NotFound && !roots.contains(path.as_path()) =>
                {
                    warnings.warn(format!("已跳过压缩过程中移除的符号链接：{source_name}"));
                    skipped.push(source_name);
                    continue;
                }
                Err(e) => return Err(e.to_string()),
            };
            if target.to_str().is_none()
                || target.to_string_lossy().contains(['\0', '\n', '\r'])
            {
                warnings.warn(format!("已跳过无法安全写入归档的符号链接：{source_name}"));
                skipped.push(source_name);
                continue;
            }
            Some(target)
        } else if !metadata.is_dir() && !metadata.is_file() {
            warnings.warn(format!("已跳过特殊文件：{source_name}"));
            skipped.push(source_name);
            continue;
        } else {
            if metadata.is_dir() {
                match fs::read_dir(&path) {
                    Ok(entries) => {
                        for child in entries {
                            match child {
                                Ok(entry) => queue.push(entry.path()),
                                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                                Err(e) => return Err(e.to_string()),
                            }
                        }
                    }
                    Err(e)
                        if e.kind() == io::ErrorKind::NotFound
                            && !roots.contains(path.as_path()) =>
                    {
                        warnings.warn(format!("已跳过压缩过程中移除的文件夹：{source_name}"));
                        skipped.push(source_name);
                        continue;
                    }
                    Err(e) => return Err(e.to_string()),
                }
            }
            None
        };
        visit(path, source_name, archive_name, metadata, symlink_target)?;
    }
    warnings.finish();
    Ok(skipped)
}

pub fn collect(r: &Request, paths: &[PathBuf], common: &Path) -> Result<Vec<Item>> {
    let mut items = Vec::new();
    let _ = walk_sources(
        r,
        paths,
        common,
        |path, _, archive_name, metadata, symlink_target| {
            items.push(Item {
                path,
                name: archive_name,
                metadata,
                symlink_target,
            });
            Ok(())
        },
    )?;
    items.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(items)
}

pub type SourceValidation = (Vec<(String, String)>, Vec<String>);

/// Preflight sources and return the archive-name mappings needed after the
/// 7-Zip worker has created an archive from the original filesystem names.
pub fn validate_sources(
    r: &Request,
    paths: &[PathBuf],
    common: &Path,
) -> Result<SourceValidation> {
    let mut renames = Vec::new();
    let skipped = walk_sources(r, paths, common, |_, source_name, archive_name, _, _| {
        if source_name != archive_name {
            renames.push((source_name, archive_name));
        }
        Ok(())
    })?;
    Ok((renames, skipped))
}

pub fn rename_entries(
    archive: &Path,
    renames: &[(String, String)],
    password: &str,
) -> Result<()> {
    for (source_name, archive_name) in renames {
        let mut args = vec!["rn".into(), "-y".into(), "-sccUTF-8".into()];
        if !password.is_empty() {
            args.push("-p".into());
        }
        args.extend([
            "--".into(),
            archive.to_string_lossy().into(),
            source_name.clone(),
            archive_name.clone(),
        ]);
        run(&args, None, password, |_| Ok(()))?;
    }
    Ok(())
}

pub fn compress(r: &Request, paths: &[PathBuf], common: &Path, output: &Path) -> Result<()> {
    let items = collect(r, paths, common)?;
    let file = fs::File::create(output).map_err(|e| e.to_string())?;
    let mut writer = ZipWriter::new(BufWriter::with_capacity(256 * 1024, file));
    let options = SimpleFileOptions::default()
        .compression_method(if r.level == 0 {
            CompressionMethod::Stored
        } else if r.zip_method == "zstd" {
            CompressionMethod::Zstd
        } else {
            CompressionMethod::Deflated
        })
        .compression_level(if r.level == 0 {
            None
        } else {
            // zlib-rs level 1 sacrifices a lot of ratio on repeated text.
            // Level 2 keeps the fast path with substantially better matches.
            Some(if r.zip_method != "zstd" && r.level == 1 {
                2
            } else {
                r.level.min(9)
            } as i64)
        });
    let options = if r.password.is_empty() {
        options
    } else if r.zip_encryption == "aes256" {
        options.with_aes_encryption(AesMode::Aes256, &r.password)
    } else {
        options
            .with_deprecated_encryption(r.password.as_bytes())
            .map_err(zip_error)?
    };
    let total: u64 = items
        .iter()
        .filter(|item| item.symlink_target.is_none() && item.metadata.is_file())
        .map(|item| item.metadata.len())
        .sum();
    let roots: HashSet<&Path> = paths.iter().map(PathBuf::as_path).collect();
    let mut warnings = WarningThrottle::new();
    let mut completed = 0u64;
    let mut timer = Instant::now();
    let mut buffer = [0u8; 65536];
    for (index, item) in items.iter().enumerate() {
        let path = &item.path;
        let name = &item.name;
        let meta = &item.metadata;
        let opts = options
            .last_modified_time(zip_time(meta))
            .unix_permissions(meta.permissions().mode())
            .large_file(meta.len() >= 0xffff_ffff);
        if let Some(target) = &item.symlink_target {
            let target = target
                .to_str()
                .ok_or_else(|| format!("符号链接目标不是有效的 UTF-8：{name}"))?;
            writer.add_symlink(name, target, opts).map_err(zip_error)?;
        } else if meta.is_dir() {
            writer.add_directory(name, opts).map_err(zip_error)?;
        } else {
            let mut input = match fs::File::open(path) {
                Ok(file) => file,
                Err(e)
                    if e.kind() == io::ErrorKind::NotFound && !roots.contains(path.as_path()) =>
                {
                    warnings.warn(format!("已跳过压缩过程中移除的文件：{name}"));
                    continue;
                }
                Err(e) => return Err(e.to_string()),
            };
            writer.start_file(name, opts).map_err(zip_error)?;
            loop {
                if CANCELLED.load(Ordering::Relaxed) {
                    return Err("任务已取消".into());
                }
                let count = input.read(&mut buffer).map_err(|e| e.to_string())?;
                if count == 0 {
                    break;
                }
                writer
                    .write_all(&buffer[..count])
                    .map_err(|e| e.to_string())?;
                completed = completed.saturating_add(count as u64);
                if timer.elapsed().as_millis() >= 100 {
                    emit(
                        json!({"event":"progress","percent":((completed as u128 * 99) / total.max(1) as u128).min(99),"message":"正在压缩…"}),
                    );
                    timer = Instant::now();
                }
            }
        }
        if index % 32 == 0 && total == 0 {
            emit(
                json!({"event":"progress","percent":((index+1)*99/items.len().max(1)),"message":"正在压缩…"}),
            );
        }
    }
    warnings.finish();
    let mut output = writer.finish().map_err(zip_error)?;
    output.flush().map_err(|e| e.to_string())?;
    output.get_ref().sync_all().map_err(|e| e.to_string())?;
    Ok(())
}

pub fn split(path: &Path, megabytes: u64) -> Result<()> {
    let mut input = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut remaining = input.metadata().map_err(|e| e.to_string())?.len();
    let mut volume = 1;
    while remaining > 0 {
        let count = remaining.min(megabytes * 1024 * 1024);
        let output = fs::File::create(format!("{}.{volume:03}", path.display()))
            .map_err(|e| e.to_string())?;
        copy_stream((&mut input).take(count), output)?;
        remaining -= count;
        volume += 1;
    }
    fs::remove_file(path).map_err(|e| e.to_string())?;
    Ok(())
}

pub fn extract(r: &Request, path: &Path, destination: &Path) -> Result<()> {
    let (mut archive, _staging) = open_archive(path)?;
    for index in 0..archive.len() {
        let mut file = archive
            .by_index_decrypt(index, r.password.as_bytes())
            .map_err(zip_error)?;
        let name = file.name().map_err(zip_error)?.into_owned();
        if r.action == "preview" && name != r.member {
            continue;
        }
        if !safe_member(&name) {
            return Err(format!("不安全的归档路径：{name}"));
        }
        let out = destination.join(&name);
        let symlink = file
            .unix_mode()
            .is_some_and(|mode| mode & 0o170000 == 0o120000);
        if symlink {
            fs::create_dir_all(out.parent().unwrap()).map_err(|e| e.to_string())?;
            if file.size() > 64 * 1024 {
                return Err(format!("符号链接目标过长：{name}"));
            }
            let mut target = String::new();
            file.take(64 * 1024)
                .read_to_string(&mut target)
                .map_err(|e| e.to_string())?;
            if !safe_link_target(&name, &target) {
                return Err(format!("不安全的符号链接目标：{name}"));
            }
            std::os::unix::fs::symlink(target, &out).map_err(|e| e.to_string())?;
        } else if file.is_dir() {
            fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        } else {
            fs::create_dir_all(out.parent().unwrap()).map_err(|e| e.to_string())?;
            let mut writer = fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&out)
                .map_err(|e| e.to_string())?;
            copy_stream(&mut file, &mut writer)?;
            if let Some(modified) = file.last_modified().and_then(system_time) {
                writer
                    .set_times(fs::FileTimes::new().set_modified(modified))
                    .map_err(|e| e.to_string())?;
            }
            if let Some(mode) = file.unix_mode() {
                fs::set_permissions(&out, fs::Permissions::from_mode(mode & 0o777))
                    .map_err(|e| e.to_string())?;
            }
        }
    }
    Ok(())
}

pub fn test(r: &Request, path: &Path) -> Result<()> {
    let (mut archive, _staging) = open_archive(path)?;
    for index in 0..archive.len() {
        let mut file = archive
            .by_index_decrypt(index, r.password.as_bytes())
            .map_err(zip_error)?;
        copy_stream(&mut file, io::sink())?;
    }
    Ok(())
}
