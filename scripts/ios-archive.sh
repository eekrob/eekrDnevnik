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
live="${EEKR_IOS_LIVE:-0}"
[[ "$live" == 0 || "$live" == 1 ]]
out="$base/out/ios"
if [[ "$live" == 1 ]]; then
  out="$base/out/ios-live"
  if [[ -n "${IOS_CERTIFICATE_P12_BASE64:-}${IOS_CERTIFICATE_PASSWORD:-}${IOS_APP_PROFILE_BASE64:-}" ]]; then
    echo "Live Activities requires a separately provisioned extension. Build unsigned, then sign both targets, or use the lite build with one profile." >&2
    exit 1
  fi
fi
mkdir -p "$out"
archive="$temp/eekrDnevnik.xcarchive"
version="${EEKR_VERSION:-0.2.2}"
build="${EEKR_VERSION_CODE:-1}"
args=(MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build")
output="$out/eekrDnevnik-unsigned.ipa"
signed=false
private_signing=false
if [[ -n "${IOS_CERTIFICATE_P12_BASE64:-}${IOS_CERTIFICATE_PASSWORD:-}${IOS_APP_PROFILE_BASE64:-}" ]]; then
  : "${IOS_CERTIFICATE_P12_BASE64:?}" "${IOS_APP_PROFILE_BASE64:?}"
  printf '%s' "$IOS_CERTIFICATE_P12_BASE64" | base64 -D > "$temp/cert.p12"
  printf '%s' "$IOS_APP_PROFILE_BASE64" | base64 -D > "$temp/app.mobileprovision"
  password="$(openssl rand -hex 24)"
  security create-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 7200 "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  security import "$temp/cert.p12" -P "${IOS_CERTIFICATE_PASSWORD:-}" -k "$keychain" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain" "${old_keychains[@]}"
  security cms -D -i "$temp/app.mobileprovision" > "$temp/app.plist"
  security find-identity -v -p codesigning "$keychain" > "$temp/identities.txt"
  python3 - "$temp" "${IOS_EXPORT_METHOD:-release-testing}" <<'PROFILE'
import datetime, hashlib, os, plistlib, re, sys
p, method = sys.argv[1:]
with open(os.path.join(p, "app.plist"), "rb") as file:
    app = plistlib.load(file)
team = app["TeamIdentifier"][0]
entitlements = app["Entitlements"]
prefix, bundle = entitlements["application-identifier"].split(".", 1)
if prefix not in app.get("ApplicationIdentifierPrefix", [team]):
    sys.exit("Profile application identifier prefix is invalid")
if entitlements.get("com.apple.developer.team-identifier", team) != team:
    sys.exit("Profile team identifier is invalid")
if app["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    sys.exit("Provisioning profile has expired")
if "*" in bundle:
    default = "com.eekrob.eekrdnevnik"
    if not re.fullmatch(re.escape(bundle).replace(r"\*", "[a-zA-Z0-9.-]+"), default):
        sys.exit("Wildcard profile does not cover the default app identifier")
    bundle = default
if not re.fullmatch(r"[a-zA-Z0-9.-]+", bundle):
    sys.exit("Invalid bundle identifier")
with open(os.path.join(p, "identities.txt")) as file:
    identities = set(re.findall(r"\b[0-9A-F]{40}\b", file.read()))
allowed = {hashlib.sha1(cert).hexdigest().upper() for cert in app["DeveloperCertificates"]}
matches = sorted(identities & allowed)
if len(matches) != 1:
    sys.exit("No unique valid signing identity matches provisioning profile")
properties = {"method": method, "teamID": team, "signingStyle": "manual",
              "signingCertificate": matches[0], "manageAppVersionAndBuildNumber": False,
              "provisioningProfiles": {bundle: app["UUID"]}}
with open(os.path.join(p, "export.plist"), "wb") as file:
    plistlib.dump(properties, file)
with open(os.path.join(p, "signing.txt"), "w") as file:
    file.write("\n".join([team, bundle, app["UUID"], matches[0]]) + "\n")
PROFILE
  { read -r team; read -r bundle; read -r app_profile; read -r identity; } < "$temp/signing.txt"
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    for secret in "$team" "$bundle" "$app_profile" "$identity"; do echo "::add-mask::$secret"; done
  fi
  dir="$HOME/Library/MobileDevice/Provisioning Profiles"
  mkdir -p "$dir"
  destination="$dir/$app_profile.mobileprovision"
  if [[ ! -e "$destination" ]]; then
    cp "$temp/app.mobileprovision" "$destination"
    profiles+=("$destination")
  fi
  args+=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team" EEKR_IOS_BUNDLE_ID="$bundle" EEKR_APP_PROFILE="$app_profile" CODE_SIGN_IDENTITY="$identity")
  signed=true
  output="$out/eekrDnevnik.ipa"
  if [[ "${GITHUB_ACTIONS:-}" == true ]] && python3 - "$temp/app.plist" <<'PROFILE_PRIVACY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    profile = plistlib.load(f)
sys.exit(0 if profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices") else 1)
PROFILE_PRIVACY
  then
    echo "Personal or enterprise provisioning profile: public artifact will be unsigned."
    private_signing=true
  fi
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
  if $private_signing; then
    rm -f "$output"
    unset IOS_CERTIFICATE_P12_BASE64 IOS_CERTIFICATE_PASSWORD IOS_APP_PROFILE_BASE64
    bash "$base/scripts/ios-archive.sh"
    exit 0
  fi
else
  mkdir -p "$temp/unsigned/Payload"
  ditto "$archive/Products/Applications/eekrDnevnik.app" "$temp/unsigned/Payload/eekrDnevnik.app"
  (cd "$temp/unsigned"; zip -qry "$output" Payload)
fi
python3 - "$output" "$live" <<'PY'
import sys, zipfile, plistlib
with zipfile.ZipFile(sys.argv[1]) as file:
    archive = set(file.namelist())
    assert file.testzip() is None
    app = "Payload/eekrDnevnik.app/"
    extensions = {path.split(".appex/")[0] + ".appex" for path in archive if ".appex/" in path}
    if sys.argv[2] == "1":
        extension = app + "PlugIns/DnevnikLive.appex"
        assert extensions == {extension}, extensions
        info = plistlib.loads(file.read(app + "Info.plist"))
        assert info.get("NSSupportsLiveActivities") is True
        ext = plistlib.loads(file.read(extension + "/Info.plist"))
        assert ext["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
        assert ext["CFBundleIdentifier"] == info["CFBundleIdentifier"] + ".live"
        assert extension + "/DnevnikLive" in archive
    else:
        assert not extensions, "Unexpected app extension"
    for required in ["eekrDnevnik", "Info.plist", "Unbounded.ttf", "Inter.ttf", "JetBrainsMono.ttf", "eekr.json", "Metadata.appintents/extract.actionsdata"]:
        assert app + required in archive, app + required
PY
