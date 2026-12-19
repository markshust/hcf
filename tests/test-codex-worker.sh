#!/usr/bin/env bash
# The Codex worker runner (hooks/codex-worker.sh) and log viewer
# (hooks/codex-log.sh), against a fake codex on PATH. Nothing here calls Codex.

CTMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hcf-codex.XXXXXX")" && pwd -P)"
CWORKER="$REPO_ROOT/hooks/codex-worker.sh"
CLOG="$REPO_ROOT/hooks/codex-log.sh"
CPROJ="$CTMP/my project"
CPLAN="$CPROJ/.claude/plans/demo"
CTASK="$CPLAN/001-first.md"
CRUNS="$CPLAN/.codex-runs"
CBIN="$CTMP/bin"
mkdir -p "$CPLAN" "$CBIN"
printf 'TESTING-RULES\n' > "$CPROJ/.claude/testing.md"
printf 'CODE-RULES\n' > "$CPROJ/.claude/code-standards.md"
printf '# Task 001\n- [ ] `it costs $5 "quoted"`\n' > "$CTASK"
printf '{"workerEngine":"codex","workerModel":"gpt-6-luna","workerEffort":"high"}' > "$CPROJ/.claude/hcf.json"

cat > "$CBIN/codex" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_DIR/args"
cat > "$FAKE_DIR/stdin"
result=""
while [ $# -gt 0 ]; do
  [ "$1" = "-o" ] && result="$2"
  shift
done
echo '{"type":"thread.started","thread_id":"sess-123"}'
if [ "$FAKE_MODE" = slow ]; then
  echo $$ > "$FAKE_DIR/pid"
  exec sleep 30
fi
if [ "$FAKE_MODE" = infra ]; then
  echo '{"type":"turn.failed","error":{"message":"usage limit reached"}}'
  exit 1
fi
printf '%s' "$FAKE_RESULT" > "$result"
echo '{"type":"turn.completed","usage":{}}'
FAKE
chmod +x "$CBIN/codex"

# worker <mode> <final message>: sets $out (both streams) and $code.
worker() {
  out="$(HOME="$CTMP" CLAUDE_PROJECT_DIR="$CPROJ" PATH="$CBIN:$PATH" FAKE_DIR="$CTMP" \
    FAKE_MODE="$1" FAKE_RESULT="$2" "$CWORKER" "$CTASK" 2>&1)"; code=$?
}

worker ok "All done.
TASK_COMPLETE"
args="$(cat "$CTMP/args")"
prompt="$(cat "$CTMP/stdin")"
assert_exit "it exits 0 on TASK_COMPLETE" 0 "$code"
assert_contains "it reports the status" "$out" "status: TASK_COMPLETE"
assert_contains "it reports the session id" "$out" "session: sess-123"
assert_contains "it reports the log path" "$out" "log: $CRUNS/001-first.1.jsonl"
assert_contains "it passes the configured model" "$args" "gpt-6-luna"
assert_contains "it passes the configured effort" "$args" 'model_reasoning_effort="high"'
assert_contains "it never waits for approval" "$args" 'approval_policy="never"'
assert_contains "it runs in the project root" "$args" "$CPROJ"
assert_contains "it keeps the sandbox on when unset" "$args" "workspace-write"
assert_contains "the prompt holds the TDD rules" "$prompt" "TDD Process (STRICT)"
assert_not_contains "the prompt leaves out agent frontmatter" "$prompt" "tools: Read"
assert_contains "the prompt holds the testing config" "$prompt" "TESTING-RULES"
assert_contains "the prompt holds the code standards" "$prompt" "CODE-RULES"
assert_contains "the prompt forbids commits, whatever testing.md says" "$prompt" "Never commit"
assert_contains "the prompt holds the task file path" "$prompt" "$CTASK"
assert_contains "the prompt holds the task verbatim" "$prompt" '`it costs $5 "quoted"`'

worker ok "TASK_FAILED: tests do not run"
assert_exit "it exits 1 on TASK_FAILED" 1 "$code"
assert_contains "it reports the failure reason" "$out" "status: TASK_FAILED: tests do not run"
assert_contains "it keeps the earlier log on a retry" "$(ls "$CRUNS")" "001-first.1.jsonl"
assert_contains "it numbers the retry's log" "$out" "001-first.2.jsonl"

worker ok "TASK_COMPLETE
TASK_FAILED: changed my mind"
assert_exit "TASK_FAILED wins over TASK_COMPLETE" 1 "$code"

worker ok "I did not output TASK_COMPLETE because tests fail"
assert_exit "a passing mention of TASK_COMPLETE is not success" 1 "$code"

worker infra ""
assert_exit "it exits 2 when Codex itself could not run" 2 "$code"
assert_contains "it reports why Codex could not run" "$out" "usage limit reached"

printf '{"workerSandbox":"danger-full-access"}' > "$CPROJ/.claude/hcf.local.json"
worker ok "TASK_COMPLETE"
assert_contains "it turns the sandbox off when configured" "$(cat "$CTMP/args")" "danger-full-access"

mkdir -p "$CPROJ/.claude/agents"
printf -- '---\nname: tdd-worker\n---\nLOCAL-WORKER-RULES\n' > "$CPROJ/.claude/agents/tdd-worker.md"
worker ok "TASK_COMPLETE"
assert_contains "a project's own tdd-worker overrides the plugin's" "$(cat "$CTMP/stdin")" "LOCAL-WORKER-RULES"

out="$(HOME="$CTMP" CLAUDE_PROJECT_DIR="$CPROJ" PATH="$CBIN:$PATH" "$CWORKER" "$CPLAN/nope.md" 2>&1)"; code=$?
assert_exit "it refuses a missing task file" 2 "$code"

mv "$CPROJ/.claude/testing.md" "$CPROJ/.claude/testing.off"
worker ok "TASK_COMPLETE"
assert_exit "it refuses to run without testing.md" 2 "$code"
mv "$CPROJ/.claude/testing.off" "$CPROJ/.claude/testing.md"

# A worker left over from an interrupted run must not be doubled up.
rm -f "$CTMP/pid"
HOME="$CTMP" CLAUDE_PROJECT_DIR="$CPROJ" PATH="$CBIN:$PATH" FAKE_DIR="$CTMP" FAKE_MODE=slow \
  "$CWORKER" "$CTASK" > /dev/null 2>&1 &
cpid=$!
i=0; while [ ! -s "$CTMP/pid" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
worker ok "TASK_COMPLETE"
assert_exit "it refuses a task whose worker is still running" 3 "$code"
assert_contains "it says the worker is still running" "$out" "already running"
kill "$cpid" 2>/dev/null; wait "$cpid" 2>/dev/null
code=0; kill -0 "$(cat "$CTMP/pid")" 2>/dev/null || code=1
assert_exit "stopping the runner stops Codex" 1 "$code"
worker ok "TASK_COMPLETE"
assert_exit "it runs again once that worker is gone" 0 "$code"

echo 999999 > "$CRUNS/001-first.pid"
worker ok "TASK_COMPLETE"
assert_exit "it ignores a stale pid file" 0 "$code"

# --- viewer ------------------------------------------------------------------

rm -rf "$CRUNS"; mkdir -p "$CRUNS"
cat > "$CRUNS/001-first.2.jsonl" <<'LOG'
{"type":"thread.started","thread_id":"sess-9"}
{"type":"item.completed","item":{"type":"agent_message","text":"Writing the test"}}
{"type":"item.started","item":{"type":"command_execution","command":"run-tests","exit_code":null}}
{"type":"item.completed","item":{"type":"command_execution","command":"run-tests","aggregated_output":"1 failed\n","exit_code":1}}
{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"src/a.php","kind":"update"}]}}
{"type":"turn.failed","error":{"message":"limit hit"}}
{"type":"item.comp
LOG
cp "$CRUNS/001-first.2.jsonl" "$CRUNS/001-first.10.jsonl"
echo '{"type":"item.completed","item":{"type":"agent_message","text":"Tenth attempt"}}' >> "$CRUNS/001-first.10.jsonl"

if command -v jq >/dev/null 2>&1; then
  out="$("$CLOG" "$CRUNS/001-first.2.jsonl" 2>&1)"; code=$?
  assert_exit "the viewer survives a partial last line" 0 "$code"
  assert_contains "the viewer shows how to resume" "$out" "codex resume sess-9"
  assert_contains "the viewer shows replies" "$out" "Writing the test"
  assert_contains "the viewer shows commands with exit codes" "$out" "[exit 1] run-tests"
  assert_contains "the viewer shows command output" "$out" "1 failed"
  assert_contains "the viewer shows changed files" "$out" "src/a.php"
  assert_contains "the viewer shows errors" "$out" "limit hit"
  out="$("$CLOG" "$CTASK" 2>&1)"
  assert_contains "given a task file, the viewer opens its latest attempt" "$out" "Tenth attempt"
fi

mkdir -p "$CTMP/nojq"
for tool in bash cat dirname basename tail; do ln -s "$(command -v "$tool")" "$CTMP/nojq/$tool"; done
out="$(PATH="$CTMP/nojq" "$CLOG" "$CRUNS/001-first.2.jsonl" 2>"$CTMP/err")"; code=$?
assert_exit "the viewer works without jq" 0 "$code"
assert_contains "without jq the viewer prints the raw log" "$out" '"thread_id":"sess-9"'
assert_contains "without jq the viewer says so" "$(cat "$CTMP/err")" "jq"

out="$("$CLOG" "$CPLAN/002-none.md" 2>&1)"; code=$?
assert_exit "the viewer fails when a task has no log" 1 "$code"

rm -rf "$CTMP"
