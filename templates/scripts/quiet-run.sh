#!/usr/bin/env bash
# quiet-run.sh - run a command quietly, printing one line on pass or the tail on failure.
#
# Usage: quiet-run.sh [-n lines] [-l label] [--] <command> [args ...]
#   -n N      lines of output to print on failure (default: 40)
#   -l LABEL  short label for the summary line (default: command)
#   -h        show this help
#
# On exit 0, removes the temporary log and prints a single PASS line.
# On failure, prints the last N lines, keeps the full log in TMPDIR, and exits
# with the command's original status code.

set -euo pipefail

tail_lines=40
label=""

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'quiet-run: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case $1 in
    -n) [ $# -ge 2 ] || die "-n needs a number"; tail_lines=$2; shift ;;
    -l) [ $# -ge 2 ] || die "-l needs a label"; label=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) break ;;
  esac
  shift
done

[ $# -gt 0 ] || die "missing command (see --help)"
case "$tail_lines" in ''|*[!0-9]*) die "-n must be a non-negative integer" ;; esac

if [ -z "$label" ]; then
  label="$*"
  if [ "${#label}" -gt 60 ]; then
    label="${label:0:57}..."
  fi
fi

tmp_base=${TMPDIR:-/tmp}
tmp_base=${tmp_base%/}
log_file=$(mktemp "${tmp_base}/quiet-run-XXXXXX")
SECONDS=0

rc=0
"$@" > "$log_file" 2>&1 || rc=$?
elapsed=$SECONDS

if [ "$rc" -eq 0 ]; then
  rm -f "$log_file"
  printf 'PASS %s (%ss)\n' "$label" "$elapsed"
  exit 0
fi

total_lines=$(wc -l < "$log_file" | tr -d ' ')
no_trailing_nl=0
if [ -s "$log_file" ] && [ "$(tail -c 1 "$log_file" | wc -l | tr -d ' ')" -eq 0 ]; then
  total_lines=$((total_lines + 1))
  no_trailing_nl=1
fi
printf 'FAIL %s (exit %s, %ss, %s lines, log: %s)\n' "$label" "$rc" "$elapsed" "$total_lines" "$log_file"
if [ "$tail_lines" -gt 0 ] && [ "$total_lines" -gt 0 ]; then
  if [ "$total_lines" -gt "$tail_lines" ]; then
    printf '... showing last %s of %s lines ...\n' "$tail_lines" "$total_lines"
  fi
  tail -n "$tail_lines" "$log_file"
  if [ "$no_trailing_nl" -eq 1 ]; then
    printf '\n'
  fi
fi
exit "$rc"
