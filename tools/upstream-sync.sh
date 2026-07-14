#!/usr/bin/env bash
#
# upstream-sync.sh — list the upstream steam-vent commits that have landed since
# this fork was last reconciled, so a manual sync stops being archaeology.
#
# steam-wire is a hard fork (it re-architected the proto layer from
# rust-protobuf to prost), so upstream can no longer be merged or rebased in.
# Instead we cherry-pick/port individual runtime changes by hand. This script
# just answers "what is there to look at?" reproducibly.
#
# Usage:
#   tools/upstream-sync.sh              # commits since `reconciled_upto`
#   tools/upstream-sync.sh --from-base  # commits since the original fork base
#   tools/upstream-sync.sh --stat       # same, but with per-commit file stats
#
# It clones (or reuses) upstream into target/upstream-steam-vent and prints the
# pending commit list. It never modifies your tree.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

base_file="$repo_root/.upstream-base"
[ -f "$base_file" ] || { echo "missing $base_file" >&2; exit 1; }

get() { grep -E "^$1=" "$base_file" | head -1 | cut -d= -f2-; }

upstream_url="$(get upstream)"
fork_base="$(get fork_base)"
reconciled_upto="$(get reconciled_upto)"

from="$reconciled_upto"
show_stat=0
for arg in "$@"; do
  case "$arg" in
    --from-base) from="$fork_base" ;;
    --stat)      show_stat=1 ;;
    *) echo "unknown arg: $arg" >&2; exit 2 ;;
  esac
done

mirror="$repo_root/target/upstream-steam-vent"
if [ -d "$mirror/.git" ]; then
  git -C "$mirror" fetch --quiet origin
else
  mkdir -p "$(dirname "$mirror")"
  git clone --quiet "$upstream_url" "$mirror"
fi

head_commit="$(git -C "$mirror" rev-parse origin/HEAD 2>/dev/null || git -C "$mirror" rev-parse HEAD)"

echo "upstream:        $upstream_url"
echo "fork base:       $fork_base"
echo "reconciled upto: $reconciled_upto"
echo "upstream HEAD:    $head_commit"
echo

count="$(git -C "$mirror" rev-list --count "$from..$head_commit")"
if [ "$count" -eq 0 ]; then
  echo "Up to date — no upstream commits since $from."
  exit 0
fi

echo "$count upstream commit(s) pending review (oldest first):"
echo
if [ "$show_stat" -eq 1 ]; then
  git -C "$mirror" log --reverse --stat "$from..$head_commit"
else
  git -C "$mirror" log --reverse --format='  %h  %ci  %s' "$from..$head_commit"
fi
echo
echo "Review each against docs/UPSTREAM.md, port the runtime-level ones, then"
echo "bump 'reconciled_upto' in .upstream-base to $head_commit."
