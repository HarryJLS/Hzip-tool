//! A short-lived, streaming archive worker. One JSON request on stdin,
//! newline-delimited JSON events on stdout. Passwords never enter argv.
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{self, BufReader, Read, Write},
    path::{Component, Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
    time::{Instant, SystemTime, UNIX_EPOCH},
};

static CANCELLED: AtomicBool = AtomicBool::new(false);
const MAX_LIST_ENTRIES: usize = 1_000_000;
const MAX_STDERR_SAMPLE: usize = 16 * 1024;
const MAX_WARNING_EVENTS: usize = 50;
mod lzip;
mod native_zip;
extern "C" fn cancel(_: libc::c_int) {
    CANCELLED.store(true, Ordering::Relaxed);
}
type Result<T> = std::result::Result<T, String>;

#[derive(Deserialize, Default)]
#[serde(default)]
struct Request {
    action: String,
    paths: Vec<PathBuf>,
    destination: PathBuf,
    format: String,
    zip_method: String,
    zip_encryption: String,
    level: u8,
    threads: usize,
    dictionary_mb: usize,
    solid: bool,
    split_mb: u64,
    password: String,
    header_encryption: bool,
    excludes: Vec<String>,
    member: String,
    merge: bool,
}

#[derive(Serialize, Clone, Debug)]
struct Entry {
    path: String,
    size: u64,
    packed: u64,
    directory: bool,
    encrypted: bool,
    modified: String,
    #[serde(skip)]
    link: bool,
    #[serde(skip)]
    symlink_target: Option<String>,
    #[serde(skip)]
    hard_link: bool,
}

fn emit(value: serde_json::Value) {
    let mut out = io::stdout().lock();
    let _ = writeln!(out, "{value}");
    let _ = out.flush();
}

fn engine() -> Result<PathBuf> {
    if let Some(p) = std::env::var_os("FASTZIP_ENGINE") {
        return Ok(p.into());
    }
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let sibling = exe.parent().unwrap().join("7zz");
    if sibling.exists() {
        return Ok(sibling);
    }
    Err("找不到压缩引擎，请重新运行 scripts/build.sh".into())
}

#[derive(Default, Debug)]
struct StderrReport {
    sample: String,
    truncated: bool,
    missing_paths: Vec<String>,
    missing_count: usize,
    has_other_output: bool,
    first_other_line: Option<String>,
}

fn process_stderr_line(line: &str, expect_missing_path: &mut bool, report: &mut StderrReport) {
    let trimmed = line.trim();
    if trimmed.is_empty() {
        if *expect_missing_path {
            *expect_missing_path = false;
            report.has_other_output = true;
        }
        return;
    }
    if *expect_missing_path {
        *expect_missing_path = false;
        report.missing_count += 1;
        if report.missing_paths.len() < MAX_WARNING_EVENTS {
            report.missing_paths.push(trimmed.to_string());
        }
        return;
    }
    if trimmed.starts_with("WARNING: errno=2") {
        *expect_missing_path = true;
    } else {
        report.has_other_output = true;
        if report.first_other_line.is_none() {
            report.first_other_line = Some(trimmed.to_string());
        }
    }
}

/// Drain the child's entire stderr stream to EOF so 7-Zip never dies from
/// SIGPIPE when warning volume exceeds a pipe buffer, while capping retained
/// bytes in memory and classifying vanished-file warnings (`errno=2`).
fn read_stderr(mut reader: impl Read) -> StderrReport {
    let mut report = StderrReport::default();
    let mut sample_bytes = Vec::new();
    let mut line_bytes = Vec::new();
    let mut line_overflowed = false;
    let mut expect_missing_path = false;
    let mut chunk = [0u8; 8192];
    loop {
        match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                let slice = &chunk[..n];
                if sample_bytes.len() < MAX_STDERR_SAMPLE {
                    let take = (MAX_STDERR_SAMPLE - sample_bytes.len()).min(slice.len());
                    sample_bytes.extend_from_slice(&slice[..take]);
                    if take < slice.len() {
                        report.truncated = true;
                    }
                } else {
                    report.truncated = true;
                }
                for &byte in slice {
                    if byte == b'\n' {
                        if line_overflowed {
                            report.has_other_output = true;
                            expect_missing_path = false;
                            line_overflowed = false;
                        } else {
                            let line = String::from_utf8_lossy(&line_bytes);
                            process_stderr_line(&line, &mut expect_missing_path, &mut report);
                        }
                        line_bytes.clear();
                    } else if byte != b'\r' {
                        if line_bytes.len() < 65536 {
                            line_bytes.push(byte);
                        } else {
                            line_overflowed = true;
                        }
                    }
                }
            }
            Err(_) => break,
        }
    }
    if line_overflowed {
        report.has_other_output = true;
    } else if !line_bytes.is_empty() {
        let line = String::from_utf8_lossy(&line_bytes);
        process_stderr_line(&line, &mut expect_missing_path, &mut report);
    }
    if expect_missing_path {
        report.has_other_output = true;
    }
    report.sample = String::from_utf8_lossy(&sample_bytes).trim().into();
    if report.truncated && !report.sample.is_empty() {
        if let Some(other) = &report.first_other_line
            && !report.sample.contains(other.as_str())
        {
            report.sample.push('\n');
            report.sample.push_str(other);
        }
        report.sample.push_str("\n…（错误日志较长，已截断）");
    }
    report
}

