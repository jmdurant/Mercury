#!/bin/bash
set -euo pipefail

skip_command="${AOD_SKIP_COMMAND:-$(command -v skip)}"
skip_entry="$(realpath "$skip_command")"
skip_binary="$(dirname "$skip_entry")/../macos/skip"
if [[ -x "$skip_binary" ]]; then skip_command="$skip_binary"; fi

if [[ "${1:-}" == android && "${2:-}" == build ]]; then
    shift 2
    repo="$(cd "$(dirname "$0")/.." && pwd)"
    source "$repo/Scripts/android-environment.sh"
    if [[ -n "${AOD_SWIFT_SDK_HOME:-}" ]]; then
        sdk_home="$AOD_SWIFT_SDK_HOME"
    elif [[ -d "$HOME/Library/org.swift.swiftpm/swift-sdks" ]]; then
        sdk_home="$HOME/Library/org.swift.swiftpm/swift-sdks"
    else
        sdk_home="$HOME/.swiftpm/swift-sdks"
    fi
    sdk_home="$(cd "$sdk_home" && pwd -P)"
    export AOD_SWIFT_SDK_HOME="$sdk_home"
    sdk_version="${AOD_SWIFT_ANDROID_VERSION:-6.4.1}"
    case "${AOD_ANDROID_ARCH:-aarch64}" in
        aarch64|x86_64|armv7) triple="${AOD_ANDROID_ARCH:-aarch64}-unknown-linux-android28" ;;
        *) echo 'Choose aarch64, x86_64, or armv7 for AOD_ANDROID_ARCH.' >&2; exit 1 ;;
    esac
    export AOD_ANDROID_TRIPLE="$triple"

    if [[ -n "${AOD_SWIFT_COMMAND:-}" ]]; then
        swift_cmd="$AOD_SWIFT_COMMAND"
    elif command -v swiftly >/dev/null 2>&1 && swiftly run sh -c 'command -v swift' "+$sdk_version" >/dev/null 2>&1; then
        swift_cmd="$(swiftly run sh -c 'command -v swift' "+$sdk_version")"
    else
        swift_cmd=""
        for candidate in \
            "$HOME/Library/Developer/Toolchains/swift-${sdk_version}-RELEASE.xctoolchain/usr/bin/swift" \
            "/Library/Developer/Toolchains/swift-${sdk_version}-RELEASE.xctoolchain/usr/bin/swift"; do
            if [[ -x "$candidate" ]]; then swift_cmd="$candidate"; break; fi
        done
    fi
    [[ -x "$swift_cmd" ]] || { echo "Swift $sdk_version toolchain not found." >&2; exit 1; }
    export AOD_SWIFT_COMMAND="$swift_cmd"

    real_toolchain="$(dirname "$(dirname "$(dirname "$AOD_SWIFT_COMMAND")")")"
    proxy="$repo/.build/android-toolchain/$sdk_version.xctoolchain"
    mkdir -p "$proxy/usr/bin"
    for entry in "$real_toolchain"/*; do
        name="$(basename "$entry")"
        if [[ "$name" != usr && ! -e "$proxy/$name" ]]; then
            ln -s "$entry" "$proxy/$name" 2>/dev/null || test -L "$proxy/$name"
        fi
    done
    for entry in "$real_toolchain/usr"/*; do
        name="$(basename "$entry")"
        if [[ "$name" != bin && ! -e "$proxy/usr/$name" ]]; then
            ln -s "$entry" "$proxy/usr/$name" 2>/dev/null || test -L "$proxy/usr/$name"
        fi
    done
    for entry in "$real_toolchain/usr/bin"/*; do
        name="$(basename "$entry")"
        if [[ "$name" == swift ]]; then entry="$repo/Scripts/swift-android.sh"; fi
        if [[ ! -e "$proxy/usr/bin/$name" ]]; then
            ln -s "$entry" "$proxy/usr/bin/$name" 2>/dev/null || test -L "$proxy/usr/bin/$name"
        fi
    done

    args=()
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == --arch ]]; then shift 2
        else args+=("$1"); shift
        fi
    done
    exec "$skip_command" android build \
        --swift-version "$sdk_version" --swift-sdk-home "$sdk_home" --toolchain "$proxy" \
        --arch "${AOD_ANDROID_ARCH:-aarch64}" "${args[@]}" --jobs "${AOD_BUILD_JOBS:-2}"
fi
exec "$skip_command" "$@"
