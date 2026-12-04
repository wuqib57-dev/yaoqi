#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf '用法：%s 临时签名旧版.app 带迁移代码的候选版.app\n' "$0" >&2
  exit 2
fi

previous="$1/Contents/MacOS/KeyVault"
candidate="$2/Contents/MacOS/KeyVault"
test -x "$previous"
test -x "$candidate"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/key-vault-legacy-consent.XXXXXXXX")"

cleanup() {
  local result=$?
  if "$candidate" --self-test cleanup-converted "$scratch" &&
     "$previous" --self-test cleanup "$scratch"; then
    rm -f "$scratch/vault.json"
    rmdir "$scratch"
  else
    printf '保留合成测试目录以便清理：%s\n' "$scratch" >&2
    exit 1
  fi
  exit "$result"
}
trap cleanup EXIT

"$previous" --self-test prepare "$scratch"
printf '本次只操作两条现生成的合成凭证。请在 macOS 钥匙串提示中选择「允许一次」。\n'
"$candidate" --self-test convert-legacy "$scratch"
"$candidate" --self-test verify-converted "$scratch"
"$previous" --self-test verify "$scratch"
