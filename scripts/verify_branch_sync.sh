#!/usr/bin/env bash
# 校验移动分支是否与 main 同步（F-103）：逐文件比对 SHA-256，任何不一致都以非 0 退出。
#
# 用法：scripts/verify_branch_sync.sh <android|ios> <main 的 frontend 目录> <分支检出根目录>
#   例：scripts/verify_branch_sync.sh android main-src/frontend .
#
# 比对范围与 sync_branches.sh 一致：
# - lib、web、fonts 完全镜像，两边任一侧多出或缺少文件都算不一致；
# - pubspec.yaml、pubspec.lock；
# - 符号链接比对链接目标，空目录也要两侧一致；main 上被 .gitignore 忽略的文件不参与比对；
# - 分支若把 .DS_Store / ._* 提交进了这些目录，同样算不一致；
# - 原生壳（android/、ios/）自阶段 5 起归各分支所有，不再比对：分支可以直接改原生代码，
#   main 上 frontend/android|ios 只是初始来源，之后不会再被同步覆盖。<平台> 参数仅为兼容保留。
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
  (cd "$1" && find "$2" \( -type f -o -type l \) ! -name .DS_Store ! -name '._*')
  (cd "$1" && find "$2" -type d -empty | sed 's#$#/#')
}

drop_ignored() {
  if git -C "$MAIN_FE" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    local all ignored
    all="$(cat)"
    ignored="$(printf '%s\n' "$all" | (cd "$MAIN_FE" && git check-ignore --stdin) || true)"
    if [[ -n "$ignored" ]]; then
      printf '%s\n' "$all" | grep -vxF -f <(printf '%s\n' "$ignored") || true
    else
      printf '%s\n' "$all"
    fi
  else
    cat
  fi
}

FILES="$(
  {
    for d in lib web fonts; do
      list_dir "$MAIN_FE" "$d"
      list_dir "$BRANCH_ROOT" "$d"
    done
    printf '%s\n' pubspec.yaml pubspec.lock
  } | LC_ALL=C sort -u | drop_ignored
)"

ok=0
bad=0
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  a="$MAIN_FE/$f"
  b="$BRANCH_ROOT/$f"
  if [[ "$f" == */ ]]; then
    if [[ -d "$a" && -d "$b" ]]; then
      ok=$((ok + 1))
    else
      echo "空目录不一致  $f"
      bad=$((bad + 1))
    fi
    continue
  fi
  if [[ -L "$a" || -L "$b" ]]; then
    if [[ -L "$a" && -L "$b" && "$(readlink "$a")" == "$(readlink "$b")" ]]; then
      ok=$((ok + 1))
    else
      echo "链接不同  $f  main=$(readlink "$a" 2>/dev/null || echo 非链接) 分支=$(readlink "$b" 2>/dev/null || echo 非链接)"
      bad=$((bad + 1))
    fi
    continue
  fi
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

if git -C "$BRANCH_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  while IFS= read -r junk; do
    [[ -n "$junk" ]] || continue
    echo "分支提交了系统垃圾文件  $junk"
    bad=$((bad + 1))
  done < <(git -C "$BRANCH_ROOT" ls-files -- lib web fonts | grep -E '(^|/)(\.DS_Store|\._[^/]*)$' || true)
fi

echo "比对 $((ok + bad)) 个文件：一致 ${ok}，不一致 ${bad}"
[[ "$bad" -eq 0 ]]
