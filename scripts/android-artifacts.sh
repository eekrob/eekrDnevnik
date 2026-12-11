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
  "$tools/apksigner" verify out/android/eekrDnevnik.apk
else
  cp "$build/apk/release/app-release-unsigned.apk" out/android/eekrDnevnik-unsigned.apk
fi
for package in out/android/*; do
  test -s "$package"
  unzip -tq "$package"
  python3 - "$package" <<'PY_CHECK'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    for model, size in [("rus",3861738),("eng",4113088)]:
        assert z.getinfo("assets/tessdata/"+model+".traineddata").file_size == size, model
PY_CHECK
done
