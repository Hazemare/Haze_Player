//! FRB 接口层：只做类型转换与生命周期管理，业务规则在各核心 crate。
//!
//! 纯决策（haze-core）已切运行路径（同步桥接 + Dart 回退）；
//! Rust 网关/扫描经平台回调供数、开关可切换，默认关待真机验收
//! （见 `haze/lib/core/rust_core.dart` 与设置页「Rust 核心」）。

mod api;
mod platform;
mod frb_generated;
