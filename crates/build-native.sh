#!/usr/bin/env bash
#
# build-native.sh: build the Rust core for iOS and Android, generate the UniFFI Swift
# and Kotlin bindings, and put everything where the apps expect it.
#
# Usage:
#   ./crates/build-native.sh             # bindings, iOS and Android
#   ./crates/build-native.sh ios         # bindings and FillingFFI.xcframework
#   ./crates/build-native.sh android     # bindings and jniLibs
#
# Bindings and libraries always come from the same run: UniFFI checks at startup that
# they match. All outputs are gitignored.
#
# Needs the rustup targets below, Xcode, cargo-ndk and an Android NDK.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

lib=filling_native
ios_core=apps/ios/FillingCore
android_main=apps/android/core/src/main
ios_targets=(aarch64-apple-ios aarch64-apple-ios-sim)
android_abis=(arm64-v8a armeabi-v7a x86_64)

step() { printf '\n==> %s\n' "$*" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bindings() {
    step "Swift and Kotlin bindings"
    cargo build -q -p filling-native --features bindgen
    local host="target/debug/lib$lib.dylib" language
    for language in swift kotlin; do
        cargo run -q -p filling-native --features bindgen --bin uniffi-bindgen -- \
            generate --library "$host" --language "$language" --no-format --out-dir "$tmp/$language"
    done
}

ios() {
    export IPHONEOS_DEPLOYMENT_TARGET=16.4
    local target args=()
    mkdir -p "$ios_core/Sources/FillingCore" "$tmp/headers"
    cp "$tmp/swift/$lib.swift" "$ios_core/Sources/FillingCore/"
    cp "$tmp/swift/${lib}FFI.h" "$tmp/headers/"
    cp "$tmp/swift/${lib}FFI.modulemap" "$tmp/headers/module.modulemap"
    for target in "${ios_targets[@]}"; do
        step "iOS $target"
        cargo build -q --release --target "$target" -p filling-native
        args+=(-library "target/$target/release/lib$lib.a" -headers "$tmp/headers")
    done
    rm -rf "$ios_core/FillingFFI.xcframework"
    xcodebuild -create-xcframework "${args[@]}" -output "$ios_core/FillingFFI.xcframework" >/dev/null
}

android() {
    : "${ANDROID_NDK_HOME:=${ANDROID_NDK_ROOT:-$HOME/Library/Android/sdk/ndk/27.1.12297006}}"
    export ANDROID_NDK_HOME
    step "Android ${android_abis[*]}"
    rm -rf "$android_main/java/uniffi" "$android_main/jniLibs"
    mkdir -p "$android_main/java" "$android_main/jniLibs"
    cp -R "$tmp/kotlin/uniffi" "$android_main/java/"
    cargo ndk "${android_abis[@]/#/--target=}" --platform 24 -o "$android_main/jniLibs" \
        build -q --release -p filling-native
}

case "${1:-all}" in
    all) bindings; ios; android ;;
    ios) bindings; ios ;;
    android) bindings; android ;;
    *) sed -n '3,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 1 ;;
esac

step "Done."