// Read chunks rather than accumulating archive output or payload in RAM.
fn run(
    args: &[String],
    cwd: Option<&Path>,
    password: &str,
    on_line: impl FnMut(&str) -> Result<()>,
) -> Result<()> {
    run_engine(args, cwd, password, false, on_line)
}

fn run_engine(
    args: &[String],
    cwd: Option<&Path>,
    password: &str,
    allow_missing_warnings: bool,
    mut on_line: impl FnMut(&str) -> Result<()>,
) -> Result<()> {
    let mut cmd = Command::new(engine()?);
    cmd.args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    cmd.env("LANG", "en_US.UTF-8").env("LC_ALL", "en_US.UTF-8");
    if let Some(cwd) = cwd {
        cmd.current_dir(cwd);
    }
    let mut child = cmd.spawn().map_err(|e| e.to_string())?;
    if let Some(mut input) = child.stdin.take() {
        // Header and file encryption can prompt separately. An empty password
        // makes unattended requests fail promptly rather than hang on a prompt.
        for _ in 0..4 {
            let _ = writeln!(input, "{password}");
        }
    }
    let stderr = child.stderr.take().unwrap();
    let errors = std::thread::spawn(move || read_stderr(stderr));
    let progress_stream = args.iter().any(|arg| arg == "-bsp1");
    let mut reader = BufReader::new(child.stdout.take().unwrap());
    let mut pending = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut failure = None;
    'read: loop {
        let count = match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                failure = Some(e.to_string());
                break;
            }
        };
        for &byte in &chunk[..count] {
            // `7zz -bsp1` overwrites progress lines with backspaces (`0x08`)
            // rather than `\r`/`\n`; flush on backspace so progress updates do
            // not accumulate into a single oversized line.
            if byte == b'\n' || byte == b'\r' || (progress_stream && byte == 8) {
                if !pending.is_empty() {
                    if let Err(e) = on_line(&String::from_utf8_lossy(&pending)) {
                        failure = Some(e);
                        break 'read;
                    }
                    pending.clear();
                } else if byte == b'\n'
                    && let Err(e) = on_line("")
                {
                    failure = Some(e);
                    break 'read;
                }
            } else if byte != 8 {
                pending.push(byte);
                if pending.len() > 65536 {
                    failure = Some("压缩包中的文件名或记录过长".into());
                    break 'read;
                }
            }
        }
    }
    if failure.is_none()
        && !pending.is_empty()
        && let Err(e) = on_line(&String::from_utf8_lossy(&pending))
    {
        failure = Some(e);
    }
    if failure.is_some() {
        let _ = child.kill();
    }
    let status = child.wait().map_err(|e| e.to_string())?;
    let report = errors.join().unwrap_or_default();
    if CANCELLED.load(Ordering::Relaxed) {
        return Err("任务已取消".into());
    }
    if let Some(e) = failure {
        return Err(e);
    }
    if !status.success() {
        if report.sample.contains("password")
            || report.sample.contains("encrypted")
            || report.sample.contains("Headers Error")
        {
            return Err("PASSWORD:密码错误，或压缩包需要密码".into());
        }
        // 7-Zip exit code 1 denotes non-fatal warnings. When compressing a live
        // directory tree, transient or deleted files can vanish between scan
        // and read (`errno=2`) while the resulting archive remains valid.
        if allow_missing_warnings
            && status.code() == Some(1)
            && report.missing_count > 0
            && !report.has_other_output
        {
            for path in &report.missing_paths {
                emit(json!({"event":"warning", "message":format!("已跳过压缩过程中移除的文件：{path}")}));
            }
            if report.missing_count > report.missing_paths.len() {
                let remaining = report.missing_count - report.missing_paths.len();
                emit(json!({
                    "event":"warning",
                    "count":remaining,
                    "message":format!("另有 {remaining} 项压缩过程中已移除的文件已跳过")
                }));
            }
            return Ok(());
        }
        return Err(if report.sample.is_empty() {
            format!("压缩引擎返回错误：{status}")
        } else {
            report.sample
        });
    }
    Ok(())
}

