#!/usr/bin/env bash
# 用法：./build_ios.sh [dev|staging|prod] [simulator|debug|release|ipa|config-only]
# 环境变量：
#   CAMPUS_API=https://真实域名   覆盖 config/<env>.json 中的后端地址（staging/prod 的占位域名必须覆盖）
#   CAMPUS_DEV_HOST=192.168.x.x   dev 真机联调时开发机的局域网地址（模拟器默认 127.0.0.1）
#   CAMPUS_BUILD_NAME=1.2.3       覆盖 pubspec 中的版本名（发布流水线按 tag 传入）
#   CAMPUS_BUILD_NUMBER=42        覆盖 pubspec 中的构建号（必须递增，否则无法覆盖升级）
#   CAMPUS_IOS_EXPORT_OPTIONS=路径  仅 ipa：传给 flutter build ipa 的 ExportOptions.plist（手动签名时使用）
# 环境要求：Xcode 26 及以上（玻璃材质用到 iOS 26 SDK 的 UIGlassEffect）。
# 说明：debug/release 模式使用 --no-codesign，只产出未签名的 Runner.app，不能直接装到真机；
#       真机调试请在 Xcode 中配置 LocalSigning.xcconfig 后运行，发版请用 ipa 模式。
set -euo pipefail
cd "$(dirname "$0")"

ENV_NAME="${1:-dev}"
MODE="${2:-simulator}"

case "${ENV_NAME}" in
  dev)     XCCONFIG="Dev.xcconfig" ;;
  staging) XCCONFIG="Staging.xcconfig" ;;
  prod)    XCCONFIG="Prod.xcconfig" ;;
  *) echo "未知版本配置: ${ENV_NAME}（可选: dev | staging | prod）" >&2; exit 1 ;;
esac
case "${MODE}" in simulator|debug|release|ipa|config-only) ;; *)
  echo "未知构建模式: ${MODE}（可选: simulator | debug | release | ipa | config-only）" >&2; exit 1 ;;
esac

if [[ "${MODE}" == "ipa" ]] && ! grep -Eq '^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*[A-Z0-9]{10}' ios/Flutter/LocalSigning.xcconfig 2>/dev/null; then
  echo "拒绝构建 ipa：未在 ios/Flutter/LocalSigning.xcconfig 配置 DEVELOPMENT_TEAM（参考 LocalSigning.xcconfig.example），无法签名导出" >&2
  exit 1
fi

CONFIG="config/${ENV_NAME}.json"
mkdir -p build
EFFECTIVE="build/campus-config-${ENV_NAME}.json"
if [[ -n "${CAMPUS_API:-}" ]]; then
  python3 - "${CONFIG}" "${EFFECTIVE}" "${CAMPUS_API}" <<'PY'
import json, sys
src, dst, api = sys.argv[1:4]
cfg = json.load(open(src, encoding="utf-8"))
cfg["CAMPUS_API"] = api
json.dump(cfg, open(dst, "w", encoding="utf-8"), ensure_ascii=False)
PY
else
  cp "${CONFIG}" "${EFFECTIVE}"
fi

API="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1],encoding="utf-8")).get("CAMPUS_API",""))' "${EFFECTIVE}")"
if [[ "${ENV_NAME}" != "dev" && ( -z "${API}" || "${API}" == *"example."* || "${API}" != https://* ) ]]; then
  echo "拒绝构建 ${ENV_NAME}：后端地址「${API:-未配置}」是占位或非 https，请用 CAMPUS_API=https://真实域名 ./build_ios.sh ${ENV_NAME} ${MODE}" >&2
  exit 1
fi

# The active environment only lives for this build; leaving it behind would make the next
# Xcode/flutter build silently use the wrong Bundle ID and display name.
ACTIVE_ENV="ios/Flutter/ActiveEnv.xcconfig"
LOCK_DIR="build/.ios-build.lock"
if [[ -f "${ACTIVE_ENV}" && ! -d "${LOCK_DIR}" ]]; then
  echo "清理上次构建残留的 ActiveEnv.xcconfig（它会让 Xcode / flutter run 一直沿用那次的环境）" >&2
  rm -f "${ACTIVE_ENV}"
fi
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  OTHER_PID="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
  if [[ -n "${OTHER_PID}" ]] && kill -0 "${OTHER_PID}" 2>/dev/null; then
    echo "另一个 build_ios.sh（pid ${OTHER_PID}）正在构建，两个构建会互相覆盖 ActiveEnv.xcconfig，请等它结束" >&2
    exit 1
  fi
  echo "清理上次被强制中断的构建残留（锁与 ActiveEnv.xcconfig）" >&2
  rm -rf "${LOCK_DIR}"
  mkdir "${LOCK_DIR}"
fi
echo $$ > "${LOCK_DIR}/pid"
echo "#include \"${XCCONFIG}\"" > "${ACTIVE_ENV}"
trap 'rm -f "${ACTIVE_ENV}"; rm -rf "${LOCK_DIR}"' EXIT

ARGS=("--dart-define-from-file=${EFFECTIVE}")
if [[ "${ENV_NAME}" == "dev" && -n "${CAMPUS_DEV_HOST:-}" ]]; then
  ARGS+=("--dart-define=CAMPUS_DEV_HOST=${CAMPUS_DEV_HOST}")
fi
if [[ -n "${CAMPUS_BUILD_NAME:-}" ]]; then
  ARGS+=("--build-name=${CAMPUS_BUILD_NAME}")
fi
if [[ -n "${CAMPUS_BUILD_NUMBER:-}" ]]; then
  ARGS+=("--build-number=${CAMPUS_BUILD_NUMBER}")
fi
if [[ "${ENV_NAME}" == "prod" && ( "${MODE}" == "release" || "${MODE}" == "ipa" ) ]]; then
  ARGS+=(--obfuscate --split-debug-info=build/symbols/ios)
fi

flutter pub get
case "${MODE}" in
  simulator)   flutter build ios --simulator --debug "${ARGS[@]}" ;;
  debug)       flutter build ios --debug --no-codesign "${ARGS[@]}" ;;
  config-only) flutter build ios --config-only --no-codesign "${ARGS[@]}" ;;
  release)     flutter build ios --release --no-codesign "${ARGS[@]}" ;;
  ipa)
    if [[ -n "${CAMPUS_IOS_EXPORT_OPTIONS:-}" ]]; then
      ARGS+=("--export-options-plist=${CAMPUS_IOS_EXPORT_OPTIONS}")
    fi
    flutter build ipa --release "${ARGS[@]}" ;;
esac
