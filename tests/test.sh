#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="$REPO_DIR/tmux-log.tmux"
TL="$REPO_DIR/scripts/tmux-log"
FILTER="$REPO_DIR/scripts/filter.py"

TMP_ROOT=$(mktemp -d)
SOCK="tmux-log-test-$$"
trap 'tmux -L "$SOCK" kill-server 2>/dev/null || true; rm -rf "$TMP_ROOT"' EXIT

pass() { printf '  [PASS] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; exit 1; }

echo "=== Syntax checks ==="
bash -n "$PLUGIN" "$TL"
python3 -m py_compile "$FILTER"
pass "bash -n and py_compile"

echo "=== 1. Plugin loads, binds keys, respects 'off' ==="
env -u TMUX -u TMUX_PANE tmux -L "$SOCK" -f /dev/null new-session -d -s main -x 100 -y 24
tmux -L "$SOCK" set -g @tmux-log-clear-key off
tmux -L "$SOCK" run-shell "$PLUGIN"
sleep 0.2
keys=$(tmux -L "$SOCK" list-keys -T prefix)
for k in M-l P M-w M-t M-p M-P M-S M-/; do
    printf '%s\n' "$keys" | grep -qE " ${k} " || fail "missing binding for $k"
done
! printf '%s\n' "$keys" | grep -qE " M-c " || fail "clear key should be disabled via 'off'"
pass "all default bindings installed and 'off' respected"

echo "=== 2. filter.py handles escapes, backspace, progress bar, split chunks ==="
out=$(python3 -c "
import io, sys
sys.path.insert(0, '$REPO_DIR/scripts')
from filter import StreamFilter
buf = io.StringIO()
f = StreamFilter(buf)
raw = (
    '\x1b[1m\x1b[7m%\x1b[27m\x1b[0m   \r \r\r\x1b[J\r\n'
    '\x1b]0;win\x07\x1b[?2004h\x1b[>4;2m\x1b[1;32m❯\x1b[0m \x1b='
    'l\x08ls\x08\x08\x1b[32ml\x1b[32ms\x1b[39m\x1b>\r\n'
    'p: 10%\rp: 50%\rp: 100% DONE\r\n'
    '\x1b[38;2;255;100;0mOK\x1b[0m\r\n'
)
# Feed 3 chars at a time to exercise split-escape carry-over
for i in range(0, len(raw), 3):
    f.process(raw[i:i+3])
f.process('', final=True)
if f.buf:
    f.flush_line()
print(buf.getvalue(), end='')
")
[ "$out" = $'❯ ls\np: 100% DONE\nOK' ] || fail "unexpected filter output: $(printf '%q' "$out")"
pass "filter.py spotless across split chunks"

echo "=== 3. @tmux-log-auto hooks (on for cybersec, off for normal) ==="
LOG_AUTO="$TMP_ROOT/auto logs#1"
p_off=$(tmux -L "$SOCK" display-message -t main:0.0 -p '#{pane_id}')
p_off2=$(tmux -L "$SOCK" split-window -h -t "$p_off" -P -F '#{pane_id}')
sleep 0.3
[ "$(tmux -L "$SOCK" display-message -t "$p_off2" -p '#{pane_pipe}')" = "0" ] || fail "auto-log fired when disabled"

p_on=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s sec-recon -x 100 -y 24)
tmux -L "$SOCK" set-option -t sec-recon "@logging-path" "$LOG_AUTO"
tmux -L "$SOCK" set-option -t sec-recon "@screen-capture-path" "$LOG_AUTO"
tmux -L "$SOCK" set-option -t sec-recon "@save-complete-history-path" "$LOG_AUTO"
tmux -L "$SOCK" set-option -t sec-recon "@tmux-log-auto" "1"
p_on_split=$(tmux -L "$SOCK" split-window -h -t "$p_on" -P -F '#{pane_id}')
p_on_win=$(tmux -L "$SOCK" new-window -t sec-recon -P -F '#{pane_id}')
sleep 0.4
[ "$(tmux -L "$SOCK" display-message -t "$p_on_split" -p '#{pane_pipe}')" = "1" ] || fail "auto-log missed split-window"
[ "$(tmux -L "$SOCK" display-message -t "$p_on_win" -p '#{pane_pipe}')" = "1" ] || fail "auto-log missed new-window"
[ "$(stat -c '%a' "$LOG_AUTO")" = "700" ] || fail "log dir perm not 700"
pass "auto-log fired only on @tmux-log-auto=1 session (dir 700, '#' & space safe)"

echo "=== 4. Live capture, permissions, idempotent start, collision suffix ==="
f_split=$(tmux -L "$SOCK" display-message -t "$p_on_split" -p '#{@tmux_log_file}')
tmux -L "$SOCK" send-keys -t "$p_on_split" 'printf "\033[32mFINDING_42\033[0m\n"' Enter
sleep 0.5
grep -q "FINDING_42" "$f_split" || fail "missing FINDING_42 in $f_split"
! grep -qE $'\x1b|\r|\x08' "$f_split" || fail "control byte leaked into $f_split"
[ "$(stat -c '%a' "$f_split")" = "600" ] || fail "log file perm not 600"
tmux -L "$SOCK" run-shell "$TL start '$p_on_split'"
[ "$(tmux -L "$SOCK" display-message -t "$p_on_split" -p '#{pane_pipe}')" = "1" ] || fail "double start toggled pipe OFF"
tmux -L "$SOCK" run-shell "$TL screen '$p_on_split'"
tmux -L "$SOCK" run-shell "$TL screen '$p_on_split'"
sleep 0.2
[ "$(find "$LOG_AUTO" -name 'tmux-screen-capture-*.log' | wc -l)" -eq 2 ] || fail "same-second collision suffix failed"
! ls -A "$LOG_AUTO"/.tmux-log.* >/dev/null 2>&1 || fail "temp file leaked"
pass "clean live log, mode 600, idempotent start, -2 suffix, atomic write"

echo "=== 5. Label sanitization, copy, compress, prune ==="
tmux -L "$SOCK" set-option -gq @tmux_log_label '../../$(id) before:exploit!'
tmux -L "$SOCK" run-shell "$TL label '$p_on_split'"
sleep 0.2
lbl=$(find "$LOG_AUTO" -name 'tmux-history-*-id-before-exploit.log' | head -n1)
[ -n "$lbl" ] && grep -q "FINDING_42" "$lbl" || fail "labeled snapshot failed"
tmux -L "$SOCK" run-shell "$TL copy '$p_on_split'"
tmux -L "$SOCK" save-buffer - | grep -q "FINDING_42" || fail "copy failed"
tmux -L "$SOCK" run-shell "$TL compress '$p_on_split'"
sleep 0.2
[ -f "$f_split" ] || fail "compress touched active live log"
[ -f "${lbl}.gz" ] || fail "compress skipped idle log"
old="$LOG_AUTO/tmux-old-0-0-20200101T000000.log"
echo "old" >"$old"; touch -d "30 days ago" "$old"
tmux -L "$SOCK" set-option -t sec-recon "@tmux-log-retain-days" "14"
tmux -L "$SOCK" set-option -t sec-recon "@tmux-log-retain-max" "1"
tmux -L "$SOCK" run-shell "$TL prune '$p_on_split'"
[ -f "$f_split" ] || fail "prune deleted active live log"
[ ! -e "$old" ] || fail "prune kept expired log"
pass "label, copy, compress, and prune all verified"

echo "=== 6. Rolling + output-only + stale-state-free toggle ==="
ROLL_DIR="$TMP_ROOT/rolling"
p_roll=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s roll -x 80 -y 24)
tmux -L "$SOCK" set-option -t roll "@logging-path" "$ROLL_DIR"
tmux -L "$SOCK" set-option -t roll "@save-complete-history-path" "$ROLL_DIR"
tmux -L "$SOCK" set-option -t roll "@tmux-log-rolling" "1"
tmux -L "$SOCK" set-option -t roll "@tmux-log-output-only" "1"
tmux -L "$SOCK" run-shell "$TL toggle '$p_roll'"
sleep 0.2
tmux -L "$SOCK" send-keys -t "$p_roll" 'echo ROLL_A' Enter
sleep 0.4
tmux -L "$SOCK" run-shell "$TL toggle '$p_roll'"
tmux -L "$SOCK" run-shell "$TL toggle '$p_roll'"
sleep 0.2
tmux -L "$SOCK" send-keys -t "$p_roll" 'echo ROLL_B' Enter
sleep 0.4
tmux -L "$SOCK" run-shell "$TL history '$p_roll'"
tmux -L "$SOCK" run-shell "$TL stop '$p_roll'"
rf="$ROLL_DIR/tmux-roll-session.log"
grep -q "ROLL_A" "$rf" && grep -q "ROLL_B" "$rf" || fail "rolling mode failed"
hf=$(find "$ROLL_DIR" -name 'tmux-history-roll-*.log' | head -n1)
grep -q '^ROLL_B$' "$hf" && ! grep -qE '^[[:space:]]*[#$%>❯]' "$hf" || fail "output-only failed"
tmux -L "$SOCK" kill-pane -t "$p_roll"
p_re=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s roll -x 80 -y 24)
tmux -L "$SOCK" set-option -t roll "@logging-path" "$ROLL_DIR"
tmux -L "$SOCK" run-shell "$TL toggle '$p_re'"
sleep 0.2
[ "$(tmux -L "$SOCK" display-message -t "$p_re" -p '#{pane_pipe}')" = "1" ] || fail "stale state broke recreated session"
pass "rolling, output-only, and kill/recreate toggle verified"