fn safe_member(name: &str) -> bool {
    !name.is_empty()
        && !name.contains(['\0', '\n', '\r', '\\', ':'])
        && Path::new(name)
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
}

fn entry(record: &HashMap<String, String>) -> Option<Entry> {
    let path = record.get("Path")?.clone();
    let attrs = record.get("Attributes").cloned().unwrap_or_default();
    let symlink_target = record
        .get("Symbolic Link")
        .filter(|target| !target.is_empty())
        .cloned();
    let hard_link = record
        .get("Hard Link")
        .is_some_and(|target| !target.is_empty());
    Some(Entry {
        path,
        size: record.get("Size").and_then(|s| s.parse().ok()).unwrap_or(0),
        packed: record
            .get("Packed Size")
            .and_then(|s| s.parse().ok())
            .unwrap_or(0),
        directory: attrs.starts_with('D') || record.get("Folder").is_some_and(|s| s == "+"),
        encrypted: record.get("Encrypted").is_some_and(|s| s == "+"),
        modified: record.get("Modified").cloned().unwrap_or_default(),
        link: attrs.split_whitespace().any(|s| s.starts_with('l'))
            || symlink_target.is_some()
            || hard_link,
        symlink_target,
        hard_link,
    })
}

fn validate_archive_links(entries: &[Entry]) -> Result<()> {
    let mut links = HashSet::new();
    let mut paths = HashSet::new();
    for entry in entries {
        if !safe_member(&entry.path) {
            return Err(format!("不安全的归档路径：{}", entry.path));
        }
        if !paths.insert(entry.path.as_str()) {
            return Err(format!("归档包含重复路径：{}", entry.path));
        }
        if entry.hard_link {
            return Err(format!("暂不支持解压硬链接：{}", entry.path));
        }
        if let Some(target) = &entry.symlink_target {
            if !safe_link_target(&entry.path, target) {
                return Err(format!("不安全的符号链接目标：{}", entry.path));
            }
            links.insert(entry.path.as_str());
        }
    }
    // A later archive member must not be written through an earlier symlink.
    for entry in entries {
        for ancestor in Path::new(&entry.path).ancestors().skip(1) {
            if let Some(ancestor) = ancestor.to_str()
                && links.contains(ancestor)
            {
                return Err(format!("归档条目不能写入符号链接目录内部：{}", entry.path));
            }
        }
    }
    Ok(())
}

fn safe_link_target(name: &str, target: &str) -> bool {
    if target.is_empty() || target.contains(['\0', '\n', '\r']) {
        return false;
    }
    let mut depth = Path::new(name)
        .parent()
        .map(|parent| {
            parent
                .components()
                .filter(|part| matches!(part, Component::Normal(_)))
                .count()
        })
        .unwrap_or(0);
    for component in Path::new(target).components() {
        match component {
            Component::Normal(_) => depth += 1,
            Component::CurDir => {}
            Component::ParentDir if depth > 0 => depth -= 1,
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return false,
        }
    }
    true
}

