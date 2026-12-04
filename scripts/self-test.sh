#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
app="${KEY_VAULT_APP_PATH:-$project/dist/钥契 0.5 预览.app}/Contents/MacOS/KeyVault"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/key-vault-tests.XXXXXXXX")"
cleanup() {
  local outcome=$?
  if "$app" --self-test cleanup "$scratch"; then
    rm -f "$scratch/vault.json"
    for directory in generic old preview; do
      if [[ -d "$scratch/$directory" ]]; then
        rm -f "$scratch/$directory/vault.json"
        rmdir "$scratch/$directory"
      fi
    done
    rmdir "$scratch"
  else
    printf '保留测试目录供清理：%s\n' "$scratch" >&2
    if [[ $outcome -eq 0 ]]; then outcome=1; fi
  fi
  exit "$outcome"
}
trap cleanup EXIT
"$app" --self-test prepare "$scratch"
"$app" --self-test verify "$scratch"
"$app" --self-test generic "$scratch"
"$app" --self-test migration-preview "$scratch"
