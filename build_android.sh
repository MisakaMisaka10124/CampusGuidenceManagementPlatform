#!/usr/bin/env bash
set -euo pipefail

FLAVOR="${1:-dev}"      # dev | staging | prod
MODE="${2:-release}"    # debug | profile | release | appbundle

if [[ ! -f "config/${FLAVOR}.json" ]]; then
  echo "未知版本配置: ${FLAVOR}（可选: dev | staging | prod）" >&2
  exit 1
fi

flutter pub get

if [[ "${MODE}" == "appbundle" ]]; then
  EXTRA=()
  if [[ "${FLAVOR}" == "prod" ]]; then
    EXTRA=(--obfuscate --split-debug-info=build/symbols/android)
  fi
  flutter build appbundle --release \
    --flavor "${FLAVOR}" \
    --dart-define-from-file="config/${FLAVOR}.json" \
    "${EXTRA[@]}"
else
  EXTRA=()
  if [[ "${FLAVOR}" == "prod" && "${MODE}" == "release" ]]; then
    EXTRA=(--split-per-abi --obfuscate --split-debug-info=build/symbols/android)
  fi
  flutter build apk "--${MODE}" \
    --flavor "${FLAVOR}" \
    --dart-define-from-file="config/${FLAVOR}.json" \
    "${EXTRA[@]}"
fi
