//! 本地 HTTP Range 网关：把媒体文件以带 `Content-Length` 与 `Range`
//! 的 HTTP 资源暴露给 mpv。等价现有 Dart `LocalGateway`
//! （`haze/lib/gateway/local_gateway.dart`），并修复其已知问题：
//!
//! - 非法 Range 回 416（Dart 版按 200 全量发送或可能挂起）；
//! - 源注册/注销成对生效（Dart 版 `unregisterAll` 无调用方、源只增不删）；
//! - token 不进日志（本实现不记录请求路径），比较为常数时间；
//! - 并发 `ensure_started` 原子化（Dart 版有 bind 竞态）。
//!
//! 只绑 127.0.0.1、系统分配端口。文件读取经 [`ByteSource`] 抽象：
//! 主机/桌面用 [`FsSource`]，Android SAF / content:// 实现后补。

use std::collections::HashMap;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

const CHUNK_SIZE: usize = 256 * 1024;
const MAX_HEADER_BYTES: usize = 16 * 1024;

/// 一个可经网关暴露的媒体条目。差别只在「怎么读一段字节」。
pub trait ByteSource: Send + Sync {
    fn size(&self) -> u64;
    fn mime(&self) -> &str;
    /// 读取 `[offset, offset+len)`，可短读（文件尾），不得越界 panic。
    fn read_range(&self, offset: u64, len: usize) -> io::Result<Vec<u8>>;
}

/// 主机/桌面实现：普通文件。
pub struct FsSource {
    path: PathBuf,
    size: u64,
    mime: String,
}

impl FsSource {
    pub fn new(path: PathBuf, mime: String) -> io::Result<Self> {
        let size = std::fs::metadata(&path)?.len();
        Ok(Self { path, size, mime })
    }
}

impl ByteSource for FsSource {
    fn size(&self) -> u64 {
        self.size
    }
    fn mime(&self) -> &str {
        &self.mime
    }
    fn read_range(&self, offset: u64, len: usize) -> io::Result<Vec<u8>> {
        let mut file = File::open(&self.path)?;
        file.seek(SeekFrom::Start(offset))?;
        let mut buf = vec![0u8; len];
        let mut filled = 0;
        while filled < len {
            let n = file.read(&mut buf[filled..])?;
            if n == 0 {
                break;
            }
            filled += n;
        }
        buf.truncate(filled);
        Ok(buf)
    }
}

/// 内存实现：测试与小资源用。
pub struct MemorySource {
    data: Vec<u8>,
    mime: String,
}

impl MemorySource {
    pub fn new(data: Vec<u8>, mime: String) -> Self {
        Self { data, mime }
    }
}

