#!/usr/bin/env bash
# worktree-init.sh - create an isolated git worktree and symlink untracked local env files.
#
# Usage: worktree-init.sh [-b base-ref] <branch> [dest-dir]
#   -b REF  base ref when creating a new branch (default: HEAD)
#   -h      show this help
#
# Creates the worktree outside the current repository so parallel agents can
# work on separate branches without colliding on files or missing local .env files.

set -euo pipefail

base_ref="HEAD"

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'worktree-init: %s\n' "$*" >&2; exit 2; }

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

while [ $# -gt 0 ]; do
  case $1 in
    -b) [ $# -ge 2 ] || die "-b needs a ref"; base_ref=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) break ;;
  esac
  shift
done

[ $# -ge 1 ] || die "missing branch name (see --help)"
[ $# -le 2 ] || die "too many arguments (see --help)"

branch=$1
dest=${2:-}
case "$branch" in ''|-*) die "invalid branch name: $branch" ;; esac
case "$base_ref" in ''|-*) die "invalid base ref: $base_ref" ;; esac

root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
root=$(cd "$root" && pwd -P)

if [ -z "$dest" ]; then
  repo_name=$(basename "$root")
  parent_dir=$(dirname "$root")
  slug=$(printf '%s' "$branch" | tr '/ ' '--' | tr -cd 'A-Za-z0-9._-')
  [ -n "$slug" ] || die "cannot derive directory name from branch: $branch"
  dest="$parent_dir/${repo_name}-${slug}"
fi

# Resolve dest without creating directories so we can reject paths inside the repo cleanly.
dest_abs=$(resolve_path_no_create "$dest")

case "$dest_abs" in
  "$root"|"$root"/*) die "worktree destination must be outside the repository: $dest_abs" ;;
esac
[ ! -e "$dest_abs" ] && [ ! -L "$dest_abs" ] || die "destination already exists: $dest_abs"

mkdir -p "$(dirname -- "$dest_abs")"
dest_parent_real=$(cd "$(dirname -- "$dest_abs")" && pwd -P)
dest_abs="${dest_parent_real%/}/$(basename -- "$dest_abs")"
case "$dest_abs" in
  "$root"|"$root"/*) die "worktree destination must be outside the repository: $dest_abs" ;;
esac
[ ! -e "$dest_abs" ] && [ ! -L "$dest_abs" ] || die "destination already exists: $dest_abs"

if git -C "$root" show-ref --verify --quiet "refs/heads/$branch"; then
  git -C "$root" worktree add -q "$dest_abs" "$branch"
else
  base_sha=$(git -C "$root" rev-parse --verify "${base_ref}^{commit}" 2>/dev/null) \
    || die "invalid base ref: $base_ref"
  git -C "$root" worktree add -q -b "$branch" "$dest_abs" "$base_sha"
fi

linked=""
for name in .env .env.local .env.development.local .env.test.local .env.production.local .envrc; do
  src="$root/$name"
  dst="$dest_abs/$name"
  if [ -f "$src" ] && [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
    # Only symlink untracked local files; tracked files are already checked out.
    if ! git -C "$root" ls-files --error-unmatch "$name" >/dev/null 2>&1; then
      ln -s "$src" "$dst"
      linked="${linked:+${linked}, }${name}"
    fi
  fi
done

printf 'WORKTREE_DIR: %s\n' "$dest_abs"
printf 'BRANCH: %s\n' "$branch"
printf 'LINKED_ENV: %s\n' "${linked:-none}"
