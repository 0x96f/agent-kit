#!/usr/bin/env bash
# install.sh - install this repo's skills and subagents for supported coding agents.
#
# Usage: install.sh [options] [skill ...]
#   -t, --target T     comma-separated targets (or repeatable):
#                        claude | opencode | codex | cursor | grok |
#                        copilot | gemini | pi | other | all
#   -l, --local        install into the current project (default)
#   -g, --global       install for your user account
#   -i, --interactive  always prompt for unspecified options and confirm
#   -f, --force        replace changed entries without asking (backed up first)
#   -n, --dry-run      show what would happen without changing anything
#   -h, --help         show this help
#
# Skills and agents are copied, and missing folders are created. If an entry
# already exists and differs, you are asked before it is replaced; without a
# terminal it is skipped unless --force is given. With no flags in a terminal,
# an interactive picker walks through targets, scope, and skills. Run it from
# the project you want to install into when using --local.

set -eu

REPO=$(cd "$(dirname "$0")" && pwd -P)
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_ROOT="$HOME/.skills-backup/$STAMP"

ALL_TARGETS=(claude opencode codex cursor grok copilot gemini pi other)

targets=()
scope="" force=0 dry=0 interactive=0 prompted=0
selected=()
all_skills=()
installed=0 replaced=0 unchanged=0 skipped=0

usage() { sed -n '2,/^$/p' "$0" | sed '/^$/d; s/^# \{0,1\}//'; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }
say() { if [ "$dry" -eq 1 ]; then printf '[dry run] %s\n' "$*"; else printf '%s\n' "$*"; fi; }
run() { [ "$dry" -eq 1 ] || "$@"; }

has_target() {
  local t
  if [ ${#targets[@]} -eq 0 ]; then return 1; fi
  for t in "${targets[@]}"; do [ "$t" = "$1" ] && return 0; done
  return 1
}

want() { has_target "$1"; }

want_shared_skills() {
  local t
  for t in opencode codex cursor grok copilot gemini pi other; do
    if want "$t"; then return 0; fi
  done
  return 1
}

resolve_target_token() {
  case $1 in
    1|claude)   printf '%s' claude ;;
    2|opencode) printf '%s' opencode ;;
    3|codex)    printf '%s' codex ;;
    4|cursor)   printf '%s' cursor ;;
    5|grok)     printf '%s' grok ;;
    6|copilot)  printf '%s' copilot ;;
    7|gemini)   printf '%s' gemini ;;
    8|pi)       printf '%s' pi ;;
    9|other)    printf '%s' other ;;
    a|A|all)    printf '%s' all ;;
    *)          return 1 ;;
  esac
}

# Parses a comma/space-separated target string into targets[].
# Returns 1 if any token is invalid (printing the bad token to stderr).
parse_targets() {
  local toks=() tok resolved t added=0
  IFS=', ' read -ra toks <<< "$1" || true
  if [ ${#toks[@]} -gt 0 ]; then
    for tok in "${toks[@]}"; do
      [ -n "$tok" ] || continue
      resolved=$(resolve_target_token "$tok") || {
        printf 'install: unknown target: %s\n' "$tok" >&2
        return 1
      }
      if [ "$resolved" = all ]; then
        for t in "${ALL_TARGETS[@]}"; do
          has_target "$t" || targets+=("$t")
        done
      else
        has_target "$resolved" || targets+=("$resolved")
      fi
      added=1
    done
  fi
  if [ "$added" -eq 0 ]; then
    printf 'install: target cannot be empty\n' >&2
    return 1
  fi
}

# ------------------------------------------------------------------ options
while [ $# -gt 0 ]; do
  case $1 in
    -t|--target)
      [ $# -ge 2 ] || die "$1 needs a value"
      parse_targets "$2" || exit 1
      shift ;;
    --target=*)
      parse_targets "${1#*=}" || exit 1 ;;
    -l|--local)       scope=local ;;
    -g|--global)      scope=global ;;
    -i|--interactive) interactive=1 ;;
    -f|--force)       force=1 ;;
    -n|--dry-run)     dry=1 ;;
    -h|--help)        usage; exit 0 ;;
    -*)               die "unknown option: $1 (see --help)" ;;
    *)                selected+=("$1") ;;
  esac
  shift
