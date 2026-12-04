#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf '用法：%s 已签名旧版.app 已签名新版.app\n' "$0" >&2
  exit 2
fi

previous="$1"
candidate="$2"
for app in "$previous" "$candidate"; do
  /usr/bin/codesign --verify --deep --strict "$app"
  /usr/bin/plutil -extract KeyVaultKeychainAccessGroup raw "$app/Contents/Info.plist" >/dev/null 2>&1 ||
    { printf '此包缺少正式钥匙串访问组，无法验收连续版本升级。\n' >&2; exit 2; }
  [[ -f "$app/Contents/embedded.provisionprofile" ]] ||
    { printf '此包缺少签名描述文件。\n' >&2; exit 2; }
done

read_info() { /usr/bin/plutil -extract "$2" raw "$1/Contents/Info.plist"; }
read_signature() { /usr/bin/codesign --display --verbose=4 "$1" 2>&1 | sed -n "s/^$2=//p"; }

old_team="$(read_signature "$previous" TeamIdentifier)"
new_team="$(read_signature "$candidate" TeamIdentifier)"
old_hash="$(read_signature "$previous" CDHash)"
new_hash="$(read_signature "$candidate" CDHash)"
old_build="$(read_info "$previous" CFBundleVersion)"
new_build="$(read_info "$candidate" CFBundleVersion)"

if [[ ! "$old_team" =~ ^[A-Z0-9]{10}$ || "$old_team" != "$new_team" ||
      -z "$old_hash" || -z "$new_hash" || "$old_hash" == "$new_hash" ||
      "$(read_info "$previous" CFBundleIdentifier)" != "$(read_info "$candidate" CFBundleIdentifier)" ||
      "$(read_info "$previous" KeyVaultKeychainAccessGroup)" != "$(read_info "$candidate" KeyVaultKeychainAccessGroup)" ||
      ! "$old_build" =~ ^[0-9]+$ || ! "$new_build" =~ ^[0-9]+$ ]] ||
      (( 10#$new_build != 10#$old_build + 1 )); then
  printf '两个包要使用同一发布身份与钥匙串组，并且是不同签名哈希的连续构建。\n' >&2
  exit 2
fi

"$(dirname "$0")/verify-upgrade.sh" "$previous" "$candidate"
