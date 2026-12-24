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
# - 完全共享的目录（lib、web、fonts）做镜像同步；原生壳按 main 上 git 跟踪的 frontend/android|ios
#   文件逐个覆盖，绝不整目录删除，分支独有的 config/、build_*.sh、README、.gitignore 不会被触碰；
#   受管文件所在目录中 main 已删除的文件会作为孤立文件一并删除。
# - 受管原生目录（android/、ios/）按整棵子树清理：分支已跟踪、main 已不再跟踪的文件都会被删除。
# - 运行前先 git fetch：main 必须与 origin/main 一致，目标分支不得落后于 origin/<分支>，
#   --apply 时任何一项不满足都拒绝写入（dry-run 只告警），避免把过期内容覆盖到远端更新的分支上。
# - --apply 写入后自动调用 verify_branch_sync.sh 逐文件比对哈希，不一致以非 0 退出。
# - 任何清单文件缺失、目标 worktree 不在预期分支上，都会以非 0 退出。
# - 写入后请在 worktree 中执行 flutter analyze / 构建，确认无误再由人工 commit 与 push。
set -euo pipefail

APPLY=false
TARGET="all"
for arg in "$@"; do
  case "$arg" in
    --apply) APPLY=true ;;
    --dry-run|-n) APPLY=false ;;
    android|ios|all) TARGET="$arg" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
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

# 新鲜度：先取远端最新引用；apply 时取不到就拒绝，dry-run 只提示
if ! git fetch --quiet origin 2>/dev/null; then
  if [[ "$APPLY" == "true" ]]; then
    echo "错误：git fetch origin 失败，无法确认 main 与目标分支是否为最新，拒绝写入。" >&2
    exit 1
  fi
  echo "警告：git fetch origin 失败，以下结果基于本地已有的远端引用。" >&2
fi
if git show-ref --verify --quiet refs/remotes/origin/main \
   && [[ "$(git rev-parse main)" != "$(git rev-parse origin/main)" ]]; then
  if [[ "$APPLY" == "true" ]]; then
    echo "错误：本地 main 与 origin/main 不一致（先 pull 或 push），拒绝写入。" >&2
    exit 1
  fi
  echo "警告：本地 main 与 origin/main 不一致，同步结果可能与远端不符。" >&2
fi

MIRROR_DIRS=(lib web fonts)
SHARED_FILES=(pubspec.yaml pubspec.lock)

native_files() {
  git -C "$REPO_ROOT" ls-files -- "frontend/$1" | sed 's#^frontend/##'
}
ANDROID_FILES=()
while IFS= read -r f; do ANDROID_FILES+=("$f"); done < <(native_files android)
IOS_FILES=()
while IFS= read -r f; do IOS_FILES+=("$f"); done < <(native_files ios)
if [[ ${#ANDROID_FILES[@]} -eq 0 || ${#IOS_FILES[@]} -eq 0 ]]; then
  echo "错误：main 上没有找到 frontend/android 或 frontend/ios 的跟踪文件。" >&2
  exit 1
fi

RSYNC_EXCLUDES=(--exclude .DS_Store --exclude '._*')
FAILED=0
TMP_DIRS=()
cleanup_tmp() {
  local d
  for d in ${TMP_DIRS[@]+"${TMP_DIRS[@]}"}; do rm -rf "$d"; done
}
trap cleanup_tmp EXIT

# 删除受管原生目录（android/ 或 ios/）整棵子树中、分支已跟踪但 main 已不再跟踪的文件；
# 只看 git 跟踪的文件，构建产物与分支根目录下的独有文件（config/、build_*.sh 等）不动。
clean_orphans() {
  local branch="$1" wt="$2" platform="$3"; shift 3
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    echo "  [孤立删除] $f"
    if [[ "$APPLY" == "true" ]]; then rm -f "$wt/$f"; fi
  done < <(comm -23 \
    <(git ls-tree -r --name-only "$branch" -- "$platform" | sort -u) \
    <(printf '%s\n' "$@" | sort -u))
}

sync_branch() {
  local branch="$1" platform="$2"; shift 2
  local files=("$@")
  local src="$REPO_ROOT/frontend"

  if ! git show-ref --verify --quiet "refs/heads/$branch"; then
    echo "错误：本地分支 ${branch} 不存在（先 git fetch && git branch ${branch} origin/${branch}）。" >&2
    FAILED=1
    return
  fi

  if git show-ref --verify --quiet "refs/remotes/origin/$branch" \
     && ! git merge-base --is-ancestor "origin/$branch" "$branch"; then
    if [[ "$APPLY" == "true" ]]; then
      echo "错误：本地 ${branch} 落后或分叉于 origin/${branch}，请先更新本地分支，拒绝写入。" >&2
      FAILED=1
      return
    fi
    echo "警告：本地 ${branch} 落后或分叉于 origin/${branch}。" >&2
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
      TMP_DIRS+=("$wt")
      git archive "$branch" | tar -x -C "$wt"
    fi
  elif [[ "$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)" != "$branch" ]]; then
    echo "错误：${wt} 当前不在 ${branch} 分支上，拒绝写入。" >&2
    FAILED=1
    return
  elif [[ "$(git -C "$wt" rev-parse HEAD)" != "$(git rev-parse "refs/heads/$branch")" ]]; then
    echo "错误：${wt} 的 HEAD 与本地分支 ${branch} 不一致，拒绝写入。" >&2
    FAILED=1
    return
  elif [[ "$APPLY" == "true" && -n "$(git -C "$wt" status --porcelain)" ]]; then
    echo "错误：${wt} 有未提交改动，请先处理。" >&2
    FAILED=1
    return
  fi

  local flag=(-a --itemize-changes "${RSYNC_EXCLUDES[@]}")
  [[ "$APPLY" == "true" ]] || flag+=(--dry-run)

  for d in "${MIRROR_DIRS[@]}"; do
    rsync "${flag[@]}" --delete "$src/$d/" "$wt/$d/" | sed "s#^#  [$d] #"
  done
  for f in "${SHARED_FILES[@]}" "${files[@]}"; do
    if [[ ! -f "$src/$f" ]]; then
      echo "  [缺失] main 上不存在 frontend/${f}" >&2
      FAILED=1
      continue
    fi
    if cmp -s "$src/$f" "$wt/$f" 2>/dev/null; then continue; fi
    echo "  [更新] $f"
    if [[ "$APPLY" == "true" ]]; then
      mkdir -p "$(dirname "$wt/$f")"
      cp "$src/$f" "$wt/$f"
    fi
  done

  clean_orphans "$branch" "$wt" "$platform" "${files[@]}"

  if [[ "$APPLY" == "true" ]]; then
    echo "  已写入 ${wt}，逐文件哈希比对："
    if ! "$REPO_ROOT/scripts/verify_branch_sync.sh" "$platform" "$src" "$wt" | sed 's#^#    #'; then
      echo "错误：写入后哈希比对不一致。" >&2
      FAILED=1
      return
    fi
    echo "  请在其中运行 flutter analyze 与构建，确认后再 commit / push。"
  else
    echo "  （dry-run：未修改任何文件）"
  fi
}

case "$TARGET" in
  android) sync_branch androidbranch android "${ANDROID_FILES[@]}" ;;
  ios)     sync_branch iosbranch ios "${IOS_FILES[@]}" ;;
  all)
    sync_branch androidbranch android "${ANDROID_FILES[@]}"
    sync_branch iosbranch ios "${IOS_FILES[@]}"
    ;;
esac

exit "$FAILED"
