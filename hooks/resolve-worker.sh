#!/usr/bin/env bash
# HCF worker settings — which engine runs TDD tasks, and how.
#
# Read from the optional, flat .claude/hcf.json:
#
#   workerEngine       claude (default) | codex
#   workerModel        Codex model                     (default gpt-6.2-sol)
#   workerEffort       low|medium|high|xhigh|max       (default medium)
#   workerMaxParallel  Codex workers at once, from 1   (default 4)
#
# The same keys in ~/.claude/hcf.json set the user's defaults for all projects.
# Then one personal key from .claude/hcf.local.json:
#
#   workerSandbox      workspace-write | danger-full-access
#
# The sandbox is personal because turning it off gives workers the whole
# machine: one person's answer must not reach teammates through a commit. It is
# refused in hcf.json for that reason, and --set-sandbox keeps the local file
# out of git through .git/info/exclude. Linked worktrees share the main
# checkout's file, so the question is asked once, not once per worktree.
#
# An unset workerSandbox is reported as "unset", not as its effective default:
# plan-orchestrate asks the user about it, and an explicit workspace-write is
# an answer already given.
#
# As in resolve-plans-dir.sh, there is no jq, and a key that is present but
# unusable is an error rather than a silent default.
#
# Usage:
#   resolve-worker.sh                        # print the settings
#   resolve-worker.sh --set-sandbox <value>  # save the user's sandbox answer
#
# Prints engine=, model=, effort=, maxParallel= and sandbox= lines.
# Exit codes: 0 done; 1 no project root, or an invalid setting.

_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project="$("$_dir/resolve-project-dir.sh")" || exit 1
shared="$project/.claude/hcf.json"

# The main checkout's copy of this project, or the project itself when it is
# not a linked worktree (or not in git at all).
main="$project"
common="$(cd "$project" && git rev-parse --git-common-dir 2>/dev/null)"
if [ -n "$common" ]; then
  common="$(cd "$project" && cd "$common" && pwd -P)" || exit 1
  case "$common" in
    */.git) main="${common%/.git}/$(cd "$project" && git rev-parse --show-prefix)"; main="${main%/}" ;;
  esac
fi
personal="$main/.claude/hcf.local.json"

config="$shared"

# The user's defaults for every project. A project's own value wins, key by key.
global="$HOME/.claude/hcf.json"

# Points $config at the file that sets a key: the project's, else the user's.
choose() { # <key>
  config="$shared"
  grep -q "\"$1\"" "$shared" 2>/dev/null && return 0
  grep -q "\"$1\"" "$global" 2>/dev/null && config="$global"
  return 0
}

fail() { # <key> <expectation>
  printf 'resolve-worker: error: %s in '\''%s'\'' must be %s\n' "$1" "$config" "$2" >&2
  exit 1
}

# Prints the raw JSON value of a key, quotes included, so that "4" and 4 stay
# distinguishable. Line-oriented, like the plansDir reader.
raw_value() {
  sed -nE 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*("[^"]*"|[^",}[:space:]]+).*/\1/p' "$config" | head -1
}

# Sets $value to the key's string, or to the default when the key is absent.
read_string() { # <key> <default> <expectation>
  value="$2"
  grep -q "\"$1\"" "$config" 2>/dev/null || return 0
  value="$(raw_value "$1")"
  case "$value" in
    \"?*\") value="${value#\"}"; value="${value%\"}" ;;
    *) fail "$1" "$3" ;;
  esac
}

want_sandbox='"workspace-write" or "danger-full-access"'

if [ "${1:-}" = "--set-sandbox" ]; then
  config="$personal"
  case "${2:-}" in
    workspace-write|danger-full-access) ;;
    *) fail workerSandbox "$want_sandbox" ;;
  esac
  # Ignored before it is written, so it can never be picked up by `git add -A`.
  if [ -n "$common" ] && ! (cd "$main" && git check-ignore -q .claude/hcf.local.json); then
    mkdir -p "$common/info" &&
      printf '\n**/.claude/hcf.local.json\n' >> "$common/info/exclude" || exit 1
  fi
  mkdir -p "$main/.claude" &&
    printf '{\n  "workerSandbox": "%s"\n}\n' "$2" > "$personal" || exit 1
  printf 'saved: %s\n' "$personal"
  exit 0
fi

# A committed copy would carry one person's answer to everyone else.
if [ -f "$personal" ] && (cd "$main" && git ls-files --error-unmatch .claude/hcf.local.json) >/dev/null 2>&1; then
  printf 'resolve-worker: error: '\''%s'\'' is personal, but it is tracked by git\n' "$personal" >&2
  printf 'resolve-worker: error:   run: git rm --cached .claude/hcf.local.json\n' >&2
  exit 1
fi

# A misspelled or misplaced key would otherwise be ignored and its default used.
check_keys() { # <file> <space-separated allowed keys>
  local key
  [ -f "$1" ] || return 0
  for key in $(grep -oE '"worker[A-Za-z]*"[[:space:]]*:' "$1" | tr -d '": \t'); do
    case " $2 " in
      *" $key "*) ;;
      *)
        printf 'resolve-worker: error: %s is not a setting for '\''%s'\''\n' "$key" "$1" >&2
        [ "$key" = workerSandbox ] &&
          printf 'resolve-worker: error:   it is personal: move it to '\''%s'\''\n' "$personal" >&2
        exit 1
        ;;
    esac
  done
}
check_keys "$shared" "workerEngine workerModel workerEffort workerMaxParallel"
check_keys "$global" "workerEngine workerModel workerEffort workerMaxParallel"
check_keys "$personal" "workerSandbox"

want='"claude" or "codex"'
choose workerEngine; read_string workerEngine claude "$want"; engine="$value"
case "$engine" in claude|codex) ;; *) fail workerEngine "$want" ;; esac

want='a model name such as "gpt-6.2-sol"'
choose workerModel; read_string workerModel gpt-6.2-sol "$want"; model="$value"
case "$model" in -*|*[!A-Za-z0-9._-]*) fail workerModel "$want" ;; esac

want='"low", "medium", "high", "xhigh" or "max"'
choose workerEffort; read_string workerEffort medium "$want"; effort="$value"
case "$effort" in low|medium|high|xhigh|max) ;; *) fail workerEffort "$want" ;; esac

max_parallel=4
choose workerMaxParallel
if grep -q '"workerMaxParallel"' "$config" 2>/dev/null; then
  max_parallel="$(raw_value workerMaxParallel)"
  case "$max_parallel" in
    ''|0*|*[!0-9]*) fail workerMaxParallel 'a whole number from 1, without quotes' ;;
  esac
fi

config="$personal"
read_string workerSandbox unset "$want_sandbox"; sandbox="$value"
case "$sandbox" in
  workspace-write|danger-full-access) ;;
  unset) grep -q '"workerSandbox"' "$config" 2>/dev/null && fail workerSandbox "$want_sandbox" ;;
  *) fail workerSandbox "$want_sandbox" ;;
esac

printf 'engine=%s\nmodel=%s\neffort=%s\nmaxParallel=%s\nsandbox=%s\n' \
  "$engine" "$model" "$effort" "$max_parallel" "$sandbox"