fn listing(r: &Request, archive: &Path, publish: bool) -> Result<Vec<Entry>> {
    if is_tar_stream(archive) && !lzip::supported(archive) {
        let (_staging, inner) = decode_tar_stream(archive, &r.password)?;
        return listing(r, &inner, publish);
    }
    if lzip::supported(archive) {
        return lzip::process(archive, None, None, publish);
    }
    let args = vec![
        "l".into(),
        "-slt".into(),
        "-ba".into(),
        "-sccUTF-8".into(),
        "--".into(),
        archive.to_string_lossy().into(),
    ];
    let mut entries = Vec::new();
    let mut record = HashMap::new();
    let mut flush = |record: &mut HashMap<String, String>| -> Result<()> {
        if let Some(e) = entry(record) {
            if entries.len() >= MAX_LIST_ENTRIES {
                return Err(format!(
                    "文件数量超过 {MAX_LIST_ENTRIES}，已停止读取以控制内存"
                ));
            }
            if publish {
                emit(json!({"event":"entry", "entry":e}));
            }
            entries.push(e);
        }
        record.clear();
        Ok(())
    };
    run(&args, None, &r.password, |line| {
        if line.is_empty() {
            return flush(&mut record);
        }
        if let Some((key, value)) = line.split_once(" = ") {
            if key == "Path" && record.contains_key("Path") {
                flush(&mut record)?;
            }
            record.insert(key.into(), value.into());
        }
        Ok(())
    })?;
    flush(&mut record)?;
    Ok(entries)
}

struct Staging(PathBuf);
impl Drop for Staging {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn staging(parent: &Path) -> Result<Staging> {
    fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let p = parent.join(format!(".fastzip-{}-{nonce}", std::process::id()));
    fs::create_dir(&p).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&p, fs::Permissions::from_mode(0o700)).map_err(|e| e.to_string())?;
    }
    Ok(Staging(p))
}

// Move a completed staged file without replacing a racing writer. Rename is
// the primary path because some external/network filesystems do not support
// hard links; the hard-link fallback keeps the no-overwrite guarantee where
// renamex_np is unavailable.
fn publish_file(from: &Path, to: &Path) -> Result<()> {
    if let Err(rename_error) = rename_exclusive(from, to) {
        fs::hard_link(from, to)
            .map_err(|e| format!("无法保存 {}：{rename_error}；{e}", to.display()))?;
        fs::remove_file(from).map_err(|e| format!("无法清理临时文件：{e}"))?;
    }
    Ok(())
}

fn progress(line: &str, last: &mut u8, timer: &mut Instant) {
    if let Some(pos) = line.find('%') {
        let n: String = line[..pos]
            .chars()
            .rev()
            .take_while(|c| c.is_ascii_digit())
            .collect::<String>()
            .chars()
            .rev()
            .collect();
        if let Ok(pct) = n.parse::<u8>()
            && pct != *last
            && timer.elapsed().as_millis() >= 100
        {
            emit(json!({"event":"progress", "percent":pct.min(99), "message":"正在处理文件…"}));
            *last = pct;
            *timer = Instant::now();
        }
    }
}

fn check_path(path: &Path) -> Result<PathBuf> {
    if path.to_string_lossy().contains('\0') {
        return Err("文件路径包含无效字符".into());
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map_err(|e| e.to_string())?
            .join(path)
    };
    let mut normalized = PathBuf::new();
    for component in absolute.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                normalized.pop();
            }
            _ => normalized.push(component.as_os_str()),
        }
    }
    fs::symlink_metadata(&normalized)
        .map_err(|e| format!("无法读取 {}：{e}", normalized.display()))?;
    Ok(normalized)
}

fn common_parent(paths: &[PathBuf]) -> Result<PathBuf> {
    let mut common = paths[0].parent().ok_or("不能压缩根目录")?.to_path_buf();
    while !paths.iter().all(|p| p.starts_with(&common)) {
        if !common.pop() {
            return Err("所选文件没有共同目录".into());
        }
    }
    Ok(common)
}

