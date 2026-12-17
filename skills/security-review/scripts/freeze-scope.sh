#!/usr/bin/env bash
# freeze-scope.sh - freeze and verify a deterministic scope manifest for security-review.
#
# Usage:
#   freeze-scope.sh freeze [options] [-- path ...]
#     --range <A..B|A...B>   review an explicit commit range
#     --rev <rev>            review a single commit revision
#     --pr <number|url>      review an explicit GitHub PR via gh
#     --base <ref|sha>       local review with an explicit baseline commit
#     --pending-only         local review of pending worktree changes only (HEAD baseline)
#     --repo <dir>           repository directory (default: .)
#     --out <dir>            output directory outside the repo (default: mktemp)
#   freeze-scope.sh verify <scope-dir>
#
# Exit codes:
#   0 = scope frozen with changes / verification passed
#   1 = verification mismatch or runtime error
#   2 = usage error
#   3 = scope discovery incomplete (missing/ambiguous base or PR objects)
#   4 = empty scope (No reviewable changes found in the resolved scope.)

set -euo pipefail

MAX_COPY_BYTES=5242880
EMPTY_TREE=4b825dc642cb6eb9a060e54bf8d69288fbee4904
TMP_BASE=${TMPDIR:-/tmp}
TMP_BASE=${TMP_BASE%/}

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'freeze-scope: %s\n' "$*" >&2; exit 2; }
incomplete() {
  printf 'SCOPE_STATUS: incomplete\n'
  printf 'REASON: %s\n' "$*"
  exit 3
}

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

sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 | awk '{print $NF}'
  else
    die "no SHA-256 tool found (need sha256sum, shasum, or openssl)"
  fi
}

file_hash() {
  local abs=$1
  if [ -L "$abs" ]; then
    printf 'SYMLINK:%s' "$(readlink "$abs" 2>/dev/null || echo '?')" | sha256_stdin
  elif [ -f "$abs" ]; then
    sha256_file "$abs"
  elif [ ! -e "$abs" ]; then
    printf 'MISSING'
  else
    printf 'SPECIAL'
  fi
}

git_ro() {
  local root=$1
  shift
  git -C "$root" -c core.quotepath=false "$@"
}

git_head_entry_hash() {
  local root=$1 path=$2 line mode oid
  line=$(git_ro "$root" ls-tree HEAD -- "$path" 2>/dev/null | head -n 1 || true)
  if [ -n "$line" ]; then
    mode=${line%% *}
    if [ "$mode" = "160000" ]; then
      oid=$(printf '%s\n' "$line" | awk '{print $3}')
      printf 'GITLINK:%s' "$oid" | sha256_stdin
      return 0
    fi
  fi
  git_ro "$root" show "HEAD:$path" 2>/dev/null | sha256_stdin
}

git_index_entry_hash() {
  local root=$1 path=$2 line mode oid
  line=$(git_ro "$root" ls-files --stage -- "$path" 2>/dev/null | head -n 1 || true)
  if [ -z "$line" ]; then
    printf 'MISSING'
    return 0
  fi
  mode=${line%% *}
  oid=$(printf '%s\n' "$line" | awk '{print $2}')
  if [ "$mode" = "160000" ]; then
    printf 'GITLINK:%s' "$oid" | sha256_stdin
  else
    git_ro "$root" cat-file blob "$oid" 2>/dev/null | sha256_stdin
  fi
}

snapshot_index_blob() {
  local root=$1 path=$2 dest_root=$3 line mode oid sz
  case "$path" in /*|../*|*/../*|*/..) return 0 ;; esac
  line=$(git_ro "$root" ls-files --stage -- "$path" 2>/dev/null | head -n 1 || true)
  [ -n "$line" ] || return 0
  mode=${line%% *}
  [ "$mode" != "160000" ] && [ "$mode" != "120000" ] || return 0
  oid=$(printf '%s\n' "$line" | awk '{print $2}')
  sz=$(git_ro "$root" cat-file -s "$oid" 2>/dev/null || echo 0)
  if [ "$sz" -le "$MAX_COPY_BYTES" ]; then
    mkdir -p "$(dirname -- "$dest_root/$path")"
    git_ro "$root" cat-file blob "$oid" > "$dest_root/$path"
  fi
}

