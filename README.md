# tmux-log

Clean, private, self-contained pane logging for tmux.

Built for real interactive shells (zsh + starship + syntax highlighting, progress bars, colored security tools) where plain `pipe-pane` and basic `ansifilter` pipes still leave `=llsls>`, raw escapes, `\r` spam, and blank `PROMPT_SP` lines.

## Features

- **Clean live logs** — `scripts/filter.py` strips ANSI/CSI/OSC/DCS/Kitty/`ESC=`/`ESC>` sequences, applies real `\r`, `\x08`, `K`/`J`, and cursor moves, drops zsh `PROMPT_SP` padding, and handles escape sequences split across chunks (falls back to `ansifilter` → `sed` if `python3` is missing).
- **No stale toggle state** — checks tmux's live `#{pane_pipe}` instead of `@session_win_pane` options.
- **Private by default** — `umask 077`, log directories `chmod 700`, log files `0600`.
- **Safe paths & filenames** — handles spaces, single quotes, and `#` (doubled to `##`); sanitizes labels/sessions; adds `-2`/`-3` suffixes on same-second collisions; writes snapshots atomically.
- **Session-local overrides** — every option checks the session first, then global, then default (ideal for per-project engagement directories).
- **Optional auto-logging** — set `@tmux-log-auto 1` on a session to automatically log every new window and split pane (uses hook index `[90]`).
- **One-key popup menu** — `prefix + M-l` lists all actions.
- **Full toolset** — `toggle`, `window`, `tail`, `screen`, `history`, `label`, `search` (`rg`/`grep` + `fzf`), `copy`, `compress` (skips live logs), `prune` (manual, skips live logs), `clear`, `rolling` mode, and `output-only` snapshot mode.

## Install

### With [TPM](https://github.com/tmux-plugins/tpm)

```tmux
set -g @plugin 'aadish0day/tmux-log'
```

Press `prefix + I`.

### Manual

```bash
git clone https://github.com/aadish0day/tmux-log ~/.config/tmux/plugins/tmux-log
```

```tmux
run-shell ~/.config/tmux/plugins/tmux-log/tmux-log.tmux
```

### Status bar recording indicator (optional)

Zero-process native tmux format:

```tmux
set -g status-left '#S #{?#{==:#{pane_pipe},1},#[fg=#f38ba8,bold] REC ,}'
```

## Default Keybindings

All keybindings are customizable via `@tmux-log-*-key` (set any option to `off` or `""` to disable).

| Key (`prefix +`) | Option | Action |
|---|---|---|
| `M-l` | `@tmux-log-menu-key` | Open Logging menu |
| `P` | `@tmux-log-toggle-key` | Toggle live logging for current pane |
| `M-w` | `@tmux-log-window-key` | Start logging all panes in current window |
| `M-t` | `@tmux-log-tail-key` | Tail current pane's live log in a popup |
| `M-p` | `@tmux-log-screen-key` | Save visible screen capture |
| `M-P` | `@tmux-log-history-key` | Save full scrollback history |
| `M-S` | `@tmux-log-label-key` | Prompt for label and save history snapshot |
| `M-/` | `@tmux-log-search-key` | Search active log directory with `fzf` |
| `M-c` | `@tmux-log-clear-key` | Clear current pane's scrollback |

## Options

| Option | Default | Meaning |
|---|---|---|
| `@logging-path` | `$HOME/logs/tmux` | Directory for live logs (and search/copy/compress/prune) |
| `@screen-capture-path` | `$HOME/logs/tmux` | Directory for screen captures |
| `@save-complete-history-path` | `$HOME/logs/tmux` | Directory for full/labeled history snapshots |
| `@tmux-log-auto` | `0` | `1` auto-starts logging on new windows/splits in that session |
| `@tmux-log-rolling` | `0` | `1` appends live logs to `tmux-<session>-session.log` |
| `@tmux-log-output-only` | `0` | `1` drops prompt lines from saved snapshots |
| `@tmux-log-prompt-pattern` | `^[[:space:]]*[#$%>❯]` | Extended regex for prompt lines in `output-only` mode |
| `@tmux-log-retain-days` | `0` | Manual `prune`: delete uncompressed idle logs older than N days |
| `@tmux-log-retain-max` | `0` | Manual `prune`: keep only N newest idle logs |

## Per-Project Engagement Example

```bash
tmux set-option -t "$SESSION" "@logging-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@screen-capture-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@save-complete-history-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@tmux-log-auto" 1
```

## Dependencies

- `tmux` 3.2+ (popups, `%%%` prompts, `display-message -d`)
- `python3` (recommended, for `scripts/filter.py`; falls back to `ansifilter` → `sed`)
- Optional: `fzf` + `rg` (or `grep`) for `search`, `gzip` for `compress`, `wl-copy`/`xclip` for `copy`

## Testing

```bash
bash tests/test.sh
```

## License

[MIT](LICENSE)
