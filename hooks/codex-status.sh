#!/usr/bin/env bash
# HCF Codex status — one line per task of every plan Codex is working on.
#
# Read every two seconds by the Codex workers pane (codex-workers.tsx), so it
# stays cheap and quiet. A plan is listed when it has Codex runs and is
# in_progress or still has a live worker.
#
# Tab-separated: state, plan, task, requirements ticked, requirements, started,
# last activity (both epoch seconds, 0 when not started), log path.
# States: running, finished (reported a result the orchestrator has not recorded
# yet), stopped (in_progress with no live worker or result), or the task file's
# own pending, completed or blocked.

_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plans="$("$_dir/resolve-plans-dir.sh" 2>/dev/null)" || exit 0
shopt -s nullglob

# GNU first: BSD stat rejects -c, while GNU stat accepts -f with another meaning.
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

alive() { [ -f "$1" ] && kill -0 "$(cat "$1")" 2>/dev/null; }

for runs in "$plans"/*/.codex-runs; do
  plan_dir="${runs%/.codex-runs}"
  active="$(awk '/^## Status/ { getline; print; exit }' "$plan_dir/_plan.md" 2>/dev/null)"
  if [ "$active" != in_progress ]; then
    live=0
    for pid in "$runs"/*.pid; do alive "$pid" && live=1; done
    [ "$live" -eq 1 ] || continue
  fi

  for file in "$plan_dir"/[0-9]*.md; do
    task="$(basename "$file" .md)"
    state="$(sed -n 's/^\*\*Status\*\*: *//p' "$file" | head -1)"
    [ "$state" = in_progress ] && state=stopped
    alive "$runs/$task.pid" && state=running

    latest=0
    for log in "$runs/$task".*.jsonl; do
      n="${log#"$runs/$task".}"; n="${n%.jsonl}"
      case "$n" in ''|*[!0-9]*) continue ;; esac
      [ "$n" -gt "$latest" ] && latest="$n"
    done
    log=""; started=0; ended=0
    if [ "$latest" -gt 0 ]; then
      log="$runs/$task.$latest.jsonl"
      started="$(mtime "$runs/$task.$latest.prompt")"
      ended="$(mtime "$log")"
      [ "$state" = stopped ] && [ -s "$runs/$task.$latest.result" ] && state=finished
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${state:-pending}" "$(basename "$plan_dir")" "$task" \
      "$(grep -c '^- \[x\]' "$file")" "$(grep -c '^- \[[ x]\]' "$file")" "$started" "$ended" "$log"
  done
done
exit 0
