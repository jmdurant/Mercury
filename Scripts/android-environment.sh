#!/bin/bash
# Shared, process-local toolchain selection for Android builds.
# Do not mutate the user's global Java, Swift, or Android SDK configuration.
aod_is_jdk21() {
    [[ -x "$1/bin/java" && -r "$1/release" ]] || return 1
    case "$(<"$1/release")" in
        *'JAVA_VERSION="21.'*|*'JAVA_VERSION="21"'*|*'JAVA_VERSION="21-'*) return 0 ;;
        *) return 1 ;;
    esac
}

aod_jdk="${AOD_JAVA_HOME:-${JAVA_HOME:-}}"
if [[ -z "${AOD_JAVA_HOME:-}" ]] && ! aod_is_jdk21 "$aod_jdk"; then
    for candidate in /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
                     /usr/local/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home; do
        if aod_is_jdk21 "$candidate"; then aod_jdk="$candidate"; break; fi
    done
fi
if ! aod_is_jdk21 "$aod_jdk"; then
    echo 'Install JDK 21 and set AOD_JAVA_HOME or JAVA_HOME to its Home directory.' >&2
    return 1 2>/dev/null || exit 1
fi
export JAVA_HOME="$aod_jdk"
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export ANDROID_NDK_HOME="${AOD_ANDROID_NDK_HOME:-${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/30.0.16248370}}"
if [[ ! -f "$ANDROID_NDK_HOME/source.properties" || ! -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" ]]; then
    echo 'Install Android NDK r30 (30.0.16248370), or set AOD_ANDROID_NDK_HOME to its directory.' >&2
    return 1 2>/dev/null || exit 1
fi
export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
unset aod_jdk candidate
unset -f aod_is_jdk21