resolve_single_merge_base() {
  local root=$1 a=$2 b=$3
  local bases count
  bases=$(git -C "$root" merge-base --all "$a" "$b" 2>/dev/null || true)
  count=$(printf '%s\n' "$bases" | awk 'NF > 0 { n++ } END { print n + 0 }')
  if [ "$count" -ne 1 ]; then
    return 1
  fi
  printf '%s' "$bases" | awk 'NF > 0 { print; exit }'
}

# Build worktree.patch, staged.patch, and worktree-entries.tsv for a repo and optional path filter file.
# If snapshot_dir is non-empty, copies exact worktree bytes into snapshot_dir/<path>
# and divergent staged blob bytes into staged_snapshot_dir/<path>.
capture_worktree() {
  local root=$1 patch_out=$2 staged_patch_out=$3 entries_out=$4 path_file=$5 snapshot_dir=$6 staged_snapshot_dir=$7
  local -a pargs=()
  if [ -s "$path_file" ]; then
    local p
    while IFS= read -r p; do
      if [ -n "$p" ]; then pargs+=("$p"); fi
    done < "$path_file"
  fi

  local ns_tmp staged_ns_tmp untracked_tmp wt_hashes_tmp raw_entries
  ns_tmp=$(mktemp "${TMP_BASE}/fs-ns-XXXXXX")
  staged_ns_tmp=$(mktemp "${TMP_BASE}/fs-sns-XXXXXX")
  untracked_tmp=$(mktemp "${TMP_BASE}/fs-ut-XXXXXX")
  wt_hashes_tmp=$(mktemp "${TMP_BASE}/fs-wh-XXXXXX")
  raw_entries=$(mktemp "${TMP_BASE}/fs-ent-XXXXXX")

  if [ ${#pargs[@]} -gt 0 ]; then
    git_ro "$root" diff --no-ext-diff --no-textconv --find-renames HEAD -- "${pargs[@]}" > "$patch_out"
    git_ro "$root" diff --no-ext-diff --no-textconv --find-renames --name-status HEAD -- "${pargs[@]}" > "$ns_tmp"
    git_ro "$root" diff --no-ext-diff --no-textconv --cached --find-renames -- "${pargs[@]}" > "$staged_patch_out"
    git_ro "$root" diff --no-ext-diff --no-textconv --cached --find-renames --name-status -- "${pargs[@]}" > "$staged_ns_tmp"
    git_ro "$root" ls-files --others --exclude-standard -- "${pargs[@]}" > "$untracked_tmp"
  else
    git_ro "$root" diff --no-ext-diff --no-textconv --find-renames HEAD > "$patch_out"
    git_ro "$root" diff --no-ext-diff --no-textconv --find-renames --name-status HEAD > "$ns_tmp"
    git_ro "$root" diff --no-ext-diff --no-textconv --cached --find-renames > "$staged_patch_out"
    git_ro "$root" diff --no-ext-diff --no-textconv --cached --find-renames --name-status > "$staged_ns_tmp"
    git_ro "$root" ls-files --others --exclude-standard > "$untracked_tmp"
  fi

  : > "$wt_hashes_tmp"
  : > "$raw_entries"

  local status path1 path2 state paths_col hash_col del_col snap_target sz
  while IFS=$'\t' read -r status path1 path2; do
    [ -n "$status" ] || continue
    del_col="none"
    snap_target=""
    case "$status" in
      D*)
        state="deleted"
        paths_col="$path1"
        hash_col="pre:$(git_head_entry_hash "$root" "$path1")"
        del_col="deleted"
        ;;
      R*)
        state="renamed"
        paths_col="$path1 -> $path2"
        hash_col="pre:$(git_head_entry_hash "$root" "$path1"),cur:$(file_hash "$root/$path2")"
        snap_target="$path2"
        ;;
      C*)
        state="copied"
        paths_col="$path1 -> $path2"
        hash_col="$(file_hash "$root/$path2")"
        snap_target="$path2"
        ;;
      A*)
        state="added"
        paths_col="$path1"
        hash_col="$(file_hash "$root/$path1")"
        snap_target="$path1"
        ;;
      M*)
        state="modified"
        paths_col="$path1"
        hash_col="$(file_hash "$root/$path1")"
        snap_target="$path1"
        ;;
      T*)
        state="typechange"
        paths_col="$path1"
        hash_col="$(file_hash "$root/$path1")"
        snap_target="$path1"
        ;;
      *)
        state="$status"
        paths_col="$path1"
        hash_col="$(file_hash "$root/$path1")"
        snap_target="$path1"
        ;;
    esac
    printf '%s | %s | worktree | %s | %s\n' "$state" "$paths_col" "$hash_col" "$del_col" >> "$raw_entries"
    printf '%s\t%s\t%s\n' "$state" "$paths_col" "$hash_col" >> "$wt_hashes_tmp"

    if [ -n "$snapshot_dir" ] && [ -n "$snap_target" ]; then
      case "$snap_target" in
        /*|../*|*/../*|*/..) ;;
        *)
          if [ -f "$root/$snap_target" ] && [ ! -L "$root/$snap_target" ]; then
            sz=$(wc -c < "$root/$snap_target" | tr -d ' ')
            if [ "$sz" -le "$MAX_COPY_BYTES" ]; then
              mkdir -p "$(dirname -- "$snapshot_dir/$snap_target")"
              cp -f "$root/$snap_target" "$snapshot_dir/$snap_target"
            fi
          fi
          ;;
      esac
    fi
  done < "$ns_tmp"

  # Record staged index entries that diverge from the working-tree view (e.g., MM reverted on disk, AD, partial staging).
  while IFS=$'\t' read -r status path1 path2; do
    [ -n "$status" ] || continue
    del_col="none"
    snap_target=""
    case "$status" in
      D*)
        state="deleted"
        paths_col="$path1"
        hash_col="pre:$(git_head_entry_hash "$root" "$path1")"
        del_col="deleted"
        ;;
      R*)
        state="renamed"
        paths_col="$path1 -> $path2"
        hash_col="pre:$(git_head_entry_hash "$root" "$path1"),cur:$(git_index_entry_hash "$root" "$path2")"
        snap_target="$path2"
        ;;
      C*)
        state="copied"
        paths_col="$path1 -> $path2"
        hash_col="$(git_index_entry_hash "$root" "$path2")"
        snap_target="$path2"
        ;;
      A*)
        state="added"
        paths_col="$path1"
        hash_col="$(git_index_entry_hash "$root" "$path1")"
        snap_target="$path1"
        ;;
      M*)
        state="modified"
        paths_col="$path1"
        hash_col="$(git_index_entry_hash "$root" "$path1")"
        snap_target="$path1"
        ;;
      T*)
        state="typechange"
        paths_col="$path1"
        hash_col="$(git_index_entry_hash "$root" "$path1")"
        snap_target="$path1"
        ;;
      *)
        state="$status"
        paths_col="$path1"
        hash_col="$(git_index_entry_hash "$root" "$path1")"
        snap_target="$path1"
        ;;
    esac
    if grep -Fxq -- "$(printf '%s\t%s\t%s' "$state" "$paths_col" "$hash_col")" "$wt_hashes_tmp"; then
      continue
    fi
    printf '%s | %s | staged | %s | %s\n' "$state" "$paths_col" "$hash_col" "$del_col" >> "$raw_entries"
    if [ -n "$staged_snapshot_dir" ] && [ -n "$snap_target" ]; then
      snapshot_index_blob "$root" "$snap_target" "$staged_snapshot_dir"
    fi
  done < "$staged_ns_tmp"

  local ut
  while IFS= read -r ut; do
    [ -n "$ut" ] || continue
    hash_col="$(file_hash "$root/$ut")"
    printf 'untracked | %s | untracked | %s | none\n' "$ut" "$hash_col" >> "$raw_entries"
    if [ -n "$snapshot_dir" ]; then
      case "$ut" in
        /*|../*|*/../*|*/..) ;;
        *)
          if [ -f "$root/$ut" ] && [ ! -L "$root/$ut" ]; then
            sz=$(wc -c < "$root/$ut" | tr -d ' ')
            if [ "$sz" -le "$MAX_COPY_BYTES" ]; then
              mkdir -p "$(dirname -- "$snapshot_dir/$ut")"
              cp -f "$root/$ut" "$snapshot_dir/$ut"
            fi
          fi
          ;;
      esac
    fi
  done < "$untracked_tmp"

  LC_ALL=C sort "$raw_entries" > "$entries_out"
  rm -f "$ns_tmp" "$staged_ns_tmp" "$untracked_tmp" "$wt_hashes_tmp" "$raw_entries"
}

