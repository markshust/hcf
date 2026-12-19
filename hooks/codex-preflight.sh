#!/usr/bin/env bash
# HCF Codex preflight — can this project's workers run at all?
#
# plan-orchestrate runs this before it touches a plan.
#
#   Claude workers  exit 0, no output, codex never called
#   Codex workers   exit 0 with the resolve-worker.sh settings plus login=
#   not usable      exit 1 with the fix on stderr
#
# It never falls back to Claude workers: the user chose which plan pays.

_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
settings="$("$_dir/resolve-worker.sh")" || exit 1

case "$settings" in
  engine=codex*) ;;
  *) exit 0 ;;
esac

if ! command -v codex >/dev/null 2>&1; then
  printf 'codex-preflight: error: HCF is set to use Codex workers, but the Codex CLI is not installed\n' >&2
  printf 'codex-preflight: error:   install it (https://developers.openai.com/codex/cli), or set "workerEngine": "claude" in .claude/hcf.json\n' >&2
  exit 1
fi

if ! login="$(codex login status 2>&1)"; then
  printf 'codex-preflight: error: HCF is set to use Codex workers, but Codex is not logged in\n' >&2
  printf 'codex-preflight: error:   run: codex login\n' >&2
  exit 1
fi

printf '%s\nlogin=%s\n' "$settings" "$(printf '%s\n' "$login" | tail -1)"
