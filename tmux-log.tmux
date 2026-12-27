#!/usr/bin/env bash

# TPM entrypoint for tmux-log.
# Reads @tmux-log-*-key options (set to "off" or "" to disable a binding),
# skips keys already bound to unrelated commands (recording them in
# @tmux_log_skipped_keys), and installs @tmux-log-auto / auto-pattern hooks.

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$CURRENT_DIR/scripts/tmux-log"

# Single-quote a string for safe embedding in tmux command strings
sq() {
    printf "'%s'" "${1//\'/\'\\\'\'}"
}

get_key() {
    local opt="$1" default="$2" val
    val=$(tmux show-option -gqv "$opt" 2>/dev/null || true)
    if [ -z "$val" ]; then
        printf '%s\n' "$default"
    else
        printf '%s\n' "$val"
    fi
}

enabled_key() {
    [ -n "$1" ] && [ "$1" != "off" ]
}

# Collect prefix keys currently bound to something other than scripts/tmux-log
held_keys() {
    tmux list-keys -T prefix 2>/dev/null | awk '
        {
            at = 2
            while ($at == "-r" || $at == "-T") {
                at += ($at == "-T") ? 2 : 1
            }
            key = $at
            sub(/^\\/, "", key)
            rest = ""
            for (i = at + 1; i <= NF; i++) rest = rest " " $i
            if (index(rest, "scripts/tmux-log") != 0) next
            # Allow M-p (screen capture) to replace tmux'\''s stock previous-window -a default
            if (key == "M-p" && rest ~ /^ *previous-window -a *$/) next
            print key
        }
    ' || true
}

SKIPPED=""
HELD=""

# Exact line match (avoids globbing bugs when a key is '?', '*', or '[')
is_held() {
    local key="$1"
    [ -n "$HELD" ] || return 1
    awk -v k="$key" '$0 == k { found = 1; exit } END { exit !found }' <<<"$HELD"
}

can_bind() {
    local key="$1"
    enabled_key "$key" || return 1
    if is_held "$key"; then
        SKIPPED="${SKIPPED}${SKIPPED:+ }${key}"
        return 1
    fi
    return 0
}

bind_run() {
    local key="$1" note="$2" cmd="$3"
    can_bind "$key" || return 0
    tmux bind-key -N "$note" "$key" run-shell "$cmd" 2>/dev/null ||
        tmux bind-key "$key" run-shell "$cmd"
}

main() {
    local qtool
    qtool=$(sq "$TOOL")
    HELD=$(held_keys)

    local k_menu k_toggle k_window k_tail k_screen k_history k_label k_search k_clear
    k_menu=$(get_key "@tmux-log-menu-key" "M-l")
    k_toggle=$(get_key "@tmux-log-toggle-key" "P")
    k_window=$(get_key "@tmux-log-window-key" "M-w")
    k_tail=$(get_key "@tmux-log-tail-key" "M-t")
    k_screen=$(get_key "@tmux-log-screen-key" "M-p")
    k_history=$(get_key "@tmux-log-history-key" "M-P")
    k_label=$(get_key "@tmux-log-label-key" "M-S")
    k_search=$(get_key "@tmux-log-search-key" "M-/")
    k_clear=$(get_key "@tmux-log-clear-key" "M-c")

    bind_run "$k_menu" "Logging menu" "${qtool} menu '#{pane_id}'"
    bind_run "$k_toggle" "Toggle pane logging" "${qtool} toggle '#{pane_id}'"
    bind_run "$k_window" "Log all panes in window" "${qtool} window '#{pane_id}'"
    bind_run "$k_tail" "Tail pane live log" "${qtool} tail '#{pane_id}'"
    bind_run "$k_screen" "Save pane screen capture" "${qtool} screen '#{pane_id}'"
    bind_run "$k_history" "Save pane scrollback history" "${qtool} history '#{pane_id}'"
    bind_run "$k_clear" "Clear pane scrollback history" "${qtool} clear '#{pane_id}'"

    if can_bind "$k_label"; then
        tmux bind-key -N "Save labeled history snapshot" "$k_label" \
            command-prompt -p "Snapshot label:" "set-option -gq @tmux_log_label %%% ; run-shell \"${qtool} label '#{pane_id}'\"" 2>/dev/null ||
            tmux bind-key "$k_label" \
                command-prompt -p "Snapshot label:" "set-option -gq @tmux_log_label %%% ; run-shell \"${qtool} label '#{pane_id}'\""
    fi

    if can_bind "$k_search"; then
        tmux bind-key -N "Search tmux logs" "$k_search" \
            display-popup -b rounded -w 90% -h 80% -E "${qtool} search '#{pane_id}'" 2>/dev/null ||
            tmux bind-key "$k_search" \
                display-popup -b rounded -w 90% -h 80% -E "${qtool} search '#{pane_id}'"
    fi

    if [ -n "$SKIPPED" ]; then
        tmux set-option -gq @tmux_log_skipped_keys "$SKIPPED"
    else
        tmux set-option -guq @tmux_log_skipped_keys 2>/dev/null || true
    fi

    # Optional per-session auto-logging when @tmux-log-auto is 1 or session matches @tmux-log-auto-pattern.
    # Uses hook index [90] so existing user hooks are left untouched.
    tmux set-hook -g 'after-new-session[90]' "run-shell \"${qtool} _auto '#{pane_id}'\""
    tmux set-hook -g 'after-new-window[90]' "run-shell \"${qtool} _auto '#{pane_id}'\""
    tmux set-hook -g 'after-split-window[90]' "run-shell \"${qtool} _auto '#{pane_id}'\""
}

main