impl ByteSource for MemorySource {
    fn size(&self) -> u64 {
        self.data.len() as u64
    }
    fn mime(&self) -> &str {
        &self.mime
    }
    fn read_range(&self, offset: u64, len: usize) -> io::Result<Vec<u8>> {
        let start = (offset as usize).min(self.data.len());
        let end = start.saturating_add(len).min(self.data.len());
        Ok(self.data[start..end].to_vec())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RangeOutcome {
    /// 无 Range 头：200 全量。
    Full,
    /// 合法区间（含闭区间端点）：206。
    Partial { start: u64, end: u64 },
    /// 非法或不可满足：416。
    Unsatisfiable,
}

/// 解析单区间 `Range: bytes=...`。多区间只取第一个（与 Dart 版一致，
/// mpv 只发单区间）。非法格式一律 416，不静默降级为 200。
pub fn parse_range(header: Option<&str>, size: u64) -> RangeOutcome {
    let Some(header) = header else {
        return RangeOutcome::Full;
    };
    let Some(spec) = header.trim().strip_prefix("bytes=") else {
        return RangeOutcome::Unsatisfiable;
    };
    let spec = spec.split(',').next().unwrap_or("").trim();
    let Some((first, last)) = spec.split_once('-') else {
        return RangeOutcome::Unsatisfiable;
    };
    if size == 0 {
        return RangeOutcome::Unsatisfiable;
    }
    if first.is_empty() {
        // 后缀区间 bytes=-N：最后 N 字节，N 必须 > 0。
        let Ok(suffix) = last.parse::<u64>() else {
            return RangeOutcome::Unsatisfiable;
        };
        if suffix == 0 {
            return RangeOutcome::Unsatisfiable;
        }
        let start = size.saturating_sub(suffix);
        return RangeOutcome::Partial {
            start,
            end: size - 1,
        };
    }
    let Ok(start) = first.parse::<u64>() else {
        return RangeOutcome::Unsatisfiable;
    };
    if start >= size {
        return RangeOutcome::Unsatisfiable;
    }
    if last.is_empty() {
        return RangeOutcome::Partial {
            start,
            end: size - 1,
        };
    }
    let Ok(end) = last.parse::<u64>() else {
        return RangeOutcome::Unsatisfiable;
    };
    if end < start {
        return RangeOutcome::Unsatisfiable;
    }
    RangeOutcome::Partial {
        start,
        end: end.min(size - 1),
    }
}

fn random_hex(bytes: usize) -> io::Result<String> {
    let mut buf = vec![0u8; bytes];
    getrandom::fill(&mut buf).map_err(|e| io::Error::other(e.to_string()))?;
    Ok(buf.iter().map(|b| format!("{b:02x}")).collect())
}

/// 常数时间比较，避免 token 逐字节时序泄漏。
fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

struct Shared {
    token: String,
    sources: Mutex<HashMap<String, Arc<dyn ByteSource>>>,
}

struct Running {
    port: u16,
    shutdown: Arc<AtomicBool>,
    accept_thread: Option<thread::JoinHandle<()>>,
}

/// 本地网关。`ensure_started` 幂等且并发安全；`stop` 后可再启动
/// （新 token，旧 URL 全部失效）。
pub struct Gateway {
    shared: Arc<Shared>,
    running: Mutex<Option<Running>>,
}

impl Gateway {
    pub fn new() -> io::Result<Self> {
        Ok(Self {
            shared: Arc::new(Shared {
                token: random_hex(16)?,
                sources: Mutex::new(HashMap::new()),
            }),
            running: Mutex::new(None),
        })
    }

    pub fn is_running(&self) -> bool {
        self.running.lock().unwrap().is_some()
    }

    pub fn port(&self) -> Option<u16> {
        self.running.lock().unwrap().as_ref().map(|r| r.port)
    }

    /// 启动（已启动则直接返回现有端口）。锁内完成 bind，
    /// 并发调用不会重复 bind 或互相覆盖。
    pub fn ensure_started(&self) -> io::Result<u16> {
        let mut guard = self.running.lock().unwrap();
        if let Some(r) = guard.as_ref() {
            return Ok(r.port);
        }
        let listener = TcpListener::bind(("127.0.0.1", 0))?;
        listener.set_nonblocking(true)?;
        let port = listener.local_addr()?.port();
        let shutdown = Arc::new(AtomicBool::new(false));
        let shared = Arc::clone(&self.shared);
        let flag = Arc::clone(&shutdown);
        let accept_thread = thread::spawn(move || loop {
            if flag.load(Ordering::Relaxed) {
                break;
            }
            match listener.accept() {
                Ok((stream, _)) => {
                    let shared = Arc::clone(&shared);
                    thread::spawn(move || {
                        let _ = handle_connection(stream, &shared);
                    });
                }
                Err(ref e) if e.kind() == io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(20));
                }
                Err(_) => break,
            }
        });
        *guard = Some(Running {
            port,
            shutdown,
            accept_thread: Some(accept_thread),
        });
        Ok(port)
    }

    pub fn stop(&self) {
        let running = self.running.lock().unwrap().take();
        if let Some(mut r) = running {
            r.shutdown.store(true, Ordering::Relaxed);
            if let Some(t) = r.accept_thread.take() {
                let _ = t.join();
            }
        }
        self.shared.sources.lock().unwrap().clear();
    }

    /// 登记一个源，返回 `(id, url)`。id 用于注销。
    pub fn register(&self, source: Arc<dyn ByteSource>) -> io::Result<(String, String)> {
        let port = self.ensure_started()?;
        let id = random_hex(8)?;
        self.shared
            .sources
            .lock()
            .unwrap()
            .insert(id.clone(), source);
        Ok((
            id.clone(),
            format!("http://127.0.0.1:{port}/s/{}/{id}", self.shared.token),
        ))
    }

    /// 注销单个源，旧 URL 立即 404。返回是否存在过。
    pub fn unregister(&self, id: &str) -> bool {
        self.shared.sources.lock().unwrap().remove(id).is_some()
    }

    pub fn unregister_all(&self) {
        self.shared.sources.lock().unwrap().clear();
    }

    pub fn source_count(&self) -> usize {
        self.shared.sources.lock().unwrap().len()
    }
}

impl Drop for Gateway {
    fn drop(&mut self) {
        self.stop();
    }
}

