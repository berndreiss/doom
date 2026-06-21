#!/usr/bin/env bash
#
# startmyday.sh — Triage your Taskwarrior Inbox.
#
# Usage:
#   ./startmyday.sh                                # default filter: project:Inbox
#   ./startmyday.sh "project:Work status:pending"  # custom filter
#
set -euo pipefail

FILTER="${1:-project:Inbox}"

command -v task >/dev/null 2>&1 || { echo "taskwarrior ('task') not found in PATH."; exit 1; }
command -v jq   >/dev/null 2>&1 || { echo "jq is required but not found in PATH."; exit 1; }

mapfile -t uuids < <(task rc.json.array=on $FILTER export | jq -r '.[].uuid')

total=${#uuids[@]}
if [[ "$total" -eq 0 ]]; then
    echo "Inbox is empty. Nice work! 🎉"
    exit 0
fi

echo "Found $total inbox task(s) to triage."
echo

# Globals populated by tui_form on commit
FORM_PROJECT="" FORM_SCHEDULED="" FORM_DUE="" FORM_WAIT=""

# Interactive 4-field triage form rendered on /dev/tty.
# Populates FORM_* globals and returns:
#   0 = commit   1 = skip task   2 = quit triage
tui_form() {
    local tty=/dev/tty
    local -a labels=("Project" "Scheduled" "Due" "Wait")
    local -a values=("" "" "" "")
    local n=4 current=0

    _render() {
        {
            tput rc
            local i
            for ((i = 0; i < n; i++)); do
                tput el
                if [[ $i -eq $current ]]; then
                    printf "\e[1;36m%-12s\e[0m \e[7m %-38s \e[0m\n" \
                        "${labels[$i]}:" "${values[$i]}"
                else
                    printf "%-12s   %-38s\n" \
                        "${labels[$i]}:" "${values[$i]}"
                fi
            done
            tput el
            printf "\e[2m[↑↓/Tab/⇧Tab] nav  type to edit  [⌫] del  [↵] commit  [Esc] skip  [^Q] quit\e[0m\n"
        } > "$tty"
    }

    # Reserve n+1 blank lines, move back up, save cursor at top of form
    { local i; for ((i = 0; i <= n; i++)); do printf '\n'; done; } > "$tty"
    tput cuu $((n + 1)) > "$tty"
    tput sc > "$tty"
    tput civis > "$tty"
    _render

    local result=0 key rest
    while true; do
        IFS= read -rsn1 -d '' key < "$tty"
        if [[ "$key" == $'\x1b' ]]; then
            rest=""
            IFS= read -rsn3 -d '' -t 0.1 rest < "$tty" || :
            key+="$rest"
        fi
        case "$key" in
            $'\x1b[A'|$'\x1b[Z') current=$(( (current - 1 + n) % n )) ;;  # Up / Shift-Tab
            $'\x1b[B'|$'\t')    current=$(( (current + 1) % n )) ;;      # Down / Tab
            $'\x1b')            result=1; break ;;                         # Esc = skip task
            $'\n'|$'\r')        result=0; break ;;                         # Enter = commit
            $'\x7f'|$'\x08')    values[$current]="${values[$current]%?}" ;; # Backspace
            $'\x11')            result=2; break ;;                         # Ctrl-Q = quit
            *)  [[ -n "$key" ]] && values[$current]+="$key" ;;
        esac
        _render
    done

    tput cnorm > "$tty"

    FORM_PROJECT="${values[0]}"
    FORM_SCHEDULED="${values[1]}"
    FORM_DUE="${values[2]}"
    FORM_WAIT="${values[3]}"
    return $result
}

count=0
for uuid in "${uuids[@]}"; do
    clear
    count=$((count + 1))

    echo "=== [$count/$total] ==="
    task uuid:"$uuid" info
    echo

    tui_result=0
    tui_form || tui_result=$?

    case $tui_result in
        2) echo "Quitting. Remaining tasks are still in Inbox."; exit 0 ;;
        1) echo "Skipped."; echo; continue ;;
    esac

    args=()
    [[ -n "$FORM_PROJECT" ]]   && args+=("project:$FORM_PROJECT")
    [[ -n "$FORM_SCHEDULED" ]] && args+=("scheduled:$FORM_SCHEDULED")
    [[ -n "$FORM_DUE" ]]       && args+=("due:$FORM_DUE")
    [[ -n "$FORM_WAIT" ]]      && args+=("wait:$FORM_WAIT")

    if [[ ${#args[@]} -gt 0 ]]; then
        task rc.confirmation=off uuid:"$uuid" modify "${args[@]}"
        echo "Updated."
    else
        echo "No changes made."
    fi
    echo
done

echo "Inbox triage complete! 🏁"
