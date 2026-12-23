#!/usr/bin/env bash
# 三分支文件映射同步（F-48 / F-50）：把 main 的 frontend/ 共享代码与原生壳安全修复同步到
# 平铺结构的移动分支 androidbranch / iosbranch。三分支目录结构不同，永远不要 git merge。
#
# 用法：
#   scripts/sync_branches.sh [android|ios|all]            # 默认 dry-run，只列出将要变化的文件
#   scripts/sync_branches.sh --apply [android|ios|all]    # 在独立 worktree 中写入，不提交、不推送
#
# 规则：
# - 只在 main 上、且 main 工作区干净时运行；目标分支在独立 worktree（../<仓库名>-sync/<分支>）中改动，
#   不切换当前工作区，不会把 main 的未提交改动带过去。
# - 完全共享的目录（lib、web）做镜像同步；其余只按下面清单逐文件覆盖，绝不整目录删除，
#   分支独有的 config/、build_*.sh、README、.gitignore 不会被触碰。
# - 写入后请在 worktree 中执行 flutter analyze / 构建，确认无误再由人工 commit 与 push。
set -euo pipefail

APPLY=false
TARGET="all"
for arg in "$@"; do
  case "$arg" in
    --apply) APPLY=true ;;
    --dry-run|-n) APPLY=false ;;
    android|ios|all) TARGET="$arg" ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

if [[ "$(git rev-parse --abbrev-ref HEAD)" != "main" ]]; then
  echo "错误：请在 main 分支上运行。" >&2
  exit 1
fi
if [[ "$APPLY" == "true" && -n "$(git status --porcelain)" ]]; then
  echo "错误：main 工作区有未提交改动，请先提交。" >&2
  exit 1
fi

MIRROR_DIRS=(lib web)
SHARED_FILES=(pubspec.yaml pubspec.lock)
SHARED_TREES=(fonts)

ANDROID_FILES=(
  android/app/src/main/kotlin/cn/campusatlas/campus_atlas/MainActivity.kt
  android/app/src/main/AndroidManifest.xml
  android/app/src/main/res/xml/network_security_config.xml
  android/app/build.gradle.kts
  android/app/proguard-rules.pro
)

IOS_FILES=(
  ios/Runner/AppDelegate.swift
  ios/Runner/SceneDelegate.swift
  ios/Runner/Info.plist
  ios/Runner/PrivacyInfo.xcprivacy
  ios/Runner.xcodeproj/project.pbxproj
  ios/Runner.xcworkspace/contents.xcworkspacedata
  ios/Podfile
  ios/Podfile.lock
  ios/Flutter/Debug.xcconfig
  ios/Flutter/Release.xcconfig
  ios/Flutter/Dev.xcconfig
  ios/Flutter/Staging.xcconfig
  ios/Flutter/Prod.xcconfig
  ios/Flutter/LocalSigning.xcconfig.example
)

RSYNC_EXCLUDES=(--exclude .DS_Store --exclude '._*')
FAILED=0

sync_branch() {
  local branch="$1"; shift
  local files=("$@")
  local src="$REPO_ROOT/frontend"

  if ! git show-ref --verify --quiet "refs/heads/$branch"; then
    echo "错误：本地分支 ${branch} 不存在（先 git fetch && git branch ${branch} origin/${branch}）。" >&2
    FAILED=1
    return
  fi

  local wt="$REPO_ROOT/../$(basename "$REPO_ROOT")-sync/$branch"
  # 分支已在别的 worktree 检出时 git 不允许再检出一次，直接复用那个 worktree
  local existing
  existing="$(git worktree list --porcelain | awk -v ref="branch refs/heads/$branch" '/^worktree /{p=substr($0,10)} $0==ref{print p}')"
  [[ -n "$existing" ]] && wt="$existing"
  echo "=========================================="
  echo "目标分支：$branch  worktree：$wt  apply=$APPLY"
  echo "=========================================="

  if [[ ! -d "$wt" ]]; then
    if [[ "$APPLY" == "true" ]]; then
      git worktree add "$wt" "$branch" >/dev/null
    else
      wt="$(mktemp -d)"
      git archive "$branch" | tar -x -C "$wt"
    fi
  elif [[ "$APPLY" == "true" && -n "$(git -C "$wt" status --porcelain)" ]]; then
    echo "错误：$wt 有未提交改动，请先处理。" >&2
    FAILED=1
    return
  fi

  local flag=(-a --itemize-changes "${RSYNC_EXCLUDES[@]}")
  [[ "$APPLY" == "true" ]] || flag+=(--dry-run)

  for d in "${MIRROR_DIRS[@]}"; do
    rsync "${flag[@]}" --delete "$src/$d/" "$wt/$d/" | sed "s#^#  [$d] #"
  done
  for d in "${SHARED_TREES[@]}"; do
    rsync "${flag[@]}" "$src/$d/" "$wt/$d/" | sed "s#^#  [$d] #"
  done
  for f in "${SHARED_FILES[@]}" "${files[@]}"; do
    if [[ ! -f "$src/$f" ]]; then
      echo "  [缺失] main 上不存在 frontend/${f}，跳过" >&2
      continue
    fi
    if cmp -s "$src/$f" "$wt/$f" 2>/dev/null; then continue; fi
    echo "  [更新] $f"
    if [[ "$APPLY" == "true" ]]; then
      mkdir -p "$(dirname "$wt/$f")"
      cp "$src/$f" "$wt/$f"
    fi
  done

  if [[ "$APPLY" == "true" ]]; then
    echo "  已写入 ${wt}，请在其中运行 flutter analyze 与构建，确认后再 commit / push。"
  else
    echo "  （dry-run：未修改任何文件）"
  fi
}

case "$TARGET" in
  android) sync_branch androidbranch "${ANDROID_FILES[@]}" ;;
  ios)     sync_branch iosbranch "${IOS_FILES[@]}" ;;
  all)
    sync_branch androidbranch "${ANDROID_FILES[@]}"
    sync_branch iosbranch "${IOS_FILES[@]}"
    ;;
esac

exit "$FAILED"
