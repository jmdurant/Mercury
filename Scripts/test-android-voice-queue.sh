#!/bin/bash
# Run against a fresh debug install on a disposable emulator.
set -euo pipefail
[[ "${1:-}" == --serial && "${2:-}" =~ ^emulator-[0-9]+$ ]] || { echo "Usage: $0 --serial emulator-5554" >&2; exit 2; }
serial="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/Scripts/android-environment.sh"
tools="$ANDROID_HOME/build-tools/37.0.0"
sdk="$ANDROID_HOME/platforms/android-37.0/android.jar"
adb="$ANDROID_HOME/platform-tools/adb"
src="$root/Tests/AndroidVoiceQueue"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
"$JAVA_HOME/bin/javac" --release 17 -cp "$sdk" -d . "$src/VoiceQueue.java"
"$tools/d8" --min-api 29 --lib "$sdk" com/doctordurant/agentvoicequeue/VoiceQueue.class
"$tools/aapt" package -M "$src/AndroidManifest.xml" -I "$sdk" -F unsigned.apk
"$tools/aapt" add unsigned.apk classes.dex
"$tools/apksigner" sign --ks "$HOME/.android/debug.keystore" --ks-pass pass:android --out queue.apk unsigned.apk
"$adb" -s "$serial" install --no-incremental -r queue.apk
result="$("$adb" -s "$serial" shell am instrument -w com.doctordurant.agentvoicequeue/.VoiceQueue)"
echo "$result"
[[ "$result" == *"result=PASS"* && "$result" == *"INSTRUMENTATION_CODE: 0"* ]]
