# tmux-log

[![ci](https://github.com/aadish0day/tmux-log/actions/workflows/ci.yml/badge.svg)](https://github.com/aadish0day/tmux-log/actions/workflows/ci.yml)
[![license](https://img.shields.io/github/license/aadish0day/tmux-log)](LICENSE)

Clean, private, self-contained pane logging for tmux.

Built for real interactive shells (zsh + starship + syntax highlighting, progress bars, colored security tools) where plain `pipe-pane` and basic `ansifilter` pipes still leave `=llsls>`, raw escapes, `\r` spam, and blank `PROMPT_SP` lines:

```text
# plain pipe-pane + ansifilter
❯ =llsls>
progress: 10%
progress: 50%
progress: 100% DONE

# tmux-log
=== tmux-log started | 2026-12-27T11:42:00+05:30 | session=box-recon | pane=1.1 | cwd=~/cybersec/box/recon ===
❯ ls
progress: 100% DONE
```

## Features

- **Clean live logs** — `scripts/filter.py` strips ANSI/CSI/OSC/DCS/Kitty/`ESC=`/`ESC>` sequences, applies real `\r`, `\x08`, `K`/`J`, and cursor moves with Unicode display-width handling, drops zsh `PROMPT_SP` padding, and carries incomplete escapes across read chunks (falls back to `ansifilter` → `sed` if `python3` is missing).
- **Start / end banners** — records timestamp, session, window.pane, and cwd when logging starts and closes with an end marker on stop (`@tmux-log-banner`).
- **Opt-in timestamps & secret redaction** — `@tmux-log-timestamps 1` prefixes every flushed line with `[YYYY-MM-DD HH:MM:SS]`; `@tmux-log-redact 1` masks Bearer tokens, JWTs, AWS/GitHub/API/Slack keys, and `password=/token=/secret=` assignments.
- **No stale toggle state** — checks tmux's live `#{pane_pipe}` instead of `@session_win_pane` options.
- **Private by default** — `umask 077`, log directories `chmod 700`, log files `0600`.
- **Safe paths & filenames** — handles spaces, single quotes, and `#` (doubled to `##`); sanitizes labels/sessions; adds `-2`/`-3` suffixes on same-second collisions; writes snapshots atomically; portable `mtime` (GNU `stat`, BSD `stat`, `python3` fallback).
- **Key-conflict guard** — never overwrites an existing unrelated prefix binding; skipped keys are stored in `@tmux_log_skipped_keys`.
- **Session-local overrides** — every option checks the session first, then global, then default.
- **Auto-logging** — `@tmux-log-auto 1` per session or global `@tmux-log-auto-pattern '*-recon|*-exploit'` automatically logs new sessions, windows, and split panes (hooks at index `[90]`).
- **One-key popup menu** — `prefix + M-l` lists all actions.
- **Search with context preview** — `prefix + M-/` runs `rg -z`/`grep`+`zgrep` + `fzf --preview` across both `.log` and `.log.gz` files (even across separate snapshot dirs or paths with `:`), shows ±5 lines around each match, and opens it at the exact line in `${PAGER:-less}` (including `PAGER="less -FRX"`).
- **Full toolset** — `toggle`, `window`, `session`, `tail`, `screen`, `history`, `label`, `search`, `copy`, `compress` (skips live logs), `prune` (manual, skips live logs), `clear`, `rolling`, `output-only`, and `color` snapshot modes.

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

Zero-process native tmux format (note: do **not** put an unescaped comma inside `#{?...}` — use `#[fg=#f38ba8]#[bold]` instead of `#[fg=#f38ba8,bold]`, or tmux silently drops `REC`!):

```tmux
set -g status-left-length 80
set -g status-left '#S #{?#{==:#{pane_pipe},1},#[fg=#f38ba8]#[bold]⏺ REC ,}'
```

## Default Keybindings

All keybindings are customizable via `@tmux-log-*-key` (set any option to `off` or `""` to disable).

| Key (`prefix +`) | Option | Action |
|---|---|---|
| `M-l` | `@tmux-log-menu-key` | Open Logging menu (includes `session`, `copy`, `compress`, `prune`) |
| `P` | `@tmux-log-toggle-key` | Toggle live logging for current pane |
| `M-w` | `@tmux-log-window-key` | Start logging all panes in current window |
| `M-t` | `@tmux-log-tail-key` | Tail current pane's live log in a popup |
| `M-p` | `@tmux-log-screen-key` | Save visible screen capture |
| `M-P` | `@tmux-log-history-key` | Save full scrollback history |
| `M-S` | `@tmux-log-label-key` | Prompt for label and save history snapshot |
| `M-/` | `@tmux-log-search-key` | Search active log directory with `fzf` + preview |
| `M-c` | `@tmux-log-clear-key` | Clear current pane's scrollback |

## Options

| Option | Default | Meaning |
|---|---|---|
| `@logging-path` | `$HOME/logs/tmux` | Directory for live logs (and search/copy/compress/prune) |
| `@screen-capture-path` | `$HOME/logs/tmux` | Directory for screen captures |
| `@save-complete-history-path` | `$HOME/logs/tmux` | Directory for full/labeled history snapshots |
| `@tmux-log-banner` | `1` | `1` writes start/end metadata banners to live logs |
| `@tmux-log-timestamps` | `0` | `1` prefixes each live log line with `[YYYY-MM-DD HH:MM:SS]` |
| `@tmux-log-redact` | `0` | `1` masks common secret/token patterns (incl. quoted passwords & Basic auth) |
| `@tmux-log-collapse-blanks` | `0` | `1` keeps a single blank line between output blocks |
| `@tmux-log-auto` | `0` | `1` auto-starts logging on new windows/splits in that session |
| `@tmux-log-auto-pattern` | empty | `\|`-separated globs (e.g. `*-recon\|*-exploit`) to auto-log matching sessions |
| `@tmux-log-rolling` | `0` | `1` appends live logs to `tmux-<session>-session.log` |
| `@tmux-log-output-only` | `0` | `1` drops prompt lines from saved snapshots |
| `@tmux-log-color` | `0` | `1` preserves ANSI colors (`capture-pane -e`) in saved snapshots |
| `@tmux-log-prompt-pattern` | `^[[:space:]]*[#$%>❯]` | Extended regex for prompt lines in `output-only` mode |
| `@tmux-log-retain-days` | `0` | Manual `prune`: delete uncompressed idle logs older than N days |
| `@tmux-log-retain-max` | `0` | Manual `prune`: keep only N newest idle logs |

## Per-Project Engagement Example

```bash
tmux set-option -t "$SESSION" "@logging-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@screen-capture-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@save-complete-history-path" "$LOG_DIR"
tmux set-option -t "$SESSION" "@tmux-log-auto" 1
tmux set-option -t "$SESSION" "@tmux-log-timestamps" 1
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
