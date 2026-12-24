#!/usr/bin/env bash
# 用法：./build_android.sh [dev|staging|prod] [debug|profile|release|appbundle]
# 环境变量：
#   CAMPUS_API=https://真实域名   覆盖 config/<env>.json 中的后端地址（staging/prod 的占位域名必须覆盖）
#   CAMPUS_ALLOW_DEBUG_SIGNING=1  仅 staging：没有正式签名时允许 debug 签名做本地验证（prod 不受影响，始终要求正式签名）
#   CAMPUS_DEV_HOST=127.0.0.1     dev 真机联调：先执行 `adb reverse tcp:5180 tcp:5180`，再用本机回环访问开发机后端
#   CAMPUS_BUILD_NAME=1.2.3       覆盖 pubspec 中的版本名（发布流水线按 tag 传入）
#   CAMPUS_BUILD_NUMBER=42        覆盖 pubspec 中的构建号（必须递增，否则无法覆盖升级）
set -euo pipefail
cd "$(dirname "$0")"

FLAVOR="${1:-dev}"
MODE="${2:-release}"

case "${FLAVOR}" in dev|staging|prod) ;; *)
  echo "未知版本配置: ${FLAVOR}（可选: dev | staging | prod）" >&2; exit 1 ;;
esac
case "${MODE}" in debug|profile|release|appbundle) ;; *)
  echo "未知构建模式: ${MODE}（可选: debug | profile | release | appbundle）" >&2; exit 1 ;;
esac

CONFIG="config/${FLAVOR}.json"
mkdir -p build
EFFECTIVE="build/campus-config-${FLAVOR}.json"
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
if [[ "${FLAVOR}" != "dev" ]]; then
  if [[ -z "${API}" || "${API}" == *"example."* || "${API}" != https://* ]]; then
    echo "拒绝构建 ${FLAVOR}：后端地址「${API:-未配置}」是占位或非 https，请用 CAMPUS_API=https://真实域名 ./build_android.sh ${FLAVOR} ${MODE}" >&2
    exit 1
  fi
  if [[ ( "${MODE}" == "release" || "${MODE}" == "appbundle" ) && ! -f android/key.properties ]]; then
    if [[ "${FLAVOR}" == "prod" || "${CAMPUS_ALLOW_DEBUG_SIGNING:-}" != "1" ]]; then
      echo "拒绝构建 ${FLAVOR} ${MODE}：缺少 android/key.properties 正式签名配置，debug 签名的包不能上架或覆盖升级（staging 本地验证可设 CAMPUS_ALLOW_DEBUG_SIGNING=1）" >&2
      exit 1
    fi
  fi
fi

ARGS=(--flavor "${FLAVOR}" "--dart-define-from-file=${EFFECTIVE}")
if [[ "${FLAVOR}" == "dev" && -n "${CAMPUS_DEV_HOST:-}" ]]; then
  ARGS+=("--dart-define=CAMPUS_DEV_HOST=${CAMPUS_DEV_HOST}")
fi
if [[ -n "${CAMPUS_BUILD_NAME:-}" ]]; then
  ARGS+=("--build-name=${CAMPUS_BUILD_NAME}")
fi
if [[ -n "${CAMPUS_BUILD_NUMBER:-}" ]]; then
  ARGS+=("--build-number=${CAMPUS_BUILD_NUMBER}")
fi
if [[ "${FLAVOR}" == "prod" && ( "${MODE}" == "release" || "${MODE}" == "appbundle" ) ]]; then
  ARGS+=(--obfuscate --split-debug-info=build/symbols/android)
fi

flutter pub get
# 正式包（APK 与 AAB）只出 64 位 arm64-v8a，文件名里不带 ABI，避免误下 32 位的 armeabi-v7a 拆分包
if [[ "${FLAVOR}" == "prod" && ( "${MODE}" == "release" || "${MODE}" == "appbundle" ) ]]; then
  ARGS+=(--target-platform android-arm64)
fi

if [[ "${MODE}" == "appbundle" ]]; then
  flutter build appbundle --release "${ARGS[@]}"
else
  flutter build apk "--${MODE}" "${ARGS[@]}"
fi
