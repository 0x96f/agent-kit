#!/usr/bin/env bash
# install.sh - install this repo's skills (and agents) for Claude Code, OpenCode, or other agents.
#
# Usage: install.sh [options] [skill ...]
#   -t, --target T   claude | opencode | other | all   (asked if omitted)
#   -l, --local      install into the current project (default)
#   -g, --global     install for your user account
#   -f, --force      replace changed entries without asking (backed up first)
#   -n, --dry-run    show what would happen without changing anything
#   -h, --help       show this help
#
# Skills and agents are copied, and missing folders are created. If an entry
# already exists and differs, you are asked before it is replaced; without a
# terminal it is skipped unless --force is given. With no skill names, every
# skill in skills/ is installed. Run it from the project you want to install
# into when using --local.

set -eu

REPO=$(cd "$(dirname "$0")" && pwd -P)
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_ROOT="$HOME/.skills-backup/$STAMP"

target="" scope="" force=0 dry=0
selected=()
installed=0 replaced=0 unchanged=0 skipped=0

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }
say() { if [ "$dry" -eq 1 ]; then printf '[dry run] %s\n' "$*"; else printf '%s\n' "$*"; fi; }
run() { [ "$dry" -eq 1 ] || "$@"; }

# ------------------------------------------------------------------ options
while [ $# -gt 0 ]; do
  case $1 in
    -t|--target) [ $# -ge 2 ] || die "$1 needs a value"; target=$2; shift ;;
    --target=*)  target=${1#*=} ;;
    -l|--local)  scope=local ;;
    -g|--global) scope=global ;;
    -f|--force)  force=1 ;;
    -n|--dry-run) dry=1 ;;
    -h|--help)   usage; exit 0 ;;
    -*)          die "unknown option: $1 (see --help)" ;;
    *)           selected+=("$1") ;;
  esac
  shift
done

# ---------------------------------------------------------------- questions
if [ -z "$target" ]; then
  [ -t 0 ] || die "no target given; pass --target claude|opencode|other|all"
  printf 'Install for:\n  1) Claude Code\n  2) OpenCode\n  3) Other (Codex, Antigravity, Pi, etc.)\n  4) All\n'
  while [ -z "$target" ]; do
    printf 'Choose [1-4]: '
    read -r answer || exit 1
    case $answer in
      1|claude)   target=claude ;;
      2|opencode) target=opencode ;;
      3|other)    target=other ;;
      4|all)      target=all ;;
      *)          echo "Enter 1, 2, 3 or 4." ;;
    esac
  done
fi
case $target in
  claude|opencode|other|all) ;;
  *) die "unknown target: $target (use claude, opencode, other or all)" ;;
esac

if [ -z "$scope" ]; then
  scope=local
  if [ -t 0 ]; then
    while :; do
      printf 'Install for this project (local) or for your user (global)? [L/g]: '
      read -r answer || exit 1
      case $answer in
        ''|l|L|local)  scope=local; break ;;
        g|G|global)    scope=global; break ;;
        *)             echo "Enter l or g." ;;
      esac
    done
  fi
fi

# ------------------------------------------------------------- destinations
if [ "$scope" = local ]; then
  base=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
  base=$(cd "$base" && pwd -P)
  [ "$base" != "$REPO" ] || die "you are inside the skills repo; run this from your project, or use --global"
  claude_skills=$base/.claude/skills
  claude_agents=$base/.claude/agents
  shared_skills=$base/.agents/skills
  opencode_agents=$base/.opencode/agents
else
  base=$HOME
  claude_skills=$HOME/.claude/skills
  claude_agents=$HOME/.claude/agents
  shared_skills=$HOME/.agents/skills
  opencode_agents=${XDG_CONFIG_HOME:-$HOME/.config}/opencode/agents
fi

want() { [ "$target" = all ] || [ "$target" = "$1" ]; }

