#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf '用法：%s 旧版.app 候选版.app\n' "$0" >&2
  exit 2
fi

previous="$1"
candidate="$2"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/key-vault-upgrade.XXXXXXXX")"
active="$scratch/钥匙库.app"
parked="$scratch/旧版.app"
data="$scratch/${scratch##*/}"
mkdir "$data"
prepared=false

cleanup() {
  local result=$?
  if [[ "$prepared" == true ]]; then
    if [[ -d "$parked" ]]; then
      if [[ -d "$active" ]]; then
        mv "$active" "$scratch/已验证候选版.app"
      fi
      mv "$parked" "$active"
    fi
    if ! "$active/Contents/MacOS/KeyVault" --self-test cleanup "$data"; then
      printf '保留测试目录供清理：%s\n' "$scratch" >&2
      exit 1
    fi
  fi
  rm -rf "$scratch"
  exit "$result"
}
trap cleanup EXIT

/usr/bin/ditto "$previous" "$active"
prepared=true
"$active/Contents/MacOS/KeyVault" --self-test prepare "$data"

mv "$active" "$parked"
/usr/bin/ditto "$candidate" "$active"
"$active/Contents/MacOS/KeyVault" --self-test verify "$data"

mv "$active" "$scratch/已验证候选版.app"
mv "$parked" "$active"
"$active/Contents/MacOS/KeyVault" --self-test verify "$data"
printf 'PASS 同路径覆盖升级及回滚\n'
