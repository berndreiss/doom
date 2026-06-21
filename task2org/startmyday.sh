#!/usr/bin/env bash
#
# startmyday.sh — Triage your Taskwarrior Inbox.
# Finds tasks matching the inbox filter (default: project:Inbox, no project at all
# also works if you pass that as the filter) and lets you set project, scheduled,
# due, and wait on each one.
#
# Usage:
#   ./startmyday.sh                  # uses default filter: project:Inbox
#   ./startmyday.sh "project: status:pending"   # custom filter
#
set -euo pipefail

FILTER="${1:-project:Inbox}"

command -v task >/dev/null 2>&1 || { echo "taskwarrior ('task') not found in PATH."; exit 1; }
command -v jq >/dev/null 2>&1   || { echo "jq is required but not found in PATH."; exit 1; }

mapfile -t uuids < <(task rc.json.array=on $FILTER export | jq -r '.[].uuid')

total=${#uuids[@]}
if [ "$total" -eq 0 ]; then
    echo "Inbox is empty. Nice work! 🎉"
    exit 0
fi

echo "Found $total inbox task(s) to triage."
echo "For each task: Enter a value to set it, leave blank to skip that field,"
echo "type 's' at the project prompt to skip the whole task, or 'q' to quit."
echo

count=0
for uuid in "${uuids[@]}"; do
    count=$((count + 1))
    desc=$(task uuid:"$uuid" export | jq -r '.[0].description')

    echo "==========================================="
    echo "[$count/$total] $desc"
    echo "==========================================="

    read -rp "Project (blank=skip field, s=skip task, q=quit): " project
    if [ "$project" = "q" ]; then
        echo "Quitting. You can resume later — remaining tasks are still in Inbox."
        exit 0
    fi
    if [ "$project" = "s" ]; then
        echo "Skipped task."
        echo
        continue
    fi

    read -rp "Scheduled (e.g. today, tomorrow, mon, 2026-07-01; blank=skip): " scheduled
    read -rp "Due (blank=skip): " due
    read -rp "Wait (blank=skip): " wait

    args=()
    [ -n "$project" ]   && args+=("project:$project")
    [ -n "$scheduled" ] && args+=("scheduled:$scheduled")
    [ -n "$due" ]       && args+=("due:$due")
    [ -n "$wait" ]      && args+=("wait:$wait")

    if [ ${#args[@]} -gt 0 ]; then
        task rc.confirmation=off uuid:"$uuid" modify "${args[@]}"
        echo "Updated."
    else
        echo "No changes made."
    fi
    echo
done

echo "Inbox triage complete! 🏁"
