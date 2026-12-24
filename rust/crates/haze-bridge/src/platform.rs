//! 平台回调注入：Rust 需要 Android 平台数据（SAF 列举、content URI
//! 区间读、文件头）时，经 FRB StreamSink 把请求发给 Dart，Dart 转发
//! 已有 Kotlin MethodChannel（readRange / readRangeUri / listChildren /
//! readHead）供数，再经同步桥接函数把结果交回，Rust 侧阻塞等待。
//!
//! 为什么不走 JNI 直连 ContentResolver：Rust 侧拿不到 JavaVM 句柄
//! （需新增 ndk-context 初始化与 jni 依赖），且真机无法在此验证；
//! Dart 转发复用现版 Dart 网关/扫描已在真机跑通的同一条通道，
//! 每块字节的通道往返与现版一致，不引入新的吞吐模型。

use std::collections::HashMap;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::Mutex;
use std::time::Duration;

/// 一组挂起的平台请求：发起方阻塞等待，Dart 供数后唤醒。
/// 请求 id 全局单调递增，网关多连接并发读、扫描并行列举互不串扰。
pub struct Pending<T> {
    senders: Mutex<HashMap<i64, Sender<T>>>,
    next_id: AtomicI64,
}

impl<T> Pending<T> {
    pub fn new() -> Self {
        Self {
            senders: Mutex::new(HashMap::new()),
            next_id: AtomicI64::new(1),
        }
    }

    /// 登记一个新请求，返回 (id, 等待端)。调用方随后把请求发给 Dart。
    pub fn begin(&self) -> (i64, Receiver<T>) {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = channel();
        self.senders.lock().unwrap().insert(id, tx);
        (id, rx)
    }

    /// Dart 供数：唤醒等待方。id 不存在（已超时/重复供数）返回 false。
    pub fn complete(&self, id: i64, value: T) -> bool {
        match self.senders.lock().unwrap().remove(&id) {
            Some(tx) => tx.send(value).is_ok(),
            None => false,
        }
    }

    /// 阻塞等待供数，超时注销并报错（不无限挂起网关/扫描线程）。
    pub fn wait(&self, id: i64, rx: Receiver<T>, timeout: Duration) -> Result<T, String> {
        match rx.recv_timeout(timeout) {
            Ok(value) => Ok(value),
            Err(RecvTimeoutError::Timeout) => {
                self.senders.lock().unwrap().remove(&id);
                Err(format!("platform callback timed out after {timeout:?}"))
            }
            Err(RecvTimeoutError::Disconnected) => {
                Err("platform callback channel closed".to_string())
            }
        }
    }

    pub fn pending_count(&self) -> usize {
        self.senders.lock().unwrap().len()
    }
}

impl<T> Default for Pending<T> {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    #[test]
    fn complete_wakes_waiter_and_ids_are_unique() {
        let pending = Arc::new(Pending::<String>::new());
        let (id1, rx1) = pending.begin();
        let (id2, rx2) = pending.begin();
        assert_ne!(id1, id2);
        assert_eq!(pending.pending_count(), 2);

        let p = Arc::clone(&pending);
        let waiter = std::thread::spawn(move || {
            p.wait(id1, rx1, Duration::from_secs(5)).unwrap()
        });
        assert!(pending.complete(id1, "bytes".to_string()));
        assert_eq!(waiter.join().unwrap(), "bytes");
        // 重复供数 / 未知 id 不 panic，返回 false。
        assert!(!pending.complete(id1, "again".to_string()));
        assert!(!pending.complete(9999, "nope".to_string()));
        assert!(pending.complete(id2, "list".to_string()));
        assert_eq!(
            pending.wait(id2, rx2, Duration::from_secs(5)).unwrap(),
            "list"
        );
        assert_eq!(pending.pending_count(), 0);
    }

    #[test]
    fn wait_times_out_and_unregisters() {
        let pending = Pending::<Vec<u8>>::new();
        let (id, rx) = pending.begin();
        let err = pending
            .wait(id, rx, Duration::from_millis(30))
            .unwrap_err();
        assert!(err.contains("timed out"), "{err}");
        assert_eq!(pending.pending_count(), 0, "超时后注销，迟到供数被拒");
        assert!(!pending.complete(id, vec![1]));
    }
}
