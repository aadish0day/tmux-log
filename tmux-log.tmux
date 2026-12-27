#!/usr/bin/env bash

# TPM entrypoint for tmux-log.
# Reads @tmux-log-*-key options (set to "off" or "" to disable a binding)
# and installs optional @tmux-log-auto hooks for new windows/splits.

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

bind_cmd() {
    local key="$1" note="$2" cmd="$3"
    enabled_key "$key" || return 0
    tmux bind-key -N "$note" "$key" run-shell "$cmd" 2>/dev/null ||
        tmux bind-key "$key" run-shell "$cmd"
}

main() {
    local qtool
    qtool=$(sq "$TOOL")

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

    bind_cmd "$k_menu" "Logging menu" "${qtool} menu '#{pane_id}'"
    bind_cmd "$k_toggle" "Toggle pane logging" "${qtool} toggle '#{pane_id}'"
    bind_cmd "$k_window" "Log all panes in window" "${qtool} window '#{pane_id}'"
    bind_cmd "$k_tail" "Tail pane live log" "${qtool} tail '#{pane_id}'"
    bind_cmd "$k_screen" "Save pane screen capture" "${qtool} screen '#{pane_id}'"
    bind_cmd "$k_history" "Save pane scrollback history" "${qtool} history '#{pane_id}'"
    bind_cmd "$k_clear" "Clear pane scrollback history" "${qtool} clear '#{pane_id}'"

    if enabled_key "$k_label"; then
        tmux bind-key -N "Save labeled history snapshot" "$k_label" \
            command-prompt -p "Snapshot label:" "set-option -gq @tmux_log_label %%% ; run-shell \"${qtool} label '#{pane_id}'\"" 2>/dev/null ||
            tmux bind-key "$k_label" \
                command-prompt -p "Snapshot label:" "set-option -gq @tmux_log_label %%% ; run-shell \"${qtool} label '#{pane_id}'\""
    fi

    if enabled_key "$k_search"; then
        tmux bind-key -N "Search tmux logs" "$k_search" \
            display-popup -b rounded -w 90% -h 80% -E "${qtool} search '#{pane_id}'" 2>/dev/null ||
            tmux bind-key "$k_search" \
                display-popup -b rounded -w 90% -h 80% -E "${qtool} search '#{pane_id}'"
    fi

    # Optional per-session auto-logging for new windows/splits when @tmux-log-auto is 1.
    # Uses hook index [90] so existing user hooks are left untouched.
    tmux set-hook -g 'after-new-window[90]' "run-shell \"${qtool} _auto '#{pane_id}'\""
    tmux set-hook -g 'after-split-window[90]' "run-shell \"${qtool} _auto '#{pane_id}'\""
}

main
