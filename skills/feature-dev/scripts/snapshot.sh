#!/usr/bin/env bash
# snapshot.sh - capture a before/after git implementation baseline and delta.
#
# Usage:
#   snapshot.sh before [--out <dir>] [repo-dir]
#   snapshot.sh after <snapshot-dir> [repo-dir]
#
# Saves baseline diffs and before-content of pre-existing dirty/untracked files
# outside the repository, then computes the exact implementation delta and
# provenance for code review.

set -euo pipefail

MAX_COPY_BYTES=5242880

TMP_BASE=${TMPDIR:-/tmp}
TMP_BASE=${TMP_BASE%/}

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'snapshot: %s\n' "$*" >&2; exit 2; }

normalize_abs_path() {
  awk -v p="$1" 'BEGIN {
    n = split(p, parts, "/")
    top = 0
    for (i = 1; i <= n; i++) {
      seg = parts[i]
      if (seg == "" || seg == ".") continue
      if (seg == "..") {
        if (top > 0) top--
      } else {
        stack[++top] = seg
      }
    }
    if (top == 0) {
      print "/"
    } else {
      out = ""
      for (i = 1; i <= top; i++) out = out "/" stack[i]
      print out
    }
  }'
}

resolve_path_no_create() {
  local p=$1
  case "$p" in
    /*) ;;
    *) p="$PWD/$p" ;;
  esac
  local cur=$p suffix="" base parent real_cur collapsed
  while [ ! -d "$cur" ]; do
    base=$(basename -- "$cur")
    suffix="/${base}${suffix}"
    parent=$(dirname -- "$cur")
    [ "$parent" != "$cur" ] || break
    cur=$parent
  done
  real_cur=$(cd "$cur" && pwd -P)
  collapsed=$(normalize_abs_path "${real_cur%/}${suffix}")
  cur=$collapsed
  suffix=""
  while [ ! -d "$cur" ]; do
    base=$(basename -- "$cur")
    suffix="/${base}${suffix}"
    parent=$(dirname -- "$cur")
    [ "$parent" != "$cur" ] || break
    cur=$parent
  done
  real_cur=$(cd "$cur" && pwd -P)
  if [ "$real_cur" = "/" ]; then
    printf '/%s\n' "${suffix#/}"
  else
    printf '%s%s\n' "$real_cur" "$suffix"
  fi
}

current_branch_name() {
  local root=$1 b=""
  b=$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null \
    || git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null \
    || true)
  printf '%s' "${b:-HEAD}"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$1" | awk '{print $NF}'
  else
    die "no SHA-256 tool found (need sha256sum, shasum, or openssl)"
  fi
}

file_fingerprint() {
  local abs=$1
  if [ -L "$abs" ]; then
    printf 'SYMLINK:%s' "$(readlink "$abs" 2>/dev/null || echo '?')"
  elif [ -f "$abs" ]; then
    sha256_file "$abs"
  elif [ ! -e "$abs" ]; then
    printf 'DELETED'
  else
    printf 'SPECIAL'
  fi
}

file_size() {
  wc -c < "$1" | tr -d ' '
}

git_ro() {
  local root=$1
  shift
  git -C "$root" -c core.quotepath=false "$@"
}

collect_worktree_tsv() {
  local root=$1 staged_f=$2 unstaged_f=$3 untracked_f=$4 out_tsv=$5
  : > "$out_tsv"

  git_ro "$root" diff --no-ext-diff --cached --name-only > "$staged_f"
  git_ro "$root" diff --no-ext-diff --name-only > "$unstaged_f"
  git_ro "$root" ls-files --others --exclude-standard > "$untracked_f"

  local combined
  combined=$(mktemp "${TMP_BASE}/snapshot-paths-XXXXXX")
  cat "$staged_f" "$unstaged_f" "$untracked_f" | awk 'NF > 0' | LC_ALL=C sort -u > "$combined"

  local path state fp idx_oid
  while IFS= read -r path; do
    state=""
    if grep -Fxq -- "$path" "$staged_f"; then state="${state:+${state},}staged"; fi
    if grep -Fxq -- "$path" "$unstaged_f"; then state="${state:+${state},}unstaged"; fi
    if grep -Fxq -- "$path" "$untracked_f"; then state="${state:+${state},}untracked"; fi
    fp=$(file_fingerprint "$root/$path")
    case ",$state," in
      *,staged,*)
        idx_oid=$(git -C "$root" rev-parse --verify ":$path" 2>/dev/null || echo "DELETED")
        fp="${fp}|idx:${idx_oid}"
        ;;
    esac
    printf '%s\t%s\t%s\n' "$path" "$state" "$fp" >> "$out_tsv"
  done < "$combined"

  rm -f "$combined"
}

cmd_before() {
  local out_dir="" dir="."
  while [ $# -gt 0 ]; do
    case $1 in
      --out) [ $# -ge 2 ] || die "--out needs a directory"; out_dir=$2; shift ;;
      -h|--help) usage; exit 0 ;;
      --) shift; break ;;
      -*) die "unknown option: $1" ;;
      *) break ;;
    esac
    shift
  done
  if [ $# -ge 1 ]; then
    dir=$1
    shift
  fi
  [ $# -eq 0 ] || die "unexpected extra arguments: $*"
  [ -d "$dir" ] || die "not a directory: $dir"

  local root
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) \
    || die "not a git repository: $dir (use a file-level before/after ledger instead)"

  if [ -n "$out_dir" ]; then
    out_dir=$(resolve_path_no_create "$out_dir")
    case "$out_dir" in
      "$root"|"$root"/*) die "snapshot dir must be outside the repository: $out_dir" ;;
    esac
    mkdir -p "$out_dir"
    out_dir=$(cd "$out_dir" && pwd -P)
  else
    out_dir=$(mktemp -d "${TMP_BASE}/feature-dev-XXXXXX")
  fi

  case "$out_dir" in
    "$root"|"$root"/*) die "snapshot dir must be outside the repository: $out_dir" ;;
  esac

  local head_sha branch
  head_sha=$(git -C "$root" rev-parse --verify HEAD 2>/dev/null || echo "UNBORN")
  branch=$(current_branch_name "$root")

  {
    printf 'REPO_ROOT=%q\n' "$root"
    printf 'BASELINE_COMMIT=%q\n' "$head_sha"
    printf 'BRANCH=%q\n' "$branch"
  } > "$out_dir/meta.env"

  git_ro "$root" status --porcelain=v1 > "$out_dir/before-status.txt"
  git_ro "$root" diff --no-ext-diff --no-textconv > "$out_dir/unstaged.diff"
  git_ro "$root" diff --no-ext-diff --no-textconv --cached > "$out_dir/staged.diff"

  collect_worktree_tsv "$root" \
    "$out_dir/before-staged.list" \
    "$out_dir/before-unstaged.list" \
    "$out_dir/before-untracked.list" \
    "$out_dir/preexisting.tsv"

  rm -rf "$out_dir/before-files"
  mkdir -p "$out_dir/before-files"
  local path state fp abs dest sz
  while IFS=$'\t' read -r path state fp; do
    [ -n "$path" ] || continue
    case "$path" in /*|../*|*/../*|*/..) continue ;; esac
    abs="$root/$path"
    if [ -f "$abs" ] && [ ! -L "$abs" ]; then
      sz=$(file_size "$abs")
      if [ "$sz" -le "$MAX_COPY_BYTES" ]; then
        dest="$out_dir/before-files/$path"
        mkdir -p "$(dirname -- "$dest")"
        cp -f "$abs" "$dest"
      fi
    fi
  done < "$out_dir/preexisting.tsv"

  local count
  count=$(wc -l < "$out_dir/preexisting.tsv" | tr -d ' ')

  printf 'SNAPSHOT_DIR: %s\n' "$out_dir"
  printf 'REPO_ROOT: %s\n' "$root"
  printf 'BASELINE_COMMIT: %s\n' "$head_sha"
  printf 'BRANCH: %s\n' "$branch"
  printf 'PREEXISTING_PATHS: %s\n' "$count"
  if [ "$count" -gt 0 ]; then
    awk -F'\t' 'NR <= 30 { printf "  %s [%s]\n", $1, $2 }' "$out_dir/preexisting.tsv"
    if [ "$count" -gt 30 ]; then
      printf '  ... %s more (see %s/preexisting.tsv)\n' "$((count - 30))" "$out_dir"
    fi
  fi
}

