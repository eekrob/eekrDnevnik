#!/usr/bin/env bash
set -euo pipefail

package=com.eekrob.eekrdnevnik.debug
snapshot=/sdcard/eekr-window.xml
scratch="$(mktemp)"
trap 'rm -f "$scratch"' EXIT

adb install -r "${1:?debug APK required}"
adb shell wm size 720x1280
adb shell wm density 360
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard || true
adb shell am start -W -n "$package/com.eekrob.eekrdnevnik.LauncherDefault"

find_control() {
    local label="$1"
    for attempt in 1 2 3 4 5; do
        adb shell rm -f "$snapshot"
        adb shell uiautomator dump "$snapshot" >/dev/null || true
        if adb exec-out cat "$snapshot" > "$scratch" && python3 - "$scratch" "$label" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

try:
    tree = ET.parse(sys.argv[1])
except ET.ParseError:
    raise SystemExit(1)
for node in tree.iter("node"):
    if sys.argv[2] not in (node.get("text"), node.get("content-desc")):
        continue
    left, top, right, bottom = map(int, re.findall(r"\d+", node.get("bounds", "")))
    if right > left and bottom > top:
        print((left + right) // 2, (top + bottom) // 2)
        raise SystemExit(0)
raise SystemExit(1)
PY
        then return 0; fi
        sleep 1
    done
    cat "$scratch" >&2
    return 1
}

if ! point="$(find_control 'Демонстрация')"; then
    adb shell input swipe 380 1050 380 440 400
    point="$(find_control 'Демонстрация')"
fi
read -r x y <<<"$point"
adb shell input tap "$x" "$y"
find_control 'Главная' >/dev/null
mkdir -p out/android-screenshots
adb exec-out screencap -p > out/android-screenshots/dashboard-portrait.png
adb shell am start -W -a android.intent.action.VIEW -d 'eekrdnevnik://open/schedule' \
    -n "$package/com.eekrob.eekrdnevnik.MainActivity"
find_control 'eekr Schedule · Настройки и преподаватели' >/dev/null
adb shell settings put system accelerometer_rotation 0
adb shell settings put system user_rotation 1
sleep 1
if ! find_control 'Календарь' >/dev/null; then
    adb shell input swipe 640 415 640 220 400
    find_control 'Календарь' >/dev/null
fi
adb shell input swipe 630 220 630 410 400
adb exec-out screencap -p > out/android-screenshots/schedule-landscape.png
adb shell settings put system user_rotation 0
sleep 1
adb shell am start -W -a android.intent.action.VIEW -d 'eekrdnevnik://open/grades' \
    -n "$package/com.eekrob.eekrdnevnik.MainActivity"
if ! point="$(find_control 'Журнал за весь период')"; then
    adb shell input swipe 380 960 380 420 350
    point="$(find_control 'Журнал за весь период')"
fi
read -r x y <<<"$point"
adb shell input tap "$x" "$y"
find_control 'Журнал оценок' >/dev/null
adb exec-out screencap -p > out/android-screenshots/journal-portrait.png
python3 - <<'PY'
from pathlib import Path
from struct import unpack

for name, landscape in [("dashboard-portrait.png", False), ("schedule-landscape.png", True), ("journal-portrait.png", False)]:
    path = Path("out/android-screenshots") / name
    data = path.read_bytes()
    assert data.startswith(b"\x89PNG\r\n\x1a\n"), path
    width, height = unpack(">II", data[16:24])
    assert (width > height) == landscape, (path, width, height)
PY

if [[ -n "${2:-}" ]]; then
    adb install -r "$2"
    adb shell am instrument -w -e class com.eekrob.eekrdnevnik.OcrDeviceTest "$package.test/androidx.test.runner.AndroidJUnitRunner" | tee out/android-screenshots/ocr-test.txt
    grep -q 'OK (1 test)' out/android-screenshots/ocr-test.txt
fi
