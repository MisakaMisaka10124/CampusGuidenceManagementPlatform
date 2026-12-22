#!/usr/bin/env bash
set -euo pipefail

ENV_NAME="${1:-dev}"      # dev | staging | prod
MODE="${2:-simulator}"    # simulator | debug | release | ipa | config-only

case "${ENV_NAME}" in
  dev)     XCCONFIG="Dev.xcconfig" ;;
  staging) XCCONFIG="Staging.xcconfig" ;;
  prod)    XCCONFIG="Prod.xcconfig" ;;
  *)
    echo "未知版本配置: ${ENV_NAME}（可选: dev | staging | prod）" >&2
    exit 1
    ;;
esac

echo "#include \"${XCCONFIG}\"" > ios/Flutter/ActiveEnv.xcconfig
flutter pub get

COMMON_ARGS=(--dart-define-from-file="config/${ENV_NAME}.json")

case "${MODE}" in
  simulator)
    flutter build ios --simulator --debug "${COMMON_ARGS[@]}"
    ;;
  debug)
    flutter build ios --debug --no-codesign "${COMMON_ARGS[@]}"
    ;;
  config-only)
    flutter build ios --config-only --no-codesign "${COMMON_ARGS[@]}"
    ;;
  release)
    EXTRA=()
    if [[ "${ENV_NAME}" == "prod" ]]; then
      EXTRA=(--obfuscate --split-debug-info=build/symbols/ios)
    fi
    flutter build ios --release --no-codesign "${COMMON_ARGS[@]}" "${EXTRA[@]}"
    ;;
  ipa)
    EXTRA=()
    if [[ "${ENV_NAME}" == "prod" ]]; then
      EXTRA=(--obfuscate --split-debug-info=build/symbols/ios)
    fi
    flutter build ipa --release "${COMMON_ARGS[@]}" "${EXTRA[@]}"
    ;;
  *)
    echo "未知构建模式: ${MODE}（可选: simulator | debug | release | ipa | config-only）" >&2
    exit 1
    ;;
esac