cmd_freeze() {
  local opt_range="" opt_rev="" opt_pr="" opt_base="" opt_pending=0 opt_repo="." opt_out=""
  local -a path_filters=()

  while [ $# -gt 0 ]; do
    case $1 in
      --range)        [ $# -ge 2 ] || die "--range needs a value"; opt_range=$2; shift ;;
      --rev)          [ $# -ge 2 ] || die "--rev needs a value"; opt_rev=$2; shift ;;
      --pr)           [ $# -ge 2 ] || die "--pr needs a value"; opt_pr=$2; shift ;;
      --base)         [ $# -ge 2 ] || die "--base needs a value"; opt_base=$2; shift ;;
      --pending-only) opt_pending=1 ;;
      --repo)         [ $# -ge 2 ] || die "--repo needs a directory"; opt_repo=$2; shift ;;
      --out)          [ $# -ge 2 ] || die "--out needs a directory"; opt_out=$2; shift ;;
      -h|--help)      usage; exit 0 ;;
      --)             shift; while [ $# -gt 0 ]; do path_filters+=("$1"); shift; done; break ;;
      -*)             die "unknown option: $1 (see --help)" ;;
      *)              path_filters+=("$1") ;;
    esac
    shift
  done

  # Ensure explicit modes are not mixed.
  local mode_count=0
  if [ -n "$opt_range" ]; then mode_count=$((mode_count + 1)); fi
  if [ -n "$opt_rev" ]; then mode_count=$((mode_count + 1)); fi
  if [ -n "$opt_pr" ]; then mode_count=$((mode_count + 1)); fi
  if [ -n "$opt_base" ]; then mode_count=$((mode_count + 1)); fi
  if [ "$opt_pending" -eq 1 ]; then mode_count=$((mode_count + 1)); fi
  [ "$mode_count" -le 1 ] || die "cannot combine --range, --rev, --pr, --base, and --pending-only"

  [ -d "$opt_repo" ] || die "not a directory: $opt_repo"
  local root
  root=$(git -C "$opt_repo" rev-parse --show-toplevel 2>/dev/null) \
    || incomplete "not a git repository: $opt_repo"

  local mode="" base_sha="" base_source="" head_sha="" worktree_included="no"
  local pr_number="none" pr_base_ref="none" pr_base_sha="none" pr_head_sha="none"

  resolve_pr() {
    local pr_arg=$1
    command -v gh >/dev/null 2>&1 || return 1
    local pr_line
    if [ -n "$pr_arg" ]; then
      pr_line=$(cd "$root" && gh pr view "$pr_arg" --json number,state,baseRefName,baseRefOid,headRefOid \
        --jq '[.number, .state, .baseRefName, .baseRefOid, .headRefOid] | @tsv' 2>/dev/null) || return 1
    else
      pr_line=$(cd "$root" && gh pr view --json number,state,baseRefName,baseRefOid,headRefOid \
        --jq 'select(.state == "OPEN") | [.number, .state, .baseRefName, .baseRefOid, .headRefOid] | @tsv' 2>/dev/null) || return 1
    fi
    [ -n "$pr_line" ] || return 1
    local p_state=""
    IFS=$'\t' read -r pr_number p_state pr_base_ref pr_base_sha pr_head_sha <<< "$pr_line"
    [ -n "$pr_base_sha" ] && [ -n "$pr_head_sha" ] || return 1
    return 0
  }

  if [ -n "$opt_range" ]; then
    mode="range"
    base_source="explicit"
    worktree_included="no"
    local left="" right="" left_sha="" right_sha=""
    case "$opt_range" in
      *...*)
        left=${opt_range%%...*}
        right=${opt_range#*...}
        [ -n "$left" ] || left="HEAD"
        [ -n "$right" ] || right="HEAD"
        left_sha=$(git -C "$root" rev-parse --verify "${left}^{commit}" 2>/dev/null) \
          || incomplete "cannot resolve range start commit: $left"
        right_sha=$(git -C "$root" rev-parse --verify "${right}^{commit}" 2>/dev/null) \
          || incomplete "cannot resolve range end commit: $right"
        base_sha=$(resolve_single_merge_base "$root" "$left_sha" "$right_sha") \
          || incomplete "merge base for range $opt_range is absent or ambiguous"
        head_sha="$right_sha"
        ;;
      *..*)
        left=${opt_range%%..*}
        right=${opt_range#*..}
        [ -n "$left" ] || left="HEAD"
        [ -n "$right" ] || right="HEAD"
        base_sha=$(git -C "$root" rev-parse --verify "${left}^{commit}" 2>/dev/null) \
          || incomplete "cannot resolve range start commit: $left"
        head_sha=$(git -C "$root" rev-parse --verify "${right}^{commit}" 2>/dev/null) \
          || incomplete "cannot resolve range end commit: $right"
        ;;
      *)
        die "--range must contain '..' or '...': $opt_range"
        ;;
    esac
  elif [ -n "$opt_rev" ]; then
    mode="revision"
    base_source="explicit"
    worktree_included="no"
    head_sha=$(git -C "$root" rev-parse --verify "${opt_rev}^{commit}" 2>/dev/null) \
      || incomplete "cannot resolve revision: $opt_rev"
    local parents pcount
    parents=$(git -C "$root" rev-list --parents -n 1 "$head_sha")
    pcount=$(printf '%s' "$parents" | awk '{print NF - 1}')
    if [ "$pcount" -eq 0 ]; then
      base_sha="$EMPTY_TREE"
    elif [ "$pcount" -eq 1 ]; then
      base_sha=$(printf '%s' "$parents" | awk '{print $2}')
    else
      incomplete "revision $opt_rev is a merge commit with $pcount parents; specify an explicit --range"
    fi
  elif [ -n "$opt_pr" ]; then
    mode="pr"
    base_source="explicit"
    worktree_included="no"
    resolve_pr "$opt_pr" || incomplete "could not query PR $opt_pr via gh"
    git -C "$root" cat-file -e "${pr_base_sha}^{commit}" 2>/dev/null \
      || incomplete "PR base commit $pr_base_sha is not available locally (fetch first)"
    git -C "$root" cat-file -e "${pr_head_sha}^{commit}" 2>/dev/null \
      || incomplete "PR head commit $pr_head_sha is not available locally (fetch first)"
    base_sha=$(resolve_single_merge_base "$root" "$pr_base_sha" "$pr_head_sha") \
      || incomplete "merge base between PR base $pr_base_sha and head $pr_head_sha is absent or ambiguous"
    head_sha="$pr_head_sha"
  elif [ -n "$opt_base" ]; then
    mode="local"
    base_source="explicit"
    worktree_included="yes"
    base_sha=$(git -C "$root" rev-parse --verify "${opt_base}^{commit}" 2>/dev/null) \
      || incomplete "cannot resolve explicit base commit: $opt_base"
    head_sha=$(git -C "$root" rev-parse --verify HEAD^{commit} 2>/dev/null) \
      || incomplete "cannot resolve HEAD commit"
  elif [ "$opt_pending" -eq 1 ]; then
    mode="local"
    base_source="explicit-pending-only"
    worktree_included="yes"
    head_sha=$(git -C "$root" rev-parse --verify HEAD^{commit} 2>/dev/null) \
      || incomplete "cannot resolve HEAD commit for pending-only review"
    base_sha="$head_sha"
  else
    # Auto mode: open PR for current branch first, otherwise local upstream merge-base.
    if resolve_pr ""; then
      mode="pr"
      base_source="upstream-merge-base"
      worktree_included="no"
      git -C "$root" cat-file -e "${pr_base_sha}^{commit}" 2>/dev/null \
        || incomplete "open PR #$pr_number base commit $pr_base_sha is not available locally (fetch first)"
      git -C "$root" cat-file -e "${pr_head_sha}^{commit}" 2>/dev/null \
        || incomplete "open PR #$pr_number head commit $pr_head_sha is not available locally (fetch first)"
      base_sha=$(resolve_single_merge_base "$root" "$pr_base_sha" "$pr_head_sha") \
        || incomplete "merge base for open PR #$pr_number is absent or ambiguous"
      head_sha="$pr_head_sha"
    else
      mode="local"
      base_source="upstream-merge-base"
      worktree_included="yes"
      head_sha=$(git -C "$root" rev-parse --verify HEAD^{commit} 2>/dev/null) \
        || incomplete "cannot resolve HEAD commit"
      local upstream_ref upstream_oid
      upstream_ref=$(git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) \
        || incomplete "current branch has no upstream tracking ref (pass --base <ref> or --pending-only)"
      upstream_oid=$(git -C "$root" rev-parse --verify "${upstream_ref}^{commit}" 2>/dev/null) \
        || incomplete "cannot resolve upstream tracking ref $upstream_ref to a commit"
      base_sha=$(resolve_single_merge_base "$root" "$head_sha" "$upstream_oid") \
        || incomplete "merge base between HEAD and $upstream_ref ($upstream_oid) is absent or ambiguous"
    fi
  fi

  local created_tmp=0 out_dir=""
  if [ -n "$opt_out" ]; then
    out_dir=$(resolve_path_no_create "$opt_out")
    case "$out_dir" in
      "$root"|"$root"/*) die "output dir must be outside the repository: $out_dir" ;;
    esac
    mkdir -p "$out_dir"
    out_dir=$(cd "$out_dir" && pwd -P)
  else
    out_dir=$(mktemp -d "${TMP_BASE}/security-scope-XXXXXX")
    created_tmp=1
  fi

  case "$out_dir" in
    "$root"|"$root"/*)
      if [ "$created_tmp" -eq 1 ]; then rm -rf "$out_dir"; fi
      die "output dir must be outside the repository: $out_dir"
      ;;
  esac

  : > "$out_dir/path-filter.txt"
  local path_filter_label="none"
  if [ ${#path_filters[@]} -gt 0 ]; then
    local pf
    for pf in "${path_filters[@]}"; do
      printf '%s\n' "$pf"
    done | LC_ALL=C sort -u > "$out_dir/path-filter.txt"
    path_filter_label=$(paste -sd ',' "$out_dir/path-filter.txt" | sed 's/,/, /g')
  fi

  # Committed changes (when base != head).
  : > "$out_dir/committed-changes.txt"
  if [ "$base_source" != "explicit-pending-only" ] && [ "$base_sha" != "$head_sha" ]; then
    if [ ${#path_filters[@]} -gt 0 ]; then
      git_ro "$root" diff --no-ext-diff --no-textconv --find-renames --name-status "$base_sha" "$head_sha" -- "${path_filters[@]}" \
        | LC_ALL=C sort > "$out_dir/committed-changes.txt"
    else
      git_ro "$root" diff --no-ext-diff --no-textconv --find-renames --name-status "$base_sha" "$head_sha" \
        | LC_ALL=C sort > "$out_dir/committed-changes.txt"
    fi
  fi

  # Worktree & staged snapshot (only in local mode).
  : > "$out_dir/worktree.patch"
  : > "$out_dir/staged.patch"
  : > "$out_dir/worktree-entries.tsv"
  rm -rf "$out_dir/worktree-files" "$out_dir/staged-files"
  local wt_patch_sha="none" staged_patch_sha="none" wt_snapshot_sha="none"
  if [ "$worktree_included" = "yes" ]; then
    mkdir -p "$out_dir/worktree-files" "$out_dir/staged-files"
    capture_worktree "$root" \
      "$out_dir/worktree.patch" \
      "$out_dir/staged.patch" \
      "$out_dir/worktree-entries.tsv" \
      "$out_dir/path-filter.txt" \
      "$out_dir/worktree-files" \
      "$out_dir/staged-files"
    wt_patch_sha=$(sha256_file "$out_dir/worktree.patch")
    staged_patch_sha=$(sha256_file "$out_dir/staged.patch")
    wt_snapshot_sha=$(cat "$out_dir/worktree.patch" "$out_dir/staged.patch" "$out_dir/worktree-entries.tsv" | sha256_stdin)
  fi

  # Combined ordered changed paths and states.
  : > "$out_dir/changed-paths.txt"
  {
    if [ -s "$out_dir/committed-changes.txt" ]; then
      awk -F'\t' '{
        if (NF >= 3) printf "committed:%s | %s -> %s\n", $1, $2, $3
        else if (NF == 2) printf "committed:%s | %s\n", $1, $2
      }' "$out_dir/committed-changes.txt"
    fi
    if [ -s "$out_dir/worktree-entries.tsv" ]; then
      awk -F' \\| ' '{ printf "%s:%s | %s\n", $3, $1, $2 }' "$out_dir/worktree-entries.tsv"
    fi
  } | LC_ALL=C sort -u > "$out_dir/changed-paths.txt"

  if [ ! -s "$out_dir/changed-paths.txt" ]; then
    if [ "$created_tmp" -eq 1 ]; then rm -rf "$out_dir"; fi
    echo "No reviewable changes found in the resolved scope."
    exit 4
  fi

  # Deterministic SCOPE_ID from canonical inputs only.
  local scope_id
  scope_id=$({
    printf 'REPO=%s\n' "$root"
    printf 'MODE=%s\n' "$mode"
    printf 'PATH_FILTER=%s\n' "$path_filter_label"
    printf 'BASE_SHA=%s\n' "$base_sha"
    printf 'BASE_SOURCE=%s\n' "$base_source"
    printf 'HEAD_SHA=%s\n' "$head_sha"
    printf 'WORKTREE_INCLUDED=%s\n' "$worktree_included"
    printf 'WORKTREE_SNAPSHOT_SHA256=%s\n' "$wt_snapshot_sha"
    cat "$out_dir/changed-paths.txt"
    cat "$out_dir/worktree-entries.tsv"
  } | sha256_stdin)

  {
    printf 'REPO_ROOT=%q\n' "$root"
    printf 'SCOPE_ID=%q\n' "$scope_id"
    printf 'MODE=%q\n' "$mode"
    printf 'BASE_SHA=%q\n' "$base_sha"
    printf 'HEAD_SHA=%q\n' "$head_sha"
    printf 'WORKTREE_INCLUDED=%q\n' "$worktree_included"
    printf 'WORKTREE_PATCH_SHA256=%q\n' "$wt_patch_sha"
    printf 'STAGED_PATCH_SHA256=%q\n' "$staged_patch_sha"
    printf 'WORKTREE_SNAPSHOT_SHA256=%q\n' "$wt_snapshot_sha"
  } > "$out_dir/meta.env"

  {
    printf 'SCOPE_ID: %s\n' "$scope_id"
    printf 'MODE: %s\n' "$mode"
    printf 'PATH_FILTER: %s\n' "$path_filter_label"
    printf 'REPOSITORY_ROOT: %s\n' "$root"
    printf 'BASE_SHA: %s\n' "$base_sha"
    printf 'BASE_SOURCE: %s\n' "$base_source"
    printf 'HEAD_SHA: %s\n' "$head_sha"
    printf 'WORKTREE_INCLUDED: %s\n' "$worktree_included"
    printf 'WORKTREE_SNAPSHOT_SHA256: %s\n' "$wt_snapshot_sha"
    printf 'WORKTREE_ENTRIES:\n'
    if [ -s "$out_dir/worktree-entries.tsv" ]; then
      sed 's/^/  /' "$out_dir/worktree-entries.tsv"
    else
      echo "  none"
    fi
    printf 'CHANGED_PATHS_AND_STATES:\n'
    sed 's/^/  /' "$out_dir/changed-paths.txt"
    printf 'PR_NUMBER: %s\n' "$pr_number"
    printf 'PR_BASE_REF: %s\n' "$pr_base_ref"
    printf 'PR_BASE_SHA: %s\n' "$pr_base_sha"
    printf 'PR_HEAD_SHA: %s\n' "$pr_head_sha"
  } > "$out_dir/manifest.txt"

  printf 'SCOPE_DIR: %s\n' "$out_dir"
  cat "$out_dir/manifest.txt"
}

cmd_verify() {
  [ $# -eq 1 ] || die "verify requires <scope-dir>"
  local scope_dir=$1
  [ -d "$scope_dir" ] || die "scope directory not found: $scope_dir"
  [ -f "$scope_dir/meta.env" ] || die "missing scope metadata in: $scope_dir"

  local REPO_ROOT="" SCOPE_ID="" MODE="" BASE_SHA="" HEAD_SHA=""
  local WORKTREE_INCLUDED="" WORKTREE_PATCH_SHA256="" STAGED_PATCH_SHA256="" WORKTREE_SNAPSHOT_SHA256=""
  # shellcheck disable=SC1091
  . "$scope_dir/meta.env"

  if [ "$WORKTREE_INCLUDED" != "yes" ]; then
    git -C "$REPO_ROOT" cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null \
      || { echo "VERIFY: mismatch (HEAD_SHA $HEAD_SHA missing)"; exit 1; }
    printf 'VERIFY: ok (commit-only scope %s)\n' "$SCOPE_ID"
    exit 0
  fi

  local cur_head
  cur_head=$(git -C "$REPO_ROOT" rev-parse --verify HEAD^{commit} 2>/dev/null || echo "UNRESOLVABLE")
  if [ "$cur_head" != "$HEAD_SHA" ]; then
    printf 'VERIFY: mismatch (HEAD moved: expected %s, got %s)\n' "$HEAD_SHA" "$cur_head"
    exit 1
  fi

  local tmp_dir cur_patch_sha cur_staged_sha cur_snap_sha
  tmp_dir=$(mktemp -d "${TMP_BASE}/security-verify-XXXXXX")
  trap 'rm -rf "$tmp_dir"' EXIT

  capture_worktree "$REPO_ROOT" \
    "$tmp_dir/worktree.patch" \
    "$tmp_dir/staged.patch" \
    "$tmp_dir/worktree-entries.tsv" \
    "$scope_dir/path-filter.txt" \
    "" \
    ""

  cur_patch_sha=$(sha256_file "$tmp_dir/worktree.patch")
  cur_staged_sha=$(sha256_file "$tmp_dir/staged.patch")
  cur_snap_sha=$(cat "$tmp_dir/worktree.patch" "$tmp_dir/staged.patch" "$tmp_dir/worktree-entries.tsv" | sha256_stdin)

  if [ "$cur_patch_sha" = "$WORKTREE_PATCH_SHA256" ] \
    && [ "$cur_staged_sha" = "$STAGED_PATCH_SHA256" ] \
    && [ "$cur_snap_sha" = "$WORKTREE_SNAPSHOT_SHA256" ]; then
    printf 'VERIFY: ok (%s)\n' "$SCOPE_ID"
    exit 0
  fi

  printf 'VERIFY: mismatch (%s)\n' "$SCOPE_ID"
  printf 'EXPECTED_SNAPSHOT_SHA256: %s\n' "$WORKTREE_SNAPSHOT_SHA256"
  printf 'ACTUAL_SNAPSHOT_SHA256:   %s\n' "$cur_snap_sha"
  diff -u "$scope_dir/worktree-entries.tsv" "$tmp_dir/worktree-entries.tsv" || true
  if [ "$cur_staged_sha" != "$STAGED_PATCH_SHA256" ]; then
    echo "STAGED_INDEX_CHANGED: yes"
  fi
  exit 1
}

[ $# -ge 1 ] || { usage; exit 2; }
case $1 in
  freeze) shift; cmd_freeze "$@" ;;
  verify) shift; cmd_verify "$@" ;;
  -h|--help) usage; exit 0 ;;
  *) die "unknown subcommand: $1 (use freeze or verify)" ;;
esac
