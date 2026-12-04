#!/usr/bin/env bash
set -euo pipefail
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$sdk" ]]; then sdk=$(sed -n 's/^sdk.dir=//p' android/local.properties); fi
tools="$sdk/build-tools/35.0.0"
mkdir -p out/android
build=android/app/build/outputs
cp "$build/apk/debug/app-debug.apk" out/android/eekrDnevnik-debug.apk
"$tools/apksigner" verify out/android/eekrDnevnik-debug.apk
"$tools/aapt" dump badging out/android/eekrDnevnik-debug.apk | awk '/^package: /{found = ($0 ~ /com\.eekrob\.eekrdnevnik\.debug/)} END {exit !found}'
if [[ -n "${EEKR_ANDROID_KEYSTORE:-}" ]]; then
  cp "$build/apk/release/app-release.apk" out/android/eekrDnevnik.apk
  cp "$build/bundle/release/app-release.aab" out/android/eekrDnevnik.aab
  "$tools/apksigner" verify out/android/eekrDnevnik.apk
  jarsigner -verify out/android/eekrDnevnik.aab
else
  cp "$build/apk/release/app-release-unsigned.apk" out/android/eekrDnevnik-unsigned.apk
  cp "$build/bundle/release/app-release.aab" out/android/eekrDnevnik-unsigned.aab
fi
for package in out/android/*; do test -s "$package"; unzip -tq "$package"; done
