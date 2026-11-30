#!/bin/bash
# Builds a fake home with known agent residue in a new temp folder and prints
# the expected per-tool sizes (KiB, from `du -sk` on the same folders).
# Usage: Tests/Fixtures/make_fake_home.sh [--check]
#   --check  also runs `swift run agentsweep scan --home <fake> --json --no-save`
#            and compares each tool's size with the expected one (within 1%).
# Never touches the real home: everything is created under mktemp -d.
set -euo pipefail

H="$(mktemp -d "${TMPDIR:-/tmp}/agentsweep-fixture.XXXXXX")"
H="$(cd "$H" && pwd -P)"

blob() { # path kib
  mkdir -p "$(dirname "$1")"
  head -c $(( $2 * 1024 )) /dev/urandom > "$1"
}

# Claude Code
blob "$H/.claude/projects/-work-app/session-1.jsonl" 300
blob "$H/.claude/projects/-work-site/session-2.jsonl" 200
blob "$H/.claude/shell-snapshots/snapshot-zsh-1.sh" 8
touch -t 202501010000 "$H/.claude/shell-snapshots/snapshot-zsh-1.sh"
# Codex
blob "$H/.codex/sessions/2026/11/30/rollout-1.jsonl" 512
blob "$H/.codex/log/codex-tui.log" 1024
# Xcode DerivedData with a hard link (counted once)
blob "$H/Library/Developer/Xcode/DerivedData/App-abc/Build/main.o" 2048
ln "$H/Library/Developer/Xcode/DerivedData/App-abc/Build/main.o" "$H/Library/Developer/Xcode/DerivedData/App-abc/Build/main-link.o"
# Homebrew and npm caches
blob "$H/Library/Caches/Homebrew/downloads/pkg.tar.gz" 1536
blob "$H/.npm/_cacache/content-v2/sha512/ab/cd" 1024
# A watched log (fast-growth check only, not a tool)
blob "$H/Library/Logs/spoofdpi/spoofdpi.log" 64
# A symlink must not be followed
mkdir -p "$H/.claude/projects/-work-app"
ln -s /usr "$H/.claude/projects/-work-app/link-to-usr"

# Git repo with a linked worktree whose branch was deleted -> its node_modules is stale
R="$H/code/app/.git"
mkdir -p "$R/refs/heads" "$R/worktrees/feature"
echo "ref: refs/heads/main" > "$R/HEAD"
echo "0000000000000000000000000000000000000000" > "$R/refs/heads/main"
W="$H/orca/workspaces/app/feature"
mkdir -p "$W"
echo "gitdir: $R/worktrees/feature" > "$W/.git"
echo "ref: refs/heads/feature" > "$R/worktrees/feature/HEAD"
echo "../.." > "$R/worktrees/feature/commondir"
echo "$W/.git" > "$R/worktrees/feature/gitdir"
blob "$W/node_modules/left-pad/index.js" 1024
blob "$W/src/app.js" 4

du_k() { (cd "$H" && du -sk "$@" | awk '{s+=$1} END {print s+0}'); }
# du -sk dedupes hard links only within one call; one call per tool.
expected() {
  echo "Claude Code	$(du_k .claude/projects .claude/shell-snapshots)"
  echo "Codex	$(du_k .codex/sessions .codex/log)"
  echo "Xcode	$(du_k Library/Developer/Xcode/DerivedData)"
  echo "Homebrew	$(du_k Library/Caches/Homebrew)"
  echo "npm	$(du_k .npm/_cacache)"
  echo "Orca	$(du_k orca/workspaces)"
  echo "Stale worktrees	$(du_k orca/workspaces/app/feature/node_modules)"
}

echo "HOME=$H"
expected | while IFS=$'\t' read -r tool kib; do echo "EXPECTED	$tool	$kib KiB"; done

if [[ "${1:-}" == "--check" ]]; then
  cd "$(dirname "$0")/../.."
  json="$(swift run -q agentsweep scan --home "$H" --json --no-save)"
  fail=0
  while IFS=$'\t' read -r tool kib; do
    got=$(printf '%s' "$json" | /usr/bin/python3 -c 'import json,sys
d=json.load(sys.stdin); t=sys.argv[1]
print(next((x["bytes"]//1024 for x in d["scan"]["tools"] if x["tool"]==t), -1))' "$tool")
    ok=$(/usr/bin/python3 -c "e=$kib; g=$got; print('ok' if e>0 and abs(g-e)<=e*0.01 else 'FAIL')")
    echo "CHECK	$tool	expected $kib KiB	got $got KiB	$ok"
    [[ "$ok" == ok ]] || fail=1
  done < <(expected)
  exit $fail
fi
