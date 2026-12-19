#!/usr/bin/env bash
# Worker settings (hooks/resolve-worker.sh) and the Codex preflight
# (hooks/codex-preflight.sh). Fixtures live under mktemp for the same reason as
# test-plans-dir.sh: this repo has its own .claude/.

WTMP="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/hcf-worker.XXXXXX")" && pwd -P)"
WRESOLVE="$REPO_ROOT/hooks/resolve-worker.sh"
WPREFLIGHT="$REPO_ROOT/hooks/codex-preflight.sh"
# Every run gets its own HOME: the developer's real ~/.claude/hcf.json must not
# leak into the tests.
WHOME="$WTMP/home"; WGLOBAL="$WHOME/.claude/hcf.json"; mkdir -p "$WHOME/.claude"
WPROJ="$WTMP/my project"; mkdir -p "$WPROJ/.claude" "$WPROJ/sub"

# worker_config <json>: resolve with that hcf.json; sets $out, $err and $code.
worker_config() {
  printf '%s' "$1" > "$WPROJ/.claude/hcf.json"
  out="$(HOME="$WHOME" CLAUDE_PROJECT_DIR="$WPROJ" "$WRESOLVE" 2>"$WTMP/err")"; code=$?
  err="$(cat "$WTMP/err")"
}

WDEFAULTS="engine=claude
model=gpt-6.2-sol
effort=medium
maxParallel=4
sandbox=unset"

out="$(HOME="$WHOME" CLAUDE_PROJECT_DIR="$WPROJ" "$WRESOLVE" 2>&1)"; code=$?
assert_exit "it resolves worker settings with no hcf.json" 0 "$code"
assert_eq "it defaults to Claude workers" "$WDEFAULTS" "$out"

worker_config '{"plansDir": "docs/plans"}'
assert_eq "it keeps the defaults when hcf.json has no worker keys" "$WDEFAULTS" "$out"

worker_config '{
  "workerEngine": "codex",
  "workerModel" : "gpt-6-luna",
  "workerEffort": "high",
  "workerMaxParallel": 2
}'
WALL="engine=codex
model=gpt-6-luna
effort=high
maxParallel=2
sandbox=unset"
assert_eq "it reads every worker key" "$WALL" "$out"

worker_config '{"workerEngine":"codex","workerModel":"gpt-6-luna","workerEffort":"high","workerMaxParallel":2}'
assert_eq "it reads minified JSON" "$WALL" "$out"

out="$(cd "$WPROJ/sub" && env -u CLAUDE_PROJECT_DIR HOME="$WHOME" "$WRESOLVE" 2>/dev/null)"
assert_eq "it resolves the same settings from a subdirectory" "$WALL" "$out"

# A present but unusable value must never become the default.
worker_refuses() { # <desc> <json> <key>
  worker_config "$2"
  assert_exit "it refuses $1" 1 "$code"
  assert_contains "it names the key when refusing $1" "$err" "$3"
  assert_empty "it prints no settings when refusing $1" "$out"
}
worker_refuses "an unknown engine" '{"workerEngine":"gemini"}' workerEngine
worker_refuses "an empty engine" '{"workerEngine":""}' workerEngine
worker_refuses "a model with shell characters" '{"workerModel":"a b;c"}' workerModel
worker_refuses "a model starting with a dash" '{"workerModel":"--yolo"}' workerModel
worker_refuses "an unknown effort" '{"workerEffort":"ultra"}' workerEffort
worker_refuses "a zero maxParallel" '{"workerMaxParallel":0}' workerMaxParallel
worker_refuses "a quoted maxParallel" '{"workerMaxParallel":"4"}' workerMaxParallel
worker_refuses "a fractional maxParallel" '{"workerMaxParallel":1.5}' workerMaxParallel
worker_refuses "a sandbox setting in the shared file" '{"workerSandbox":"danger-full-access"}' hcf.local.json
worker_refuses "an unquoted string value" '{"workerEngine":codex}' workerEngine
worker_refuses "a misspelled worker key" '{"workerModle":"gpt-6-luna"}' workerModle

# --- ~/.claude/hcf.json: the user's own defaults ------------------------------

echo '{"workerEngine":"codex","workerEffort":"high","workerMaxParallel":2}' > "$WGLOBAL"
rm -f "$WPROJ/.claude/hcf.json"
out="$(HOME="$WHOME" CLAUDE_PROJECT_DIR="$WPROJ" "$WRESOLVE" 2>&1)"
assert_eq "global settings apply to a project with no hcf.json" "engine=codex
model=gpt-6.2-sol
effort=high
maxParallel=2
sandbox=unset" "$out"

worker_config '{"workerModel":"gpt-6-luna","workerMaxParallel":8}'
assert_eq "a project overrides global settings key by key" "engine=codex
model=gpt-6-luna
effort=high
maxParallel=8
sandbox=unset" "$out"

worker_config '{"workerEngine":"claude"}'
assert_contains "a project can opt back out to Claude workers" "$out" "engine=claude"

echo '{"workerEngine":"codex","workerEffort":"extreme"}' > "$WGLOBAL"
worker_config '{}'
assert_exit "it refuses an invalid global value" 1 "$code"
assert_contains "it names the global file when refusing its value" "$err" "$WGLOBAL"
worker_config '{"workerEffort":"low"}'
assert_exit "a project value hides an invalid global one" 0 "$code"

echo '{"workerSandbox":"danger-full-access"}' > "$WGLOBAL"
worker_config '{"workerEngine":"codex"}'
assert_exit "it refuses a global sandbox setting" 1 "$code"
assert_contains "it names the global file when refusing the sandbox" "$err" "$WGLOBAL"
rm -f "$WGLOBAL"

