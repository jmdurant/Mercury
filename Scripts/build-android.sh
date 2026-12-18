#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
    echo 'Usage: bash Scripts/build-android.sh [--release] [Gradle options]'
    exit 0
fi

repo="$(cd "$(dirname "$0")/.." && pwd)"
source "$repo/Scripts/android-environment.sh"
export SKIP_COMMAND_OVERRIDE="$repo/Scripts/skip-android-toolchain.sh"
export SKIP_EXPORT_DEBUG_INFO=line-tables

command -v skip >/dev/null || { echo 'Install Skip: brew install skiptools/skip/skip' >&2; exit 1; }
test -x "$JAVA_HOME/bin/java" || { echo 'Set JAVA_HOME to a JDK 21 installation.' >&2; exit 1; }

# Preflight Swift compilation & skipstone transpilation before Gradle packaging.
android_preflight_sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
swift build --triple arm64-apple-ios --sdk "$android_preflight_sdk" \
    --package-path "$repo/agentondemand-android" --jobs 2

mode=debug
if [[ "${1:-}" == --release ]]; then mode=release; shift; fi
default_output="$repo/build/android"
if [[ "${AOD_WEAR:-0}" == 1 ]]; then default_output="$repo/build/android-wear"; fi
output="${AOD_ANDROID_OUTPUT:-$default_output}"
mkdir -p "$output/tmp"
output="$(cd "$output" && pwd -P)"
export TMPDIR="$output/tmp/"

gradle_heap=2g
if [[ "$mode" == release ]]; then gradle_heap=4g; fi
gradle_jvm_args="-Xmx$gradle_heap -XX:MaxMetaspaceSize=1g -Djava.io.tmpdir=\"$output/tmp\""

gradle_cmd="$repo/agentondemand-android/Android/gradlew"
if [[ ! -x "$gradle_cmd" ]]; then
    gradle_cmd="$(command -v gradle)"
fi

if [[ "$mode" == release ]]; then
    "$gradle_cmd" -p "$repo/agentondemand-android/Android" :app:assembleRelease :app:bundleRelease --console=plain \
        "-Dorg.gradle.jvmargs=$gradle_jvm_args" "$@"
    cp "$repo/agentondemand-android/.build/Android/app/outputs/apk/release/app-release.apk" "$output/AgentOnDemandAndroid-release.apk"
    cp "$repo/agentondemand-android/.build/Android/app/outputs/bundle/release/app-release.aab" "$output/AgentOnDemandAndroid-release.aab"
    echo "AAB: $output/AgentOnDemandAndroid-release.aab"
    echo "APK: $output/AgentOnDemandAndroid-release.apk"
else
    "$gradle_cmd" -p "$repo/agentondemand-android/Android" :app:assembleDebug --console=plain \
        "-Dorg.gradle.jvmargs=$gradle_jvm_args" "$@"
    cp "$repo/agentondemand-android/.build/Android/app/outputs/apk/debug/app-debug.apk" "$output/AgentOnDemandAndroid-debug.apk"
    echo "APK: $output/AgentOnDemandAndroid-debug.apk"
fi