fn handle_connection(mut stream: TcpStream, shared: &Shared) -> io::Result<()> {
    stream.set_read_timeout(Some(Duration::from_secs(30)))?;
    let mut header_buf = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];
    loop {
        if header_buf.windows(4).any(|w| w == b"\r\n\r\n") {
            break;
        }
        if header_buf.len() > MAX_HEADER_BYTES {
            return respond(&mut stream, 431, &[], b"");
        }
        let n = stream.read(&mut chunk)?;
        if n == 0 {
            return Ok(());
        }
        header_buf.extend_from_slice(&chunk[..n]);
    }
    let header_text = String::from_utf8_lossy(&header_buf);
    let mut lines = header_text.lines();
    let request_line = lines.next().unwrap_or("");
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let path = parts.next().unwrap_or("");

    let mut range_header: Option<String> = None;
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            if name.trim().eq_ignore_ascii_case("range") {
                range_header = Some(value.trim().to_string());
            }
        }
    }

    if method != "GET" && method != "HEAD" {
        return respond(&mut stream, 405, &[("Allow", "GET, HEAD")], b"");
    }

    // /s/<token>/<id>，token 不进日志（本实现不记录路径）。
    let segments: Vec<&str> = path.trim_start_matches('/').split('/').collect();
    if segments.len() != 3
        || segments[0] != "s"
        || !constant_time_eq(segments[1].as_bytes(), shared.token.as_bytes())
    {
        return respond(&mut stream, 404, &[], b"");
    }
    let source = shared
        .sources
        .lock()
        .unwrap()
        .get(segments[2])
        .map(Arc::clone);
    let Some(source) = source else {
        return respond(&mut stream, 404, &[], b"");
    };

    let size = source.size();
    let (status, start, end) = match parse_range(range_header.as_deref(), size) {
        RangeOutcome::Full => (200, 0, size.saturating_sub(1)),
        RangeOutcome::Partial { start, end } => (206, start, end),
        RangeOutcome::Unsatisfiable => {
            let cr = format!("bytes */{size}");
            return respond(
                &mut stream,
                416,
                &[("Content-Range", cr.as_str()), ("Accept-Ranges", "bytes")],
                b"",
            );
        }
    };

    let length = if size == 0 { 0 } else { end - start + 1 };
    let mut headers: Vec<(&str, String)> = vec![
        ("Accept-Ranges", "bytes".to_string()),
        ("Content-Type", source.mime().to_string()),
        ("Content-Length", length.to_string()),
    ];
    if status == 206 {
        headers.push((
            "Content-Range",
            format!("bytes {start}-{end}/{size}"),
        ));
    }
    let header_refs: Vec<(&str, &str)> =
        headers.iter().map(|(k, v)| (*k, v.as_str())).collect();
    write_head(&mut stream, status, &header_refs)?;

    if method == "HEAD" || length == 0 {
        return stream.flush();
    }
    let mut cursor = start;
    while cursor <= end {
        let want = ((end - cursor + 1) as usize).min(CHUNK_SIZE);
        let bytes = source.read_range(cursor, want)?;
        if bytes.is_empty() {
            break;
        }
        stream.write_all(&bytes)?;
        cursor += bytes.len() as u64;
        if bytes.len() < want {
            break;
        }
    }
    stream.flush()
}

fn write_head(stream: &mut TcpStream, status: u16, headers: &[(&str, &str)]) -> io::Result<()> {
    let reason = match status {
        200 => "OK",
        206 => "Partial Content",
        404 => "Not Found",
        405 => "Method Not Allowed",
        416 => "Range Not Satisfiable",
        431 => "Request Header Fields Too Large",
        _ => "Unknown",
    };
    let mut out = format!("HTTP/1.1 {status} {reason}\r\nConnection: close\r\n");
    for (k, v) in headers {
        out.push_str(&format!("{k}: {v}\r\n"));
    }
    out.push_str("\r\n");
    stream.write_all(out.as_bytes())
}