fn compress(r: &Request) -> Result<PathBuf> {
    if r.paths.is_empty() {
        return Err("请先添加文件".into());
    }
    if !matches!(r.format.as_str(), "zip" | "7z") {
        return Err("压缩格式必须是 ZIP 或 7Z".into());
    }
    if !matches!(r.zip_method.as_str(), "" | "deflate" | "zstd")
        || (r.format != "zip" && !r.zip_method.is_empty() && r.zip_method != "deflate")
    {
        return Err("ZIP 算法必须是 Deflate 或 Zstandard；Zstandard 仅适用于 ZIP".into());
    }
    if !matches!(r.zip_encryption.as_str(), "" | "zipcrypto" | "aes256")
        || (r.format != "zip" && !r.zip_encryption.is_empty())
    {
        return Err("ZIP 加密方式必须是兼容加密（ZipCrypto）或 AES-256".into());
    }
    if r.header_encryption && r.format != "7z" {
        return Err("只有 7Z 支持文件名加密".into());
    }
    if r.split_mb > 1_048_576 {
        return Err("分卷大小不能超过 1 TiB".into());
    }
    if r.header_encryption && r.password.is_empty() {
        return Err("文件名加密需要设置密码".into());
    }
    if !r.destination.is_absolute() {
        return Err("输出路径必须是绝对路径".into());
    }
    if r.destination.exists()
        || r.destination
            .with_extension(format!("{}.001", r.format))
            .exists()
    {
        return Err("目标压缩包已存在，请更改名称".into());
    }
    let mut paths: Vec<_> = r
        .paths
        .iter()
        .map(|p| check_path(p))
        .collect::<Result<_>>()?;
    paths.sort();
    paths.dedup();
    let mut roots: Vec<PathBuf> = Vec::new();
    for path in paths {
        // Sorted paths keep descendants next to their root; checking the
        // last retained root avoids a quadratic scan for many input files.
        if !roots.last().is_some_and(|root| path.starts_with(root)) {
            roots.push(path);
        }
    }
    let paths = roots;
    let common = common_parent(&paths)?;
    let parent = r.destination.parent().ok_or("输出目录无效")?;
    fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    let real_parent = fs::canonicalize(parent).map_err(|e| e.to_string())?;
    // Resolve aliases such as /var -> /private/var and symlinked directories.
    for path in &paths {
        if let Ok(real_path) = fs::canonicalize(path)
            && real_path.is_dir()
            && real_parent.starts_with(&real_path)
        {
            return Err("压缩包不能保存到正在压缩的文件夹内部".into());
        }
    }
    let stage = staging(parent)?;
    let name = r.destination.file_name().ok_or("压缩包名称无效")?;
    let output = stage.0.join(name);
    let threads = r.threads.clamp(1, 8);
    let mut args = vec![
        "a".into(),
        format!("-t{}", r.format),
        format!("-mx={}", r.level.min(9)),
        format!("-mmt={threads}"),
        "-bsp1".into(),
        "-bso1".into(),
        "-sccUTF-8".into(),
        "-y".into(),
    ];
    if r.format == "7z" {
        args.extend([
            format!("-md={}m", r.dictionary_mb.clamp(1, 32)),
            "-mmemuse=256m".into(),
            format!("-ms={}", if r.solid { "on" } else { "off" }),
            "-snl".into(),
        ]);
        if r.header_encryption {
            args.push("-mhe=on".into());
        }
    }
    if !r.password.is_empty() {
        args.push("-p".into());
        if r.format == "zip" {
            args.push(if r.zip_encryption == "aes256" {
                "-mem=AES256".into()
            } else {
                "-mem=ZipCrypto".into()
            });
        }
    }
    let (renames, skipped) = if r.format == "7z" {
        native_zip::validate_sources(r, &paths, &common)?
    } else {
        (Vec::new(), Vec::new())
    };
    // 7-Zip's split volumes cannot be renamed in place. Build an unsplit
    // archive first when a safe-name migration is needed, then split the
    // finished bytes into the same raw .001 volume format.
    let manual_split = r.format == "7z" && r.split_mb > 0 && !renames.is_empty();
    if r.split_mb > 0 && !manual_split {
        args.push(format!("-v{}m", r.split_mb));
    }
    for pattern in &r.excludes {
        if !pattern.is_empty() && !pattern.contains(['\0', '\r', '\n']) {
            args.push(format!("-xr!{pattern}"));
        }
    }
    // Native ZIP skips these entries during collection. 7-Zip scans the
    // source tree itself, so exclude the exact paths it would otherwise add.
    for name in &skipped {
        args.push(format!("-x!{name}"));
    }
    // A line-oriented listfile cannot represent a selected root whose name
    // contains a line break. That rare case uses direct args instead; normal
    // trees still use the listfile to avoid ARG_MAX.
    let direct_inputs = r.format == "7z"
        && paths
            .iter()
            .any(|path| path.to_string_lossy().contains(['\n', '\r']));
    if direct_inputs {
        args.extend(["-scsUTF-8".into(), "--".into(), output.to_string_lossy().into()]);
        for path in &paths {
            let relative = path.strip_prefix(&common).map_err(|e| e.to_string())?;
            args.push(relative.to_string_lossy().into_owned());
        }
    } else {
        // UTF-8 listfile avoids ARG_MAX and preserves spaces / leading '-' names.
        let list = stage.0.join("input-list.txt");
        let mut input = fs::File::create(&list).map_err(|e| e.to_string())?;
        for path in &paths {
            let relative = path.strip_prefix(&common).map_err(|e| e.to_string())?;
            writeln!(input, "{}", relative.display()).map_err(|e| e.to_string())?;
        }
        args.extend([
            "-scsUTF-8".into(),
            output.to_string_lossy().into(),
            format!("@{}", list.display()),
        ]);
    }
    let mut last = 255;
    let mut timer = Instant::now();
    if r.format == "zip" {
        // Rust's streaming ZIP writer needs much less RAM than 7-Zip's
        // parallel ZIP buffers and supports UTF-8 AES passwords.
        native_zip::compress(r, &paths, &common, &output)?;
        if r.split_mb > 0 {
            native_zip::split(&output, r.split_mb)?;
        }
    } else {
        // 7-Zip initially stores the original filesystem names, then renames
        // any path that needs escaping before the finished archive is
        // published. This also runs after a manual split is deferred.
        run_engine(&args, Some(&common), &r.password, true, |line| {
            progress(line, &mut last, &mut timer);
            Ok(())
        })?;
        if !renames.is_empty() {
            native_zip::rename_entries(&output, &renames, &r.password)?;
        }
        if manual_split {
            native_zip::split(&output, r.split_mb)?;
        }
    }
    let mut outputs: Vec<_> = fs::read_dir(&stage.0)
        .map_err(|e| e.to_string())?
        .filter_map(|x| x.ok())
        .map(|x| x.path())
        .filter(|p| p.file_name() != Some(std::ffi::OsStr::new("input-list.txt")))
        .collect();
    outputs.sort();
    if outputs.is_empty() {
        return Err("引擎没有生成压缩包".into());
    }
    let mut committed = Vec::new();
    for file in &outputs {
        let dest = parent.join(file.file_name().unwrap());
        if let Err(e) = publish_file(file, &dest) {
            for p in committed {
                let _ = fs::remove_file(p);
            }
            return Err(e);
        }
        committed.push(dest);
    }
    Ok(committed.remove(0))
}