# ------------------------------------------------------------------- skills
if [ ${#selected[@]} -eq 0 ]; then
  for dir in "$REPO"/skills/*/; do
    [ -f "$dir/SKILL.md" ] && selected+=("$(basename "$dir")")
  done
else
  for name in "${selected[@]}"; do
    [ -f "$REPO/skills/$name/SKILL.md" ] || die "no such skill: $name"
  done
fi

is_selected() {
  for s in "${selected[@]}"; do [ "$s" = "$1" ] && return 0; done
  return 1
}

# feature-dev hands work to these three specialists.
if is_selected feature-dev; then
  for dep in code-explorer code-architect code-reviewer; do
    if ! is_selected "$dep"; then
      selected+=("$dep")
      echo "Adding $dep (needed by feature-dev)."
    fi
  done
fi

# docs-writer hands research and fact-checking to code-explorer.
if is_selected docs-writer && ! is_selected code-explorer; then
  selected+=(code-explorer)
  echo "Adding code-explorer (needed by docs-writer)."
fi

# architecture-review scans with architecture-scout and compares
# interfaces with code-architect.
if is_selected architecture-review; then
  for dep in architecture-scout code-architect; do
    if ! is_selected "$dep"; then
      selected+=("$dep")
      echo "Adding $dep (needed by architecture-review)."
    fi
  done
fi

# ------------------------------------------------------------------ install
# Asks whether to replace an existing entry. Sets $reply to y or n.
# Answering "a" replaces this and every later entry without asking again.
confirm_replace() {
  if [ "$force" -eq 1 ]; then reply=y; return; fi
  if [ ! -t 0 ]; then reply=n; return; fi
  while :; do
    printf '%s already exists%s. Replace it? [y/N/a=all] ' "$1" "$2"
    read -r answer || exit 1
    case $answer in
      y|Y|yes)  reply=y; return ;;
      ''|n|N|no) reply=n; return ;;
      a|A|all)  force=1; reply=y; return ;;
      *)        echo "Enter y, n or a." ;;
    esac
  done
}

install_one() {
  src=$1 dest=$2 label=${2#"$base"/}

  if [ -L "$dest" ]; then
    confirm_replace "$label" " as a link"
  elif [ -e "$dest" ]; then
    if diff -rq "$src" "$dest" >/dev/null 2>&1; then
      unchanged=$((unchanged + 1)); return
    fi
    confirm_replace "$label" " and differs"
  else
    run mkdir -p "$(dirname "$dest")"
    run cp -R "$src" "$dest"
    say "copy     $label"
    installed=$((installed + 1)); return
  fi

  if [ "$reply" != y ]; then
    say "skip     $label"
    skipped=$((skipped + 1)); return
  fi

  if [ -L "$dest" ]; then
    run rm "$dest"   # a link holds no content of its own
  else
    # Back up outside the skills/agents folders so the old copy is not loaded.
    backup=$BACKUP_ROOT$dest
    run mkdir -p "$(dirname "$backup")"
    run mv "$dest" "$backup"
    say "backup   $label -> $backup"
  fi
  run cp -R "$src" "$dest"
  say "replace  $label"
  replaced=$((replaced + 1))
}

install_skills() {
  for name in "${selected[@]}"; do install_one "$REPO/skills/$name" "$1/$name"; done
}

install_agents() {
  for file in "$REPO/agents/$1"/*.md; do
    [ -f "$file" ] || continue
    name=$(basename "$file" .md)
    if is_selected "$name"; then install_one "$file" "$2/$name.md"; fi
  done
}

echo "Installing ${#selected[@]} skills for $target ($scope: $base)"

if want claude; then
  install_skills "$claude_skills"
  install_agents claude "$claude_agents"
fi
# OpenCode and other standard agents read skills from .agents/skills.
if want other || want opencode; then
  install_skills "$shared_skills"
fi
if want opencode; then
  install_agents opencode "$opencode_agents"
fi

# ------------------------------------------------------------------ summary
echo
echo "Done: $installed installed, $replaced replaced, $unchanged already up to date, $skipped skipped."
want other && echo "No agent files installed for other targets; workflows use native subagents or run in the main session."
[ $((installed + replaced)) -eq 0 ] || echo "Start a new session so the app picks up the changes."