cmd_after() {
  [ $# -ge 1 ] || die "after requires <snapshot-dir>"
  local snap_dir=$1
  shift
  [ -d "$snap_dir" ] || die "snapshot directory not found: $snap_dir"
  [ -f "$snap_dir/meta.env" ] || die "missing baseline metadata in: $snap_dir"

  local REPO_ROOT="" BASELINE_COMMIT="" BRANCH=""
  # shellcheck disable=SC1091
  . "$snap_dir/meta.env"

  local dir=${1:-$REPO_ROOT}
  local root
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) \
    || die "not a git repository: $dir"

  local current_head current_branch
  current_head=$(git -C "$root" rev-parse --verify HEAD 2>/dev/null || echo "UNBORN")
  current_branch=$(current_branch_name "$root")

  git_ro "$root" status --porcelain=v1 > "$snap_dir/after-status.txt"
  git_ro "$root" diff --no-ext-diff --no-textconv > "$snap_dir/after-unstaged.diff"
  git_ro "$root" diff --no-ext-diff --no-textconv --cached > "$snap_dir/after-staged.diff"

  collect_worktree_tsv "$root" \
    "$snap_dir/after-staged.list" \
    "$snap_dir/after-unstaged.list" \
    "$snap_dir/after-untracked.list" \
    "$snap_dir/after-worktree.tsv"

  : > "$snap_dir/impl-commits.txt"
  : > "$snap_dir/committed.list"
  local head_note="same"

  if [ "$BASELINE_COMMIT" = "UNBORN" ] && [ "$current_head" != "UNBORN" ]; then
    head_note="new-history"
    git_ro "$root" log --oneline "$current_head" > "$snap_dir/impl-commits.txt"
    git_ro "$root" ls-tree -r --name-only "$current_head" | LC_ALL=C sort -u > "$snap_dir/committed.list"
  elif [ "$BASELINE_COMMIT" != "UNBORN" ] && [ "$current_head" != "UNBORN" ] && [ "$current_head" != "$BASELINE_COMMIT" ]; then
    if git -C "$root" merge-base --is-ancestor "$BASELINE_COMMIT" "$current_head" 2>/dev/null; then
      head_note="advanced"
      git_ro "$root" log --oneline "${BASELINE_COMMIT}..${current_head}" > "$snap_dir/impl-commits.txt"
      git_ro "$root" diff --name-only "${BASELINE_COMMIT}..${current_head}" | LC_ALL=C sort -u > "$snap_dir/committed.list"
    else
      head_note="diverged"
      git_ro "$root" diff --name-only "${BASELINE_COMMIT}..${current_head}" | LC_ALL=C sort -u > "$snap_dir/committed.list"
    fi
  fi

  local delta="$snap_dir/delta.txt"
  {
    printf 'SNAPSHOT_DIR: %s\n' "$snap_dir"
    printf 'REPO_ROOT: %s\n' "$root"
    printf 'BASELINE_COMMIT: %s\n' "$BASELINE_COMMIT"
    printf 'CURRENT_HEAD: %s (%s)\n' "$current_head" "$head_note"
    printf 'BRANCH: %s -> %s\n' "$BRANCH" "$current_branch"

    printf '\nIMPLEMENTATION_COMMITS:\n'
    if [ -s "$snap_dir/impl-commits.txt" ]; then
      sed 's/^/  /' "$snap_dir/impl-commits.txt"
    else
      echo "  none"
    fi

    printf '\nPREEXISTING_CHANGE_LEDGER:\n'
    if [ -s "$snap_dir/preexisting.tsv" ]; then
      awk -F'\t' '
        FILENAME == ARGV[1] { committed[$0] = 1; next }
        FILENAME == ARGV[2] { after_state[$1] = $2; after_fp[$1] = $3; next }
        {
          p = $1; bstate = $2; bfp = $3
          if (p in committed) {
            status = "committed-during-impl"
          } else if (!(p in after_state)) {
            status = "cleaned-or-reverted"
          } else if (after_fp[p] != bfp || after_state[p] != bstate) {
            status = "modified-during-impl (" bstate " -> " after_state[p] ")"
          } else {
            status = "unchanged (" bstate ")"
          }
          printf "  %s | %s\n", p, status
        }
      ' "$snap_dir/committed.list" "$snap_dir/after-worktree.tsv" "$snap_dir/preexisting.tsv"
    else
      echo "  none"
    fi

    printf '\nIMPLEMENTATION_CHANGED_PATHS:\n'
    awk -F'\t' '
      FILENAME == ARGV[1] { pre_state[$1] = $2; pre_fp[$1] = $3; next }
      FILENAME == ARGV[2] { committed[$0] = 1; all[$0] = 1; next }
      FILENAME == ARGV[3] { after_state[$1] = $2; after_fp[$1] = $3; all[$1] = 1; next }
      END {
        n = 0
        for (p in all) {
          in_c = (p in committed)
          in_a = (p in after_state)
          in_pre = (p in pre_state)
          # Skip paths that were preexisting and completely untouched.
          if (!in_c && in_pre && in_a && after_fp[p] == pre_fp[p] && after_state[p] == pre_state[p]) {
            continue
          }
          prov = ""
          if (in_c) prov = "committed"
          if (in_a) prov = (prov ? prov "," : "") after_state[p]
          if (in_pre) prov = prov " (touched preexisting)"
          printf "  %s | %s\n", p, prov
          n++
        }
        if (n == 0) print "  none"
      }
    ' "$snap_dir/preexisting.tsv" "$snap_dir/committed.list" "$snap_dir/after-worktree.tsv" | LC_ALL=C sort
  } > "$delta"

  cat "$delta"
}

[ $# -ge 1 ] || { usage; exit 2; }
case $1 in
  before) shift; cmd_before "$@" ;;
  after)  shift; cmd_after "$@" ;;
  -h|--help) usage; exit 0 ;;
  *) die "unknown subcommand: $1 (use before or after)" ;;
esac