fn extract(r: &Request, archive: &Path) -> Result<PathBuf> {
    if is_tar_stream(archive) && !lzip::supported(archive) {
        return extract_tar_stream(r, archive);
    }
    let entries = listing(r, archive, false)?;
    validate_archive_links(&entries)?;
    if r.action == "preview" {
        let selected = entries
            .iter()
            .find(|e| e.path == r.member && !e.directory)
            .ok_or("未找到需要预览的文件")?;
        if selected.size > 64 * 1024 * 1024 {
            return Err("单文件预览上限为 64 MB，请先解压此文件".into());
        }
    }
    if !r.destination.is_absolute() {
        return Err("输出目录必须是绝对路径".into());
    }
    if !r.merge && r.destination.exists() {
        return Err("目标目录已存在，请选择新目录".into());
    }
    let parent = if r.merge {
        r.destination.as_path()
    } else {
        r.destination.parent().ok_or("输出目录无效")?
    };
    let stage = staging(parent)?;
    let out = stage.0.join("files");
    let mut args = vec![
        "x".into(),
        "-y".into(),
        "-aos".into(),
        // Link targets and archive descendants are validated before extraction,
        // so allow safe self-referential links such as `loop -> .`.
        "-snld20".into(),
        "-bsp1".into(),
        "-sccUTF-8".into(),
        format!("-mmt={}", r.threads.clamp(1, 8)),
        "-mmemuse=256m".into(),
        format!("-o{}", out.display()),
    ];
    if r.action == "preview" {
        args.push("-spd".into());
    }
    args.extend(["--".into(), archive.to_string_lossy().into()]);
    if r.action == "preview" {
        args.push(r.member.clone());
    }
    let mut last = 255;
    let mut timer = Instant::now();
    if lzip::supported(archive) {
        lzip::process(
            archive,
            Some(&out),
            if r.action == "preview" {
                Some(&r.member)
            } else {
                None
            },
            false,
        )?;
    } else if native_zip::is_zip(archive) && !r.password.is_ascii() {
        native_zip::extract(r, archive, &out)?;
    } else {
        run(&args, None, &r.password, |line| {
            progress(line, &mut last, &mut timer);
            Ok(())
        })?;
    }
    if r.merge {
        for child in fs::read_dir(&out).map_err(|e| e.to_string())? {
            let child = child.map_err(|e| e.to_string())?;
            let mut dest = r.destination.join(child.file_name());
            let base = dest.clone();
            let mut index = 2;
            while dest.exists() {
                dest = base.with_file_name(format!(
                    "{} ({index})",
                    base.file_name().unwrap().to_string_lossy()
                ));
                index += 1;
            }
            // macOS renamex_np's RENAME_EXCL avoids overwrites even in a race.
            rename_exclusive(&child.path(), &dest)?;
        }
    } else {
        rename_exclusive(&out, &r.destination)?;
    }
    Ok(if r.action == "preview" {
        r.destination.join(&r.member)
    } else {
        r.destination.clone()
    })
}

