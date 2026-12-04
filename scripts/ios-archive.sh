#!/usr/bin/env bash
set -euo pipefail
base="$(pwd)"
temp="$(mktemp -d "${RUNNER_TEMP:-/tmp}/eekr-ios.XXXXXX")"
keychain="$temp/eekr.keychain-db"
profiles=()
old_keychains=()
while IFS= read -r line; do
  line="${line#*\"}"; line="${line%\"*}"
  [[ -n "$line" ]] && old_keychains+=("$line")
done < <(security list-keychains -d user)
cleanup() {
  if [[ -f "$keychain" ]]; then
    if (( ${#old_keychains[@]} )); then security list-keychains -d user -s "${old_keychains[@]}" || true; fi
    security delete-keychain "$keychain" || true
  fi
  if (( ${#profiles[@]} )); then rm -f "${profiles[@]}"; fi
  rm -rf "$temp"
}
trap cleanup EXIT
umask 077
mkdir -p "$base/out/ios"
archive="$temp/eekrDnevnik.xcarchive"
version="${EEKR_VERSION:-0.1.0}"
build="${EEKR_VERSION_CODE:-1}"
group="${IOS_APP_GROUP:-group.com.eekrob.eekrdnevnik}"
args=(MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" EEKR_APP_GROUP="$group")
output="$base/out/ios/eekrDnevnik-unsigned.ipa"
signed=false
if [[ -n "${IOS_CERTIFICATE_P12_BASE64:-}${IOS_CERTIFICATE_PASSWORD:-}${IOS_APP_PROFILE_BASE64:-}${IOS_WIDGET_PROFILE_BASE64:-}" ]]; then
  : "${IOS_CERTIFICATE_P12_BASE64:?}" "${IOS_APP_PROFILE_BASE64:?}" "${IOS_WIDGET_PROFILE_BASE64:?}"
  printf '%s' "$IOS_CERTIFICATE_P12_BASE64" | base64 -D > "$temp/cert.p12"
  printf '%s' "$IOS_APP_PROFILE_BASE64" | base64 -D > "$temp/app.mobileprovision"
  printf '%s' "$IOS_WIDGET_PROFILE_BASE64" | base64 -D > "$temp/widget.mobileprovision"
  password="$(openssl rand -hex 24)"
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 7200 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  security import "$temp/cert.p12" -P "${IOS_CERTIFICATE_PASSWORD:-}" -k "$keychain" -T /usr/bin/codesign
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain"
  security list-keychains -d user -s "$keychain" "${old_keychains[@]}"
  dir="$HOME/Library/MobileDevice/Provisioning Profiles"
  mkdir -p "$dir"
  for module in app widget; do
    security cms -D -i "$temp/$module.mobileprovision" > "$temp/$module.plist"
    uuid=$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$temp/$module.plist")
    destination="$dir/$uuid.mobileprovision"
    if [[ ! -e "$destination" ]]; then
      cp "$temp/$module.mobileprovision" "$destination"
      profiles+=("$destination")
    fi
  done
  python3 - "$temp" "$group" "${IOS_EXPORT_METHOD:-release-testing}" <<'PY'
import os, plistlib, sys
p, group, method = sys.argv[1:]
def load(module):
    with open(os.path.join(p, module + ".plist"), "rb") as file:
        return plistlib.load(file)
app, widget = load("app"), load("widget")
team = app["TeamIdentifier"][0]
assert team == widget["TeamIdentifier"][0]
def bundle(profile):
    e = profile["Entitlements"]
    identifier = e["application-identifier"]
    assert group in e.get("com.apple.security.application-groups", [])
    assert "*" not in identifier
    return identifier.split(".", 1)[1]
a, w = bundle(app), bundle(widget)
assert w == a + ".widgets"
properties = {"method": method, "teamID": team, "signingStyle": "manual", "manageAppVersionAndBuildNumber": False,
              "provisioningProfiles": {a: app["UUID"], w: widget["UUID"]}}
with open(os.path.join(p, "export.plist"), "wb") as file:
    plistlib.dump(properties, file)
with open(os.path.join(p, "signing.txt"), "w") as file:
    file.write("\n".join([team, a, app["UUID"], widget["UUID"]]) + "\n")
PY
  { read -r team; read -r bundle; read -r app_profile; read -r widget_profile; } < "$temp/signing.txt"
  args+=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team" EEKR_IOS_BUNDLE_ID="$bundle" EEKR_APP_PROFILE="$app_profile" EEKR_WIDGET_PROFILE="$widget_profile")
  signed=true
  output="$base/out/ios/eekrDnevnik.ipa"
else
  args+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
fi
xcodebuild -project "$base/ios/eekrDnevnik.xcodeproj" -scheme eekrDnevnik -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" "${args[@]}" archive
if $signed; then
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$temp/export.plist" -exportPath "$temp/export"
  cp "$temp/export/eekrDnevnik.ipa" "$output"
  unzip -q "$output" -d "$temp/verified"
  codesign --verify --deep --strict "$temp/verified/Payload/eekrDnevnik.app"
else
  mkdir -p "$temp/unsigned/Payload"
  ditto "$archive/Products/Applications/eekrDnevnik.app" "$temp/unsigned/Payload/eekrDnevnik.app"
  (cd "$temp/unsigned"; zip -qry "$output" Payload)
fi
python3 - "$output" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as file:
    archive = set(file.namelist())
    assert file.testzip() is None
    app = "Payload/eekrDnevnik.app/"
    extension = app + "PlugIns/DnevnikWidgets.appex/"
    for prefix, executable in [(app, "eekrDnevnik"), (extension, "DnevnikWidgets")]:
        for required in [executable, "Info.plist", "Unbounded.ttf", "Inter.ttf", "JetBrainsMono.ttf", "eekr.json", "Metadata.appintents/extract.actionsdata"]:
            assert prefix + required in archive, prefix + required
PY
