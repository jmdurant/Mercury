#!/bin/bash
set -euo pipefail
aod_repo="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd)"
source "$aod_repo/Scripts/android-environment.sh"
# Skip 1.9.16 forwards custom SDK arguments to compilation, but drops them from
# its output-directory query. Apply the same selection to every Swift build call.
# Swift 6.4.1's Swift Build engine loses the JNI initializer of AndroidAssetManager
# in SkipAndroidBridge. Use SwiftPM's native engine for the pinned Android SDK.
case "${1:-}" in
    build|test)
        exec "${AOD_SWIFT_COMMAND:?Missing Swift compiler}" "$@" \
            --build-system native \
            --swift-sdks-path "${AOD_SWIFT_SDK_HOME:?Missing Swift SDK directory}" \
            --swift-sdk "swift-${AOD_SWIFT_ANDROID_VERSION:-6.4.1}-RELEASE_android" \
            --triple "${AOD_ANDROID_TRIPLE:?Missing Android triple}" ;;
    *) exec "${AOD_SWIFT_COMMAND:?Missing Swift compiler}" "$@" ;;
esac