done

# Discover available skills up front so interactive prompts can list them.
for dir in "$REPO"/skills/*/; do
  [ -f "$dir/SKILL.md" ] && all_skills+=("$(basename "$dir")")
done
[ ${#all_skills[@]} -gt 0 ] || die "no skills found in $REPO/skills"

# ---------------------------------------------------------------- questions
if [ ${#targets[@]} -eq 0 ]; then
  [ -t 0 ] || die "no target given; pass --target claude|opencode|codex|cursor|grok|copilot|gemini|pi|other|all"
  prompted=1
  printf 'Install for (comma-separated numbers or names, e.g. 1,3,4 or all):\n'
  printf '  1) claude    (Claude Code)\n'
  printf '  2) opencode  (OpenCode)\n'
  printf '  3) codex     (OpenAI Codex CLI)\n'
  printf '  4) cursor    (Cursor)\n'
  printf '  5) grok      (Grok Build CLI)\n'
  printf '  6) copilot   (GitHub Copilot / VS Code)\n'
  printf '  7) gemini    (Gemini CLI)\n'
  printf '  8) pi        (Pi — requires subagent extension)\n'
  printf '  9) other     (Antigravity / skills only)\n'
  printf '  a) all       (Every target above)\n'
  while [ ${#targets[@]} -eq 0 ]; do
    printf 'Choose [1-9, a=all]: '
    read -r answer || exit 1
    if ! parse_targets "$answer"; then
      targets=()
      echo "Enter one or more numbers (1-9), target names, or 'all'."
    fi
  done
fi

if [ -z "$scope" ]; then
  scope=local
  if [ -t 0 ]; then
    prompted=1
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

# ------------------------------------------------------------------- skills
is_known_skill() {
  local s
  for s in "${all_skills[@]}"; do [ "$s" = "$1" ] && return 0; done
  return 1
}

is_selected() {
  local s
  if [ ${#selected[@]} -eq 0 ]; then return 1; fi
  for s in "${selected[@]}"; do [ "$s" = "$1" ] && return 0; done
  return 1
}

if [ ${#selected[@]} -eq 0 ] && [ -t 0 ] && { [ "$prompted" -eq 1 ] || [ "$interactive" -eq 1 ]; }; then
  prompted=1
  printf '\nAvailable skills:\n'
  idx=1
  for s in "${all_skills[@]}"; do
    printf '  %d) %s\n' "$idx" "$s"
    idx=$((idx + 1))
  done
  while [ ${#selected[@]} -eq 0 ]; do
    printf 'Select skills (comma-separated numbers/names, or Enter for all): '
    read -r answer || exit 1
    if [ -z "$answer" ] || [ "$answer" = all ] || [ "$answer" = a ] || [ "$answer" = A ]; then
      selected=("${all_skills[@]}")
      break
    fi
    toks=()
    IFS=', ' read -ra toks <<< "$answer" || true
    bad=0
    if [ ${#toks[@]} -gt 0 ]; then
      for tok in "${toks[@]}"; do
        [ -n "$tok" ] || continue
        case $tok in
          *[!0-9]*)
            if is_known_skill "$tok"; then
              is_selected "$tok" || selected+=("$tok")
            else
              printf 'install: no such skill: %s\n' "$tok" >&2
              bad=1
            fi ;;
          *)
            if [ "$tok" -ge 1 ] && [ "$tok" -le ${#all_skills[@]} ]; then
              sname=${all_skills[$((10#$tok - 1))]}
              is_selected "$sname" || selected+=("$sname")
            else
              printf 'install: skill number out of range: %s\n' "$tok" >&2
              bad=1
            fi ;;
        esac
      done
    fi
    if [ "$bad" -eq 1 ] || [ ${#selected[@]} -eq 0 ]; then
      selected=()
      echo "Enter numbers 1-${#all_skills[@]}, skill names, or press Enter for all."
    fi
  done
elif [ ${#selected[@]} -eq 0 ]; then
  selected=("${all_skills[@]}")
else
  for name in "${selected[@]}"; do
    is_known_skill "$name" || die "no such skill: $name"
  done
fi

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

# ------------------------------------------------------------- destinations
if [ "$scope" = local ]; then
  base=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
  base=$(cd "$base" && pwd -P)
  [ "$base" != "$REPO" ] || die "you are inside the skills repo; run this from your project, or use --global"
  claude_skills=$base/.claude/skills
  claude_agents=$base/.claude/agents
  shared_skills=$base/.agents/skills
  opencode_agents=$base/.opencode/agents
  codex_agents=$base/.codex/agents
  cursor_agents=$base/.cursor/agents
  grok_agents=$base/.grok/agents
  copilot_agents=$base/.github/agents
  gemini_agents=$base/.gemini/agents
  pi_agents=$base/.pi/agents
else
  base=$HOME
  claude_skills=$HOME/.claude/skills
  claude_agents=$HOME/.claude/agents
  shared_skills=$HOME/.agents/skills
  opencode_agents=${XDG_CONFIG_HOME:-$HOME/.config}/opencode/agents
  codex_agents=$HOME/.codex/agents
  cursor_agents=$HOME/.cursor/agents
  grok_agents=$HOME/.grok/agents
  copilot_agents=$HOME/.copilot/agents
  gemini_agents=$HOME/.gemini/agents
  pi_agents=$HOME/.pi/agent/agents
fi

target_list=$(IFS=,; printf '%s' "${targets[*]}")

# -------------------------------------------------------- interactive check
if [ -t 0 ] && { [ "$prompted" -eq 1 ] || [ "$interactive" -eq 1 ]; } && [ "$force" -eq 0 ] && [ "$dry" -eq 0 ]; then
  printf '\nPlan:\n'
  printf '  Targets: %s\n' "$target_list"
  printf '  Scope:   %s (%s)\n' "$scope" "$base"
  printf '  Skills:  %s (%d)\n' "$(IFS=' '; printf '%s' "${selected[*]}")" "${#selected[@]}"
  while :; do
    printf 'Proceed? [Y/n]: '
    read -r answer || exit 1
    case $answer in
      ''|y|Y|yes) break ;;
      n|N|no)     echo "Cancelled."; exit 0 ;;
      *)          echo "Enter y or n." ;;
    esac
  done
fi

# ------------------------------------------------------------------ install
# Asks whether to replace an existing entry. Sets $reply to y or n.
# Answering "a" replaces this and every later entry without asking again.
confirm_replace() {
  local answer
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
  local src=$1 dest=$2 label=${2#"$base"/} backup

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
  local name
  for name in "${selected[@]}"; do install_one "$REPO/skills/$name" "$1/$name"; done
}

install_agents() {
  local tool=$1 dest_dir=$2 ext=${3:-.md} file name
  for file in "$REPO/agents/$tool"/*"$ext"; do
    [ -f "$file" ] || continue
    name=$(basename "$file" "$ext")
    if is_selected "$name"; then install_one "$file" "$dest_dir/$name$ext"; fi
  done
}

echo "Installing ${#selected[@]} skills for $target_list ($scope: $base)"

if want claude; then
  install_skills "$claude_skills"
  install_agents claude "$claude_agents" .md
fi
# Non-Claude standard agents read skills from .agents/skills.
if want_shared_skills; then
  install_skills "$shared_skills"
fi
if want opencode; then install_agents opencode "$opencode_agents" .md; fi
if want codex;    then install_agents codex    "$codex_agents"    .toml; fi
if want cursor;   then install_agents cursor   "$cursor_agents"   .md; fi
if want grok;     then install_agents grok     "$grok_agents"     .md; fi
if want copilot;  then install_agents copilot  "$copilot_agents"  .agent.md; fi
if want gemini;   then install_agents gemini   "$gemini_agents"   .md; fi
if want pi;       then install_agents pi       "$pi_agents"       .md; fi

# ------------------------------------------------------------------ summary
echo
echo "Done: $installed installed, $replaced replaced, $unchanged already up to date, $skipped skipped."
want pi && echo "Note: Pi requires a subagent extension (such as pi-subagents) to load .pi/agents/*.md."
want other && echo "No agent files installed for other targets; workflows use native subagents or run in the main session."
[ $((installed + replaced)) -eq 0 ] || echo "Start a new session so the app picks up the changes."
