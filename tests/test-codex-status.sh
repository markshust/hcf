#!/usr/bin/env bash
# hooks/codex-status.sh: the worker list behind the Codex workers pane.

STMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hcf-status.XXXXXX")" && pwd -P)"
SSTATUS="$REPO_ROOT/hooks/codex-status.sh"
SPROJ="$STMP/my project"; SPLAN="$SPROJ/.claude/plans/demo"
mkdir -p "$SPLAN"
status() { out="$(CLAUDE_PROJECT_DIR="$SPROJ" "$SSTATUS" 2>&1)"; code=$?; }
tab="$(printf '\t')"

status
assert_exit "status exits 0 with no Codex runs" 0 "$code"
assert_empty "status prints nothing with no Codex runs" "$out"

printf '# Plan\n\n## Status\nin_progress\n' > "$SPLAN/_plan.md"
printf '**Status**: in_progress\n- [x] `a`\n- [ ] `b`\n- [ ] `c`\n' > "$SPLAN/001-first.md"
printf '**Status**: pending\n- [ ] `d`\n' > "$SPLAN/002-second.md"
printf 'a review\n' > "$SPLAN/_devils_advocate.md"
status
assert_empty "a plan run by Claude workers is not listed" "$out"

mkdir -p "$SPLAN/.codex-runs"
for n in 1 2 10; do : > "$SPLAN/.codex-runs/001-first.$n.jsonl"; : > "$SPLAN/.codex-runs/001-first.$n.prompt"; done
sleep 60 & spid=$!
echo "$spid" > "$SPLAN/.codex-runs/001-first.pid"
status
first="$(printf '%s\n' "$out" | sed -n 1p)"
assert_eq "it lists a live worker as running, with its progress" \
  "running${tab}demo${tab}001-first${tab}1${tab}3" "$(printf '%s' "$first" | cut -f1-5)"
assert_eq "it names the latest attempt's log" "$SPLAN/.codex-runs/001-first.10.jsonl" "$(printf '%s' "$first" | cut -f8)"
assert_eq "it gives start and end times in seconds" "ok" \
  "$(printf '%s' "$first" | cut -f6,7 | grep -qE "^[0-9]{10}${tab}[0-9]{10}\$" && echo ok)"
assert_eq "it lists a task that has not started" "pending${tab}demo${tab}002-second${tab}0${tab}1${tab}0${tab}0${tab}" \
  "$(printf '%s\n' "$out" | sed -n 2p)"
assert_eq "it lists only tasks" "2" "$(printf '%s\n' "$out" | grep -c .)"

kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
status
assert_eq "an in_progress task with no live worker is stopped" "stopped" "$(printf '%s\n' "$out" | sed -n 1p | cut -f1)"

printf 'TASK_COMPLETE' > "$SPLAN/.codex-runs/001-first.10.result"
status
assert_eq "a worker that reported a result is finished, not stopped" "finished" "$(printf '%s\n' "$out" | sed -n 1p | cut -f1)"

sed 's/in_progress/completed/' "$SPLAN/001-first.md" > "$STMP/t" && cp "$STMP/t" "$SPLAN/001-first.md"
status
assert_eq "it passes on a finished task's status" "completed" "$(printf '%s\n' "$out" | sed -n 1p | cut -f1)"

printf '# Plan\n\n## Status\ncompleted\n' > "$SPLAN/_plan.md"
status
assert_empty "a finished plan is no longer listed" "$out"
rm -rf "$STMP"
