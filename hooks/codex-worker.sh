#!/usr/bin/env bash
# HCF Codex worker — runs one plan task with `codex exec`.
#
#   codex-worker.sh <task-file>
#
# The prompt is built here, from files, so nothing is lost or misquoted on the
# way through the orchestrator: the tdd-worker rules (a project's own
# .claude/agents/tdd-worker.md wins over the plugin's), testing.md,
# code-standards.md and the task.
#
# Each attempt leaves <task>.<n>.prompt, .jsonl, .result and .stderr in
# .codex-runs/ beside the task file. codex-log.sh reads the .jsonl.
#
# Exit codes:
#   0  TASK_COMPLETE
#   1  TASK_FAILED, or Codex finished without a recognised status
#   2  Codex could not do the work: setup, login, model or usage limit
#   3  a worker for this task is already running

die() { printf 'codex-worker: error: %s\n' "$1" >&2; exit "${2:-2}"; }

_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ $# -eq 1 ] || die "usage: codex-worker.sh <task-file>"
[ -f "$1" ] || die "no such task file: $1"
plan_dir="$(cd "$(dirname "$1")" && pwd)"
task_file="$plan_dir/$(basename "$1")"
task="$(basename "$1" .md)"

project="$("$_dir/resolve-project-dir.sh")" || exit 2
settings="$("$_dir/resolve-worker.sh")" || exit 2
while IFS='=' read -r key value; do
  case "$key" in
    model) model="$value" ;;
    effort) effort="$value" ;;
    sandbox) sandbox="$value" ;;
  esac
done <<SETTINGS
$settings
SETTINGS
[ "$sandbox" = unset ] && sandbox=workspace-write

testing="$project/.claude/testing.md"
standards="$project/.claude/code-standards.md"
rules="$project/.claude/agents/tdd-worker.md"
[ -f "$rules" ] || rules="$_dir/../agents/tdd-worker.md"
for f in "$testing" "$standards" "$rules"; do
  [ -f "$f" ] || die "missing $f"
done

runs="$plan_dir/.codex-runs"
mkdir -p "$runs" || die "cannot create $runs"

# A worker can outlive the session that started it, and a resumed run would
# then launch a second one on the same task.
pid_file="$runs/$task.pid"
if [ -f "$pid_file" ] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
  die "a worker for $task is already running (pid $(cat "$pid_file"))" 3
fi
rm -f "$pid_file"
(set -C; echo $$ > "$pid_file") 2>/dev/null || die "a worker for $task is already running" 3
trap 'rm -f "$pid_file"' EXIT

attempt=1
while [ -e "$runs/$task.$attempt.jsonl" ]; do attempt=$((attempt + 1)); done
run="$runs/$task.$attempt"

{
  LC_ALL=C awk 'NR == 1 && /^---/ { skip = 1; next } skip && /^---/ { skip = 0; next } !skip' "$rules"
  printf '\n## Task File Path\n%s\n' "$task_file"
  printf '\n## Project Testing Configuration\n'; cat "$testing"
  printf '\n## Code Standards\n'; cat "$standards"
  # Last of the rules, because testing.md often says "commit when task complete".
  printf '\n## Git\nNever commit, stage, stash, switch branches or change git history, even if the\n'
  printf 'configuration above says to commit. Other workers share this working tree, and\n'
  printf 'the orchestrator commits once everything passes.\n'
  printf '\n## Your Task\n'; cat "$task_file"
} > "$run.prompt" || die "cannot write $run.prompt"

# In the background with wait, so a TERM reaches the trap and stops Codex too.
codex exec --json -C "$project" --add-dir "$plan_dir" -s "$sandbox" -m "$model" \
  -c "model_reasoning_effort=\"$effort\"" -c 'approval_policy="never"' \
  -o "$run.result" - < "$run.prompt" > "$run.jsonl" 2> "$run.stderr" &
child=$!
trap 'kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; exit 2' INT TERM HUP
wait "$child"

session="$(sed -n 's/.*"type":"thread.started".*"thread_id":"\([^"]*\)".*/\1/p' "$run.jsonl" | head -1)"
printf 'session: %s\nlog: %s\n' "${session:-none}" "$run.jsonl"

# Judged by structure, not error text: a turn that never completed is Codex's
# failure (login, model, limit, network), not the task's.
if ! grep -q '^{"type":"turn.completed"' "$run.jsonl"; then
  reason="$(grep -E '^\{"type":"(turn.failed|error)"' "$run.jsonl" | tail -1)"
  [ -n "$reason" ] || reason="$(tail -3 "$run.stderr")"
  printf 'status: CODEX_ERROR: %s\n' "${reason:-Codex stopped without finishing}"
  exit 2
fi

failed="$(grep -E '^[[:space:]]*TASK_FAILED' "$run.result" 2>/dev/null | head -1)"
if [ -n "$failed" ]; then
  printf 'status: %s\n' "$failed"
  exit 1
fi
if grep -qE '^[[:space:]]*TASK_COMPLETE[[:space:]]*$' "$run.result" 2>/dev/null; then
  printf 'status: TASK_COMPLETE\n'
  exit 0
fi
printf 'status: TASK_FAILED: the worker finished without reporting a status\n'
exit 1
