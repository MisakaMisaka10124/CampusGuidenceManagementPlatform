#!/usr/bin/env bash
# Three-branch deterministic file sync tool (F-48)
# Syncs shared Flutter frontend files from `main` (nested under `frontend/`) to
# flat-root mobile branches `android` and `ios` WITHOUT EVER running `git merge`.
#
# Usage:
#   ./scripts/sync_branches.sh --dry-run [android|ios|all]
#   ./scripts/sync_branches.sh [android|ios|all]
#
# Safety guarantees:
# - Never runs `git merge` between main / android / ios (branches have different layouts).
# - Refuses to run if working tree is dirty (unless --dry-run).
# - Prints SHA-256 verification summary of every synced file/directory.

set -euo pipefail

DRY_RUN=false
TARGET="all"

for arg in "$@"; do
  case "$arg" in
    --dry-run|-n) DRY_RUN=true ;;
    android|ios|all) TARGET="$arg" ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "ERROR: Must be run inside a git repository." >&2
  exit 1
fi

ORIG_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$ORIG_BRANCH" != "main" ]]; then
  echo "ERROR: Please run this script from the 'main' branch (current: $ORIG_BRANCH)." >&2
  exit 1
fi

if [[ "$DRY_RUN" == "false" ]] && [[ -n "$(git status --porcelain)" ]]; then
  echo "ERROR: Working tree is dirty. Commit or stash changes on 'main' first." >&2
  exit 1
fi

# Shared directories/files mapped from main:frontend/<path> -> <branch>:<path>
SHARED_PATHS=(
  "lib"
  "web"
  "pubspec.yaml"
)

ANDROID_EXTRA_PATHS=(
  "android/app/src/main/kotlin/cn/campusatlas/campus_atlas/MainActivity.kt"
  "android/app/src/main/AndroidManifest.xml"
  "android/app/src/main/res/xml/network_security_config.xml"
  "android/app/build.gradle.kts"
)

IOS_EXTRA_PATHS=(
  "ios/Runner/AppDelegate.swift"
  "ios/Runner/Info.plist"
  "ios/Runner.xcodeproj/project.pbxproj"
  "ios/Flutter/Debug.xcconfig"
  "ios/Flutter/Release.xcconfig"
  "ios/Flutter/Dev.xcconfig"
  "ios/Flutter/Staging.xcconfig"
  "ios/Flutter/Prod.xcconfig"
  "ios/Flutter/LocalSigning.xcconfig.example"
)

hash_tree() {
  local base="$1"
  local rel="$2"
  local full="$base/$rel"
  if [[ -f "$full" ]]; then
    shasum -a 256 "$full" | awk '{print $1}'
  elif [[ -d "$full" ]]; then
    (cd "$full" && find . -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | awk '{print $1}')
  else
    echo "MISSING"
  fi
}

sync_one_branch() {
  local branch="$1"
  shift
  local paths=("$@")

  if ! git show-ref --verify --quiet "refs/heads/$branch"; then
    echo "SKIP: local branch '$branch' does not exist."
    return 0
  fi

  echo "=========================================="
  echo "Target branch: $branch (dry-run=$DRY_RUN)"
  echo "=========================================="

  local tmp_stage
  tmp_stage="$(mktemp -d)"
  trap 'rm -rf "$tmp_stage"' RETURN

  for rel in "${paths[@]}"; do
    local src="$REPO_ROOT/frontend/$rel"
    if [[ ! -e "$src" ]]; then
      echo "  [WARN] Missing on main: frontend/$rel"
      continue
    fi
    local sha
    sha="$(hash_tree "$REPO_ROOT/frontend" "$rel")"
    echo "  [MAP] main:frontend/$rel -> $branch:$rel  (sha256: ${sha:0:16}...)"
    if [[ "$DRY_RUN" == "false" ]]; then
      mkdir -p "$tmp_stage/$(dirname "$rel")"
      cp -R "$src" "$tmp_stage/$rel"
    fi
  done

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "  (dry-run complete — no files modified, no branch switched)"
    return 0
  fi

  git checkout "$branch"
  for rel in "${paths[@]}"; do
    if [[ ! -e "$tmp_stage/$rel" ]]; then
      continue
    fi
    rm -rf "$REPO_ROOT/$rel"
    mkdir -p "$REPO_ROOT/$(dirname "$rel")"
    cp -R "$tmp_stage/$rel" "$REPO_ROOT/$rel"
    local dst_sha
    dst_sha="$(hash_tree "$REPO_ROOT" "$rel")"
    local src_sha
    src_sha="$(hash_tree "$tmp_stage" "$rel")"
    if [[ "$dst_sha" != "$src_sha" ]]; then
      echo "  [ERROR] SHA-256 mismatch on $branch:$rel!" >&2
      git checkout "$ORIG_BRANCH"
      exit 1
    fi
    echo "  [OK] Verified $branch:$rel (sha256: ${dst_sha:0:16}...)"
  done

  echo "  Updated '$branch' working tree. Review with 'git status' / 'git diff' and commit on '$branch'."
  git checkout "$ORIG_BRANCH"
}

if [[ "$TARGET" == "android" || "$TARGET" == "all" ]]; then
  sync_one_branch "android" "${SHARED_PATHS[@]}" "${ANDROID_EXTRA_PATHS[@]}"
fi

if [[ "$TARGET" == "ios" || "$TARGET" == "all" ]]; then
  sync_one_branch "ios" "${SHARED_PATHS[@]}" "${IOS_EXTRA_PATHS[@]}"
fi

echo "Done. Reminder: NEVER run 'git merge main' into 'android' or 'ios'."
