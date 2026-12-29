#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$ROOT/luna-sideloading-core"
TARGET_DIR="$CORE/target"
OUTPUT_DIR="$CORE/build"

if ! command -v cargo >/dev/null 2>&1; then
  echo "Rust toolchain is missing; installing the minimal stable toolchain."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  # shellcheck disable=SC1091
  source "$HOME/.cargo/env"
fi

command -v rustup >/dev/null 2>&1 || { echo "rustup is required to build Luna's pairing core." >&2; exit 1; }
# IPA/device builds only need aarch64-apple-ios; building both simulator
# targets (incl. Intel x86_64) tripled Rust time for slices the IPA discards.
DEVICE_ONLY="${LUNA_SIDELOADING_DEVICE_ONLY:-0}"
if ! rustup toolchain list | grep -q '^stable'; then
  rustup toolchain install stable --profile minimal
fi
rustup default stable >/dev/null
rustup component add llvm-tools-preview --toolchain stable >/dev/null 2>&1 || true
if [[ "$DEVICE_ONLY" == "1" ]]; then
  rustup target add aarch64-apple-ios
else
  rustup target add aarch64-apple-ios x86_64-apple-ios aarch64-apple-ios-sim
fi

MANIFEST="$CORE/Cargo.toml"
cargo build --manifest-path "$MANIFEST" --release --target aarch64-apple-ios
mkdir -p "$OUTPUT_DIR"
cp "$TARGET_DIR/aarch64-apple-ios/release/libluna_sideloading_core.a" "$OUTPUT_DIR/libluna_sideloading_core-device.a"
if [[ "$DEVICE_ONLY" != "1" ]]; then
  cargo build --manifest-path "$MANIFEST" --release --target x86_64-apple-ios
  cargo build --manifest-path "$MANIFEST" --release --target aarch64-apple-ios-sim
  lipo -create \
    "$TARGET_DIR/x86_64-apple-ios/release/libluna_sideloading_core.a" \
    "$TARGET_DIR/aarch64-apple-ios-sim/release/libluna_sideloading_core.a" \
    -output "$OUTPUT_DIR/libluna_sideloading_core-simulator.a"
else
  # Xcode declares the simulator archive as a phase output; device builds
  # never link it, so a placeholder satisfies the build system.
  cp "$OUTPUT_DIR/libluna_sideloading_core-device.a" "$OUTPUT_DIR/libluna_sideloading_core-simulator.a"
fi

# Fail before Xcode's final link if the generated archives do not actually export
# the C ABI consumed by Swift. This catches stale, wrong-target, or incomplete archives.
DEVICE_LIB="$OUTPUT_DIR/libluna_sideloading_core-device.a"
SIMULATOR_LIB="$OUTPUT_DIR/libluna_sideloading_core-simulator.a"
REQUIRED_SYMBOLS=(
  luna_pairing_prepare
  luna_pairing_accept_fd
  luna_pairing_cancel_new
  luna_pairing_cancel_signal
  luna_pairing_cancel_free
  luna_pairing_run_host
  luna_pairing_state_free
  luna_pairing_string_free
  luna_pairing_bytes_free
  luna_lockdown_list_apps
  luna_lockdown_install_ipa
  luna_rsd_probe
  luna_rsd_install_ipa
  luna_rsd_list_apps
  luna_loopback_check
  luna_wireguard_start
  luna_wireguard_stop
  luna_wireguard_status
)

# macOS 26's lipo requires the input archive before -verify_arch.
lipo "$DEVICE_LIB" -verify_arch arm64
if [[ "$DEVICE_ONLY" != "1" ]]; then
  lipo "$SIMULATOR_LIB" -verify_arch arm64 x86_64
fi
# Rust 1.101+ emits LLVM bitcode attributes that the older Apple nm shipped
# with Xcode 26 cannot parse. Use the llvm-nm bundled with the exact rustc
# toolchain that produced these archives, avoiding a host-toolchain mismatch.
RUST_HOST="$(rustc -vV | sed -n 's/^host: //p')"
RUST_LLVM_NM="$(rustc --print sysroot)/lib/rustlib/$RUST_HOST/bin/llvm-nm"
if [[ ! -x "$RUST_LLVM_NM" ]]; then
  echo "::error::Rust's matching llvm-nm is unavailable at $RUST_LLVM_NM." >&2
  exit 1
fi
DEVICE_SYMBOLS="$("$RUST_LLVM_NM" --extern-only --defined-only "$DEVICE_LIB")"
for symbol in "${REQUIRED_SYMBOLS[@]}"; do
  if ! grep -Eq "[[:space:]]_${symbol}$" <<< "$DEVICE_SYMBOLS"; then
    echo "::error::The iOS native core does not export required C ABI symbol '${symbol}'." >&2
    exit 1
  fi
done

echo "Validated all ${#REQUIRED_SYMBOLS[@]} Swift-facing C ABI exports in the iOS device archive."
echo "Built Luna's MIT-idevice RemotePairing and BSD-3-Clause BoringTun Loopback core for iOS devices and simulators."
