#!/usr/bin/env bash
# HCF Codex log viewer — read a Codex worker's replies and commands.
#
#   codex-log.sh [-f] <task-file.md | log.jsonl>
#
# Given a task file, opens its latest attempt. -f follows a running worker
# until Ctrl-C. Without jq it prints the raw JSON lines.

follow=0
if [ "${1:-}" = "-f" ]; then follow=1; shift; fi
if [ $# -ne 1 ]; then
  printf 'usage: codex-log.sh [-f] <task-file.md | log.jsonl>\n' >&2
  exit 2
fi

log="$1"
case "$log" in
  *.md)
    prefix="$(dirname "$log")/.codex-runs/$(basename "$log" .md)"
    n=0; latest=0
    shopt -s nullglob
    for f in "$prefix".*.jsonl; do
      n="${f#"$prefix".}"; n="${n%.jsonl}"
      case "$n" in ''|*[!0-9]*) continue ;; esac
      [ "$n" -gt "$latest" ] && latest="$n"
    done
    log="$prefix.$latest.jsonl"
    ;;
esac
if [ ! -f "$log" ]; then
  printf 'codex-log: no Codex log for %s\n' "$1" >&2
  exit 1
fi

stream() {
  if [ "$follow" -eq 1 ]; then tail -n +1 -f "$log"; else cat "$log"; fi
}

if ! command -v jq >/dev/null 2>&1; then
  printf 'codex-log: jq is not installed, showing the raw log\n' >&2
  stream
  exit 0
fi

# fromjson? skips a line that is still being written.
stream | jq -Rr --unbuffered '
  fromjson?
  | if .type == "thread.started" then "Session \(.thread_id) (reopen: codex resume \(.thread_id))"
    elif .type == "turn.failed" then "ERROR: \(.error.message)"
    elif .type == "error" then "ERROR: \(.message)"
    elif .type == "item.completed" then
      .item
      | if .type == "agent_message" then "\n\(.text)"
        elif .type == "command_execution" then
          "\n[exit \(.exit_code)] \(.command)",
          ((.aggregated_output // "") | split("\n") | map(select(. != "")) | .[-15:][] | "    \(.)")
        elif .type == "file_change" then (.changes[]? | "\n[\(.kind)] \(.path)")
        else empty end
    else empty end'
