#!/usr/bin/env bash
# 校验移动分支是否与 main 同步（F-103）：逐文件比对 SHA-256，任何不一致都以非 0 退出。
#
# 用法：scripts/verify_branch_sync.sh <android|ios> <main 的 frontend 目录> <分支检出根目录>
#   例：scripts/verify_branch_sync.sh android main-src/frontend .
#
# 比对范围与 sync_branches.sh 一致：
# - lib、web、fonts 完全镜像，两边任一侧多出或缺少文件都算不一致；
# - pubspec.yaml、pubspec.lock；
# - main 上 git 跟踪的 frontend/<平台> 原生文件，以及分支里已跟踪的同平台文件（多出的算不一致；
#   分支独有的 config/、build_*.sh 等平台目录之外的文件不在范围内）。
set -euo pipefail

if [[ $# -ne 3 ]]; then
  sed -n '2,10p' "$0" >&2
  exit 2
fi
PLATFORM="$1"
case "$PLATFORM" in android|ios) ;; *) echo "平台只能是 android 或 ios：$PLATFORM" >&2; exit 2 ;; esac
MAIN_FE="$(cd "$2" && pwd)"
BRANCH_ROOT="$(cd "$3" && pwd)"

if command -v sha256sum >/dev/null 2>&1; then
  hash_of() { sha256sum "$1" | cut -d' ' -f1; }
else
  hash_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

list_dir() {
  [[ -d "$1/$2" ]] || return 0
  (cd "$1" && find "$2" -type f ! -name .DS_Store ! -name '._*')
}

FILES="$(
  {
    for d in lib web fonts; do
      list_dir "$MAIN_FE" "$d"
      list_dir "$BRANCH_ROOT" "$d"
    done
    printf '%s\n' pubspec.yaml pubspec.lock
    git -C "$MAIN_FE" ls-files -- "$PLATFORM"
    # 分支里已跟踪、main 已不存在的原生文件同样算「分支多出」（构建产物未跟踪，不会误报）
    git -C "$BRANCH_ROOT" ls-files -- "$PLATFORM" 2>/dev/null || true
  } | LC_ALL=C sort -u
)"

ok=0
bad=0
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  a="$MAIN_FE/$f"
  b="$BRANCH_ROOT/$f"
  if [[ ! -f "$a" ]]; then
    echo "分支多出  $f"
    bad=$((bad + 1))
  elif [[ ! -f "$b" ]]; then
    echo "分支缺失  $f"
    bad=$((bad + 1))
  else
    ha="$(hash_of "$a")"
    hb="$(hash_of "$b")"
    if [[ "$ha" == "$hb" ]]; then
      ok=$((ok + 1))
    else
      echo "内容不同  $f  main=${ha:0:12} 分支=${hb:0:12}"
      bad=$((bad + 1))
    fi
  fi
done <<< "$FILES"

echo "比对 $((ok + bad)) 个文件：一致 ${ok}，不一致 ${bad}"
[[ "$bad" -eq 0 ]]