fn is_tar_stream(archive: &Path) -> bool {
    let name = archive
        .file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .to_lowercase();
    [
        ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tbz", ".tar.xz", ".txz", ".tar.lz",
    ]
    .iter()
    .any(|ext| name.ends_with(ext))
}

fn extract_tar_stream(r: &Request, archive: &Path) -> Result<PathBuf> {
    let (_staging, inner) = decode_tar_stream(archive, &r.password)?;
    extract(r, &inner)
}
fn decode_tar_stream(archive: &Path, password: &str) -> Result<(Staging, PathBuf)> {
    // Decode the outer stream into a private staging directory, then inspect
    // and extract the contained TAR with the same path/link checks.
    let stage = staging(&std::env::temp_dir())?;
    let outer = stage.0.join("outer");
    let args = vec![
        "x".into(),
        "-y".into(),
        format!("-o{}", outer.display()),
        "--".into(),
        archive.to_string_lossy().into(),
    ];
    run(&args, None, password, |_| Ok(()))?;
    let files: Vec<_> = fs::read_dir(&outer)
        .map_err(|e| e.to_string())?
        .filter_map(|x| x.ok())
        .map(|x| x.path())
        .collect();
    if files.len() != 1 || !files[0].is_file() {
        return Err("无法识别压缩流中的 TAR 文件".into());
    }
    Ok((stage, files[0].clone()))
}

fn rename_exclusive(from: &Path, to: &Path) -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        use std::os::unix::ffi::OsStrExt;
        let from =
            std::ffi::CString::new(from.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
        let to = std::ffi::CString::new(to.as_os_str().as_bytes()).map_err(|e| e.to_string())?;
        let result = unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) };
        if result != 0 {
            return Err(io::Error::last_os_error().to_string());
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        if to.exists() {
            return Err("目标已存在".into());
        }
        fs::rename(from, to).map_err(|e| e.to_string())
    }
}

fn execute(r: &Request) -> Result<()> {
    if r.password.contains(['\n', '\r', '\0']) {
        return Err("密码不能包含换行符".into());
    }
    let started = Instant::now();
    emit(json!({"event":"progress", "percent":0, "message":"正在准备…"}));
    let output = match r.action.as_str() {
        "compress" => compress(r)?,
        "list" | "extract" | "preview" | "test" => {
            let archive = check_path(r.paths.first().ok_or("请选择压缩包")?)?;
            match r.action.as_str() {
                "list" => {
                    let entries = listing(r, &archive, true)?;
                    emit(
                        json!({"event":"result", "output":archive, "count":entries.len(),
                        "size":entries.iter().map(|e| e.size).sum::<u64>(), "seconds":started.elapsed().as_secs_f64()}),
                    );
                    return Ok(());
                }
                "test" => {
                    let args = vec![
                        "t".into(),
                        "-bsp1".into(),
                        "-sccUTF-8".into(),
                        format!("-mmt={}", r.threads.clamp(1, 8)),
                        "--".into(),
                        archive.to_string_lossy().into(),
                    ];
                    let mut last = 255;
                    let mut timer = Instant::now();
                    if lzip::supported(&archive) {
                        lzip::process(&archive, None, None, false)?;
                    } else if native_zip::is_zip(&archive) && !r.password.is_ascii() {
                        native_zip::test(r, &archive)?;
                    } else {
                        run(&args, None, &r.password, |line| {
                            progress(line, &mut last, &mut timer);
                            Ok(())
                        })?;
                    }
                    archive
                }
                _ => extract(r, &archive)?,
            }
        }
        _ => return Err("未知操作".into()),
    };
    emit(json!({"event":"result", "output":output, "seconds":started.elapsed().as_secs_f64()}));
    Ok(())
}