echo "=== 7. Real PTY popup menu (C-s M-l -> P) ==="
python3 - <<PYEOF
import os, pty, select, shutil, subprocess, tempfile, time
tmp = tempfile.mkdtemp()
sock = f"tmux-log-pty-{os.getpid()}"
env = {k: v for k, v in os.environ.items() if k not in ("TMUX", "TMUX_PANE")}
env["TERM"] = "xterm-256color"
subprocess.run(["tmux", "-L", sock, "-f", "/dev/null", "new-session", "-d", "-s", "m", "-x", "100", "-y", "30"], env=env, check=True)
subprocess.run(["tmux", "-L", sock, "set-option", "-g", "@logging-path", tmp], env=env, check=True)
subprocess.run(["tmux", "-L", sock, "run-shell", "$PLUGIN"], env=env, check=True)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe("tmux", ["tmux", "-L", sock, "attach-session", "-t", "m"], env)
time.sleep(0.5)
os.write(fd, b"\x02\x1bl")  # default prefix C-b + M-l
time.sleep(0.5)
out = b""
while select.select([fd], [], [], 0.1)[0]:
    try:
        chunk = os.read(fd, 8192)
        if not chunk:
            break
        out += chunk
    except OSError:
        break
assert b"Toggle live log" in out, "menu did not render"
os.write(fd, b"P")
time.sleep(0.5)
pipe = subprocess.check_output(["tmux", "-L", sock, "display-message", "-t", "%0", "-p", "#{pane_pipe}"], env=env, text=True).strip()
subprocess.run(["tmux", "-L", sock, "kill-server"], env=env, check=False)
os.close(fd)
shutil.rmtree(tmp)
assert pipe == "1", f"expected pane_pipe=1, got {pipe!r}"
PYEOF
pass "real PTY menu C-b M-l -> P started logging"

echo "ALL TESTS PASSED"
