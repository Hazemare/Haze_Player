#!/bin/bash
# 构建 Rust 核心 Android arm64 .so 并放入 jniLibs。
# 前置：rustup + cargo-ndk 已装（见 docs/RUST-REWRITE.md），
# ANDROID_NDK_HOME 指向 NDK 目录。生成代码（FRB）已进版本库，
# 本脚本不跑 codegen。
set -euo pipefail
cd "$(dirname "$0")/../.."

: "${ANDROID_NDK_HOME:?请设置 ANDROID_NDK_HOME 指向 Android NDK 目录}"
export PATH="$HOME/workspace/tools/rust/cargo/bin:$PATH"
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/workspace/tools/rust/rustup}"
export CARGO_HOME="${CARGO_HOME:-$HOME/workspace/tools/rust/cargo}"

cd rust
cargo ndk -t arm64-v8a \
  -o ../haze/android/app/src/main/jniLibs \
  build -p haze-bridge --release
echo "已生成 haze/android/app/src/main/jniLibs/arm64-v8a/libhaze_bridge.so"