fn main() {
    unsafe {
        libc::setpgid(0, 0);
        libc::signal(libc::SIGTERM, cancel as *const () as usize);
        libc::signal(libc::SIGINT, cancel as *const () as usize);
    }
    let mut input = String::new();
    let parsed = io::stdin()
        .lock()
        .take(1_048_577)
        .read_to_string(&mut input)
        .map_err(|e| e.to_string())
        .and_then(|_| {
            if input.len() > 1_048_576 {
                return Err("请求过大".into());
            }
            serde_json::from_str::<Request>(&input).map_err(|e| e.to_string())
        });
    let result = parsed.and_then(|r| execute(&r));
    if let Err(error) = result {
        let kind = if error.starts_with("PASSWORD:") {
            "password"
        } else if CANCELLED.load(Ordering::Relaxed) {
            "cancelled"
        } else {
            "error"
        };
        emit(
            json!({"event":"error", "kind":kind, "message":error.trim_start_matches("PASSWORD:")}),
        );
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_archive_escape_paths() {
        for path in [
            "../evil",
            "/tmp/evil",
            "a/../../evil",
            "C:\\evil",
            "a\nb",
            "a\\..\\evil",
        ] {
            assert!(!safe_member(path), "{path}");
        }
        for path in ["照片/旅行.jpg", "folder/a.txt", "./file", "--name"] {
            assert!(safe_member(path), "{path}");
        }
    }
    #[test]
    fn excludes_links_in_metadata() {
        let record = HashMap::from([
            ("Path".into(), "a".into()),
            ("Attributes".into(), "A lrwxr-xr-x".into()),
            ("Symbolic Link".into(), "b".into()),
        ]);
        let entry = entry(&record).unwrap();
        assert!(entry.link);
        assert_eq!(entry.symlink_target.as_deref(), Some("b"));
    }
    #[test]
    fn accepts_only_links_that_stay_inside_archive() {
        assert!(safe_link_target("folder/link", "../target"));
        assert!(safe_link_target("link", "folder/target"));
        assert!(!safe_link_target("folder/link", "../../outside"));
        assert!(!safe_link_target("link", "/tmp/outside"));
        assert!(!safe_link_target("link", ""));
    }
    #[test]
    fn stderr_reader_drains_large_missing_file_warnings() {
        let mut raw = String::new();
        for i in 0..400 {
            raw.push_str(&format!(
                "\nWARNING: errno=2 : No such file or directory\ncode/project/very/long/subpath/file_{i:04}.md\n\n"
            ));
        }
        assert!(raw.len() > MAX_STDERR_SAMPLE);
        let report = read_stderr(io::Cursor::new(raw.as_bytes()));
        assert!(report.truncated);
        assert!(!report.has_other_output);
        assert_eq!(report.missing_count, 400);
        assert_eq!(report.missing_paths.len(), MAX_WARNING_EVENTS);
        assert!(report.sample.contains("已截断"));
    }
    #[test]
    fn stderr_reader_detects_non_missing_errors_past_sample_limit() {
        let mut raw = String::new();
        for i in 0..300 {
            raw.push_str(&format!(
                "\nWARNING: errno=2 : No such file or directory\ncode/project/subpath/file_{i:04}.md\n\n"
            ));
        }
        raw.push_str("\nWARNING: errno=13 : Permission denied\ncode/project/secret.txt\n\n");
        let report = read_stderr(io::Cursor::new(raw.as_bytes()));
        assert!(report.truncated);
        assert!(report.has_other_output);
        assert_eq!(report.missing_count, 300);
    }
}