# --- the sandbox answer: personal, never committed ----------------------------

WREPO="$WTMP/team repo"; mkdir -p "$WREPO/.claude"
WLOCAL="$WREPO/.claude/hcf.local.json"
echo '{"workerEngine":"codex"}' > "$WREPO/.claude/hcf.json"
(cd "$WREPO" && git init -q . && git add -A &&
  git -c user.name=t -c user.email=t@example.com commit -qm init &&
  git worktree add -q "$WTMP/tree" -b other) >/dev/null 2>&1

# sandbox <project> [args]: sets $out (both streams) and $code.
sandbox() {
  local p="$1"; shift
  out="$(HOME="$WHOME" CLAUDE_PROJECT_DIR="$p" "$WRESOLVE" "$@" 2>&1)"; code=$?
}

sandbox "$WREPO" --set-sandbox sometimes
assert_exit "it refuses to save an unknown sandbox value" 1 "$code"
assert_eq "a refused value writes no file" "no" "$([ -e "$WLOCAL" ] && echo yes || echo no)"

sandbox "$WREPO" --set-sandbox workspace-write
sandbox "$WREPO"
assert_contains "it tells an explicit workspace-write apart from unset" "$out" "sandbox=workspace-write"

sandbox "$WREPO" --set-sandbox danger-full-access
assert_exit "it saves the sandbox answer" 0 "$code"
sandbox "$WREPO"
assert_contains "it reads the saved answer" "$out" "sandbox=danger-full-access"
assert_empty "git never sees the saved answer" "$(git -C "$WREPO" status --porcelain)"
assert_eq "saving twice adds one ignore rule" "1" \
  "$(grep -c 'hcf.local.json' "$WREPO/.git/info/exclude")"

sandbox "$WTMP/tree"
assert_contains "a worktree uses the main checkout's answer" "$out" "sandbox=danger-full-access"
rm -f "$WLOCAL"
sandbox "$WTMP/tree" --set-sandbox danger-full-access
assert_eq "an answer given in a worktree is saved to the main checkout" "yes" \
  "$([ -f "$WLOCAL" ] && echo yes || echo no)"

echo '{"workerSandbox":"off"}' > "$WLOCAL"
sandbox "$WREPO"
assert_exit "it refuses an unknown sandbox in the local file" 1 "$code"
assert_contains "it names the local file when refusing it" "$out" "hcf.local.json"
echo '{"workerEngine":"claude"}' > "$WLOCAL"
sandbox "$WREPO"
assert_exit "it refuses other worker keys in the local file" 1 "$code"

# Someone else's committed answer must not switch off this user's sandbox.
echo '{"workerSandbox":"danger-full-access"}' > "$WLOCAL"
git -C "$WREPO" add -f .claude/hcf.local.json
sandbox "$WREPO"
assert_exit "it refuses a local file that is tracked by git" 1 "$code"
assert_contains "it says how to untrack the local file" "$out" "git rm --cached"

rm -f "$WPROJ/.claude/hcf.json"
sandbox "$WPROJ" --set-sandbox workspace-write
assert_exit "it saves the answer outside a git repository" 0 "$code"
assert_eq "outside git it writes nothing but the local file" "no" \
  "$([ -e "$WPROJ/info" ] && echo yes || echo no)"
rm -f "$WPROJ/.claude/hcf.local.json"

# --- preflight ---------------------------------------------------------------

WBIN="$WTMP/bin"; mkdir -p "$WBIN"
cat > "$WBIN/codex" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_CALLS"
if [ "$FAKE_LOGIN" = in ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi
echo "Not logged in" >&2; exit 1
FAKE
chmod +x "$WBIN/codex"

# preflight <json> <PATH> <in|out>
preflight() {
  printf '%s' "$1" > "$WPROJ/.claude/hcf.json"
  : > "$WTMP/calls"
  out="$(HOME="$WHOME" CLAUDE_PROJECT_DIR="$WPROJ" PATH="$2" FAKE_LOGIN="$3" FAKE_CALLS="$WTMP/calls" \
    "$WPREFLIGHT" 2>"$WTMP/err")"; code=$?
  err="$(cat "$WTMP/err")"
}

preflight '{}' "$WBIN:/usr/bin:/bin" out
assert_exit "preflight passes for Claude workers" 0 "$code"
assert_empty "preflight is silent for Claude workers" "$out$err"
assert_empty "preflight never calls codex for Claude workers" "$(cat "$WTMP/calls")"

preflight '{"workerEngine":"codex"}' "/usr/bin:/bin" out
assert_exit "preflight fails when codex is not installed" 1 "$code"
assert_contains "preflight says codex is not installed" "$err" "not installed"

preflight '{"workerEngine":"codex"}' "$WBIN:/usr/bin:/bin" out
assert_exit "preflight fails when codex is logged out" 1 "$code"
assert_contains "preflight says to run codex login" "$err" "codex login"

preflight '{"workerEngine":"codex"}' "$WBIN:/usr/bin:/bin" in
assert_exit "preflight passes when codex is logged in" 0 "$code"
assert_contains "preflight prints the worker settings" "$out" "engine=codex"
assert_contains "preflight prints the sandbox state" "$out" "sandbox=unset"
assert_contains "preflight prints how codex is logged in" "$out" "login=Logged in using ChatGPT"

preflight '{"workerEngine":"nope"}' "$WBIN:/usr/bin:/bin" in
assert_exit "preflight fails on invalid worker settings" 1 "$code"
assert_contains "preflight passes on the settings error" "$err" "workerEngine"

rm -rf "$WTMP"
