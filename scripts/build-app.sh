#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
cache="$project/.build"
version="${KEY_VAULT_BUILD_VERSION:-0.5}"
build="${KEY_VAULT_BUILD_NUMBER:-5}"
signing_identity="${KEY_VAULT_SIGNING_IDENTITY:-}"
team="${KEY_VAULT_TEAM_ID:-}"
release_bundle="${KEY_VAULT_BUNDLE_ID:-}"
profile="${KEY_VAULT_PROFILE:-}"
baseline="${KEY_VAULT_BASELINE_APP:-}"
bundle_id=com.opc.keyvault.yaoqi-preview
display_name="钥契"
access_group=""
sign_args=(--force --options runtime --sign -)

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ || ! "$build" =~ ^[0-9]+$ ]]; then
  printf '版本号格式无效。\n' >&2
  exit 2
fi

mkdir -p "$cache"
signing_work="$(mktemp -d "$cache/key-vault-signing.XXXXXXXX")"
trap 'rm -rf "$signing_work"' EXIT

if [[ -n "$signing_identity$team$release_bundle$profile" ]]; then
  if [[ -z "$signing_identity" || "$signing_identity" == - ||
        ! "$team" =~ ^[A-Z0-9]{10}$ || ! "$release_bundle" =~ ^[a-zA-Z0-9]+(\.[a-zA-Z0-9-]+)+$ ||
        "$release_bundle" == "$bundle_id" || "$release_bundle" == com.opc.keyvault.template-preview ||
        "$release_bundle" == com.opc.keyvault.local-test || ! -f "$profile" ]]; then
    printf '签名构建需要真实签名身份、Team ID、正式 Bundle ID 和有效描述文件。\n' >&2
    exit 2
  fi

  bundle_id="$release_bundle"
  access_group="$team.$bundle_id"
  /usr/bin/security cms -D -i "$profile" -o "$signing_work/profile.plist"
  /usr/bin/python3 - "$signing_work/profile.plist" "$signing_work/entitlements.plist" "$team" "$access_group" <<'PY'
import datetime
import fnmatch
import plistlib
import sys

profile_path, entitlements_path, team, group = sys.argv[1:]
with open(profile_path, "rb") as source:
    profile = plistlib.load(source)
grants = profile.get("Entitlements", {})
expires = profile.get("ExpirationDate")
if not isinstance(expires, datetime.datetime) or expires.replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
    sys.exit("签名描述文件已过期或缺少有效期。")
if team not in profile.get("TeamIdentifier", []) or grants.get("com.apple.developer.team-identifier") != team:
    sys.exit("签名描述文件的 Team ID 不匹配。")
if grants.get("com.apple.application-identifier") != group:
    sys.exit("签名描述文件必须明确授权此 App ID。")
if not any(fnmatch.fnmatchcase(group, item) for item in grants.get("keychain-access-groups", [])):
    sys.exit("签名描述文件未授权所需的钥匙串访问组。")
with open(entitlements_path, "wb") as output:
    plistlib.dump({
        "com.apple.application-identifier": group,
        "com.apple.developer.team-identifier": team,
        "keychain-access-groups": [group],
    }, output)
PY
  # Local upgrade validation does not require network timestamping or notarization.
  sign_args=(--force --options runtime --timestamp=none --sign "$signing_identity")
fi

app="${KEY_VAULT_APP_PATH:-$project/dist/钥契 $version 预览.app}"
if [[ -z "${KEY_VAULT_APP_PATH:-}" && -n "$access_group" ]]; then
  app="$project/dist/钥契 $version 签名验证.app"
fi
if [[ -e "$app" ]]; then
  printf '目标应用已经存在，请为候选版指定一个新路径。\n' >&2
  exit 2
fi

if [[ -n "$baseline" ]]; then
  if [[ -z "$access_group" || $# -ne 0 || ! -x "$baseline/Contents/MacOS/KeyVault" ||
        ! -x "$baseline/Contents/Helpers/TestAgent" || ! -x "$baseline/Contents/Helpers/TestService" ]]; then
    printf '历史构建仅可用于签名验收，且需要完整的钥匙库应用包。\n' >&2
    exit 2
  fi
  /usr/bin/codesign --verify --deep --strict "$baseline"
  baseline_info="$baseline/Contents/Info.plist"
  if [[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$baseline_info")" != "$version" ||
        "$(/usr/bin/plutil -extract CFBundleVersion raw "$baseline_info")" != "$build" ]]; then
    printf '历史应用包的版本和构建号应与本次签名设置一致。\n' >&2
    exit 2
  fi
  products="$baseline/Contents/Helpers"
  executable="$baseline/Contents/MacOS/KeyVault"
else
  export CLANG_MODULE_CACHE_PATH="$cache/clang"
  swift_args=(--package-path "$project" --scratch-path "$cache" --cache-path "$cache/cache"
    --config-path "$cache/config" --security-path "$cache/security" -Xcc "-fmodules-cache-path=$cache/clang" "$@")
  swift build "${swift_args[@]}"
  products="$(swift build "${swift_args[@]}" --show-bin-path)"
  executable="$products/KeyVault"
fi

contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers"
install -m 755 "$executable" "$contents/MacOS/KeyVault"
install -m 755 "$products/TestAgent" "$contents/Helpers/TestAgent"
install -m 755 "$products/TestService" "$contents/Helpers/TestService"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>$display_name</string>
  <key>CFBundleDisplayName</key><string>$display_name</string>
  <key>CFBundleExecutable</key><string>KeyVault</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

if [[ -n "$baseline" ]]; then
  for key in CFBundleName CFBundleDisplayName; do
    original_name="$(/usr/bin/plutil -extract "$key" raw "$baseline_info")"
    /usr/bin/plutil -replace "$key" -string "$original_name" "$contents/Info.plist"
  done
else
  mkdir -p "$contents/Resources"
  install -m 644 "$project/design/yaoqi.icns" "$contents/Resources/Yaoqi.icns"
  /usr/bin/plutil -insert CFBundleIconFile -string 'Yaoqi.icns' "$contents/Info.plist"
fi

codesign "${sign_args[@]}" --identifier "$bundle_id.test-agent" "$contents/Helpers/TestAgent"
codesign "${sign_args[@]}" "$contents/Helpers/TestService"
if [[ -n "$access_group" ]]; then
  /usr/bin/plutil -insert KeyVaultKeychainAccessGroup -string "$access_group" "$contents/Info.plist"
  install -m 644 "$profile" "$contents/embedded.provisionprofile"
  codesign "${sign_args[@]}" --entitlements "$signing_work/entitlements.plist" "$app"
  actual_team="$(codesign --display --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "$actual_team" == "$team" ]] || { printf '应用签名的 Team ID 不匹配。\n' >&2; exit 1; }
else
  codesign "${sign_args[@]}" "$app"
fi
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
