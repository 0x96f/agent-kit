#!/usr/bin/env bash
# hotspots.sh - find frequently changed directories and files from git history.
#
# Usage: hotspots.sh [-n commits] [-l limit] [repo-dir]
#   -n N   number of recent non-merge commits to scan (default: 200)
#   -l N   max files to print (default: 25)
#   -h     show this help
#
# Read-only. Counts touches only for paths that still exist in HEAD so deleted
# or renamed files do not crowd out live modules.

set -euo pipefail

commits=200
limit=25

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'hotspots: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case $1 in
    -n) [ $# -ge 2 ] || die "-n needs a value"; commits=$2; shift ;;
    -l) [ $# -ge 2 ] || die "-l needs a value"; limit=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) break ;;
  esac
  shift
done

case "$commits" in ''|*[!0-9]*) die "commits must be a positive integer" ;; esac
case "$limit" in ''|*[!0-9]*) die "limit must be a positive integer" ;; esac
[ "$commits" -gt 0 ] || die "commits must be greater than 0"
[ "$limit" -gt 0 ] || die "limit must be greater than 0"

dir=${1:-.}
[ -d "$dir" ] || die "not a directory: $dir"
root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || die "not a git repository: $dir"

if ! git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1; then
  echo "No commits found in $root."
  exit 0
fi

scanned=$(git -C "$root" rev-list --no-merges --count -n "$commits" HEAD)
log_args=(log -n "$commits" --no-merges --name-only --pretty=format:)
if [ "$scanned" -eq 0 ]; then
  scanned=$(git -C "$root" rev-list --count -n "$commits" HEAD)
  log_args=(log -n "$commits" --name-only --pretty=format:)
fi

tmp_base=${TMPDIR:-/tmp}
tmp_base=${tmp_base%/}
tmp_dir=$(mktemp -d "${tmp_base}/hotspots-XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT

git -C "$root" -c core.quotepath=false ls-files > "$tmp_dir/tracked.txt"
git -C "$root" -c core.quotepath=false "${log_args[@]}" -- | awk 'NF > 0' > "$tmp_dir/touches.txt"

printf 'REPO: %s\n' "$root"
printf 'SCANNED_COMMITS: %s\n' "$scanned"

if [ ! -s "$tmp_dir/touches.txt" ]; then
  echo "No file changes found in scanned commits."
  exit 0
fi

# Keep only touches for files currently tracked in the repo.
awk '
  NR == FNR { tracked[$0] = 1; next }
  $0 in tracked {
    files[$0]++
    dir = $0
    if (index(dir, "/") == 0) {
      dir = "."
    } else {
      sub(/\/[^\/]+$/, "", dir)
    }
    dirs[dir]++
    if (!seen_dir_file[dir SUBSEP $0]++) {
      dir_unique[dir]++
    }
  }
  END {
    for (d in dirs) {
      printf "DIR\t%d\t%d\t%s\n", dirs[d], dir_unique[d], d
    }
    for (f in files) {
      printf "FILE\t%d\t%s\n", files[f], f
    }
  }
' "$tmp_dir/tracked.txt" "$tmp_dir/touches.txt" > "$tmp_dir/counts.tsv"

awk -F'\t' '$1 == "DIR" { printf "%6d  %4d  %s\n", $2, $3, $4 }' "$tmp_dir/counts.tsv" \
  | sort -k1,1nr -k2,2nr -k3,3 > "$tmp_dir/dirs.txt"
awk -F'\t' '$1 == "FILE" { printf "%6d  %s\n", $2, $3 }' "$tmp_dir/counts.tsv" \
  | sort -k1,1nr -k2,2 > "$tmp_dir/files.txt"

printf '\n== Top directories (touches | files | path)\n'
head -n 15 "$tmp_dir/dirs.txt"

printf '\n== Top files (touches | path)\n'
head -n "$limit" "$tmp_dir/files.txt"