fn respond(
    stream: &mut TcpStream,
    status: u16,
    headers: &[(&str, &str)],
    body: &[u8],
) -> io::Result<()> {
    let len = body.len().to_string();
    let mut all: Vec<(&str, &str)> = headers.to_vec();
    all.push(("Content-Length", len.as_str()));
    write_head(stream, status, &all)?;
    stream.write_all(body)?;
    stream.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn range_full_and_partial() {
        assert_eq!(parse_range(None, 100), RangeOutcome::Full);
        assert_eq!(
            parse_range(Some("bytes=0-9"), 100),
            RangeOutcome::Partial { start: 0, end: 9 }
        );
        assert_eq!(
            parse_range(Some("bytes=90-"), 100),
            RangeOutcome::Partial { start: 90, end: 99 }
        );
        assert_eq!(
            parse_range(Some("bytes=-10"), 100),
            RangeOutcome::Partial { start: 90, end: 99 }
        );
        // end 超界钳制到 size-1。
        assert_eq!(
            parse_range(Some("bytes=90-9999"), 100),
            RangeOutcome::Partial { start: 90, end: 99 }
        );
        // 后缀大于文件：从 0 开始。
        assert_eq!(
            parse_range(Some("bytes=-9999"), 100),
            RangeOutcome::Partial { start: 0, end: 99 }
        );
    }

    #[test]
    fn range_unsatisfiable_cases() {
        for h in [
            "bytes=100-50", // end < start（Dart 版负长度）
            "bytes=-0",     // 后缀 0
            "bytes=100-",   // 起点 == size
            "bytes=101-200",
            "bytes=abc-def",
            "items=0-9",
            "bytes=",
            "bytes=5",
        ] {
            assert_eq!(
                parse_range(Some(h), 100),
                RangeOutcome::Unsatisfiable,
                "{h}"
            );
        }
        assert_eq!(
            parse_range(Some("bytes=0-0"), 0),
            RangeOutcome::Unsatisfiable
        );
    }

    fn request(port: u16, raw: &str) -> String {
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        s.write_all(raw.as_bytes()).unwrap();
        let mut out = Vec::new();
        s.read_to_end(&mut out).unwrap();
        String::from_utf8_lossy(&out).into_owned()
    }

    fn path_of(url: &str) -> String {
        url.splitn(4, '/').nth(3).map(|p| format!("/{p}")).unwrap()
    }

    #[test]
    fn serves_full_partial_head_and_416() {
        let gw = Gateway::new().unwrap();
        let data: Vec<u8> = (0u8..=255).collect();
        let (_id, url) = gw
            .register(Arc::new(MemorySource::new(
                data,
                "audio/mpeg".to_string(),
            )))
            .unwrap();
        let port = gw.port().unwrap();
        let path = path_of(&url);

        let resp = request(port, &format!("GET {path} HTTP/1.1\r\nHost: x\r\n\r\n"));
        assert!(resp.starts_with("HTTP/1.1 200"), "{resp:.80}");
        assert!(resp.contains("Content-Length: 256"));

        let resp = request(
            port,
            &format!("GET {path} HTTP/1.1\r\nHost: x\r\nRange: bytes=10-19\r\n\r\n"),
        );
        assert!(resp.starts_with("HTTP/1.1 206"), "{resp:.80}");
        assert!(resp.contains("Content-Range: bytes 10-19/256"));
        assert!(resp.ends_with(&String::from_utf8_lossy(&(10u8..=19).collect::<Vec<_>>()).into_owned()));

        let resp = request(
            port,
            &format!("GET {path} HTTP/1.1\r\nHost: x\r\nRange: bytes=200-100\r\n\r\n"),
        );
        assert!(resp.starts_with("HTTP/1.1 416"), "{resp:.80}");
        assert!(resp.contains("Content-Range: bytes */256"));

        let resp = request(port, &format!("HEAD {path} HTTP/1.1\r\nHost: x\r\n\r\n"));
        assert!(resp.starts_with("HTTP/1.1 200"));
        assert!(resp.contains("Content-Length: 256"));
        assert!(resp.ends_with("\r\n\r\n"));

        let resp = request(port, &format!("POST {path} HTTP/1.1\r\nHost: x\r\n\r\n"));
        assert!(resp.starts_with("HTTP/1.1 405"));
    }

    #[test]
    fn wrong_token_and_unregister_404() {
        let gw = Gateway::new().unwrap();
        let (id, url) = gw
            .register(Arc::new(MemorySource::new(vec![1, 2, 3], "audio/mpeg".into())))
            .unwrap();
        let port = gw.port().unwrap();
        let path = path_of(&url);

        let bad = format!("/s/{}/{}", "0".repeat(32), id);
        let resp = request(port, &format!("GET {bad} HTTP/1.1\r\nHost: x\r\n\r\n"));
        assert!(resp.starts_with("HTTP/1.1 404"));

        assert!(gw.unregister(&id));
        assert!(!gw.unregister(&id));
        let resp = request(port, &format!("GET {path} HTTP/1.1\r\nHost: x\r\n\r\n"));
        assert!(resp.starts_with("HTTP/1.1 404"));
    }

    #[test]
    fn concurrent_ensure_started_same_port() {
        let gw = Arc::new(Gateway::new().unwrap());
        let mut handles = Vec::new();
        for _ in 0..8 {
            let gw = Arc::clone(&gw);
            handles.push(thread::spawn(move || gw.ensure_started().unwrap()));
        }
        let ports: Vec<u16> = handles.into_iter().map(|h| h.join().unwrap()).collect();
        assert!(ports.iter().all(|p| *p == ports[0]));
        gw.stop();
        assert!(!gw.is_running());
        // stop 后可再启动。
        assert!(gw.ensure_started().unwrap() > 0);
    }

    #[test]
    fn fs_source_reads_range() {
        let dir = std::env::temp_dir().join(format!("haze-gw-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("a.bin");
        std::fs::write(&file, b"0123456789").unwrap();
        let src = FsSource::new(file.clone(), "application/octet-stream".into()).unwrap();
        assert_eq!(src.size(), 10);
        assert_eq!(src.read_range(3, 4).unwrap(), b"3456");
        assert_eq!(src.read_range(8, 100).unwrap(), b"89");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
