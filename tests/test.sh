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

echo "=== 1. Plugin loads, binds keys, respects 'off', guards existing bindings ==="
env -u TMUX -u TMUX_PANE tmux -L "$SOCK" -f /dev/null new-session -d -s main -x 100 -y 24
tmux -L "$SOCK" set -g @tmux-log-clear-key off
# Bind M-w to something unrelated BEFORE loading the plugin — must NOT be clobbered!
tmux -L "$SOCK" bind-key M-w display-message "user-custom-binding"
tmux -L "$SOCK" run-shell "$PLUGIN"
sleep 0.2
keys=$(tmux -L "$SOCK" list-keys -T prefix)
for k in M-l P M-t M-p M-P M-S M-/; do
    printf '%s\n' "$keys" | grep -qE " ${k} " || fail "missing binding for $k"
done
! printf '%s\n' "$keys" | grep -qE " M-c " || fail "clear key should be disabled via 'off'"
printf '%s\n' "$keys" | grep -q "user-custom-binding" || fail "plugin clobbered existing M-w binding"
skipped=$(tmux -L "$SOCK" show-option -gqv @tmux_log_skipped_keys)
[ "$skipped" = "M-w" ] || fail "expected @tmux_log_skipped_keys=M-w, got '$skipped'"
pass "bindings installed, 'off' respected, and conflict M-w preserved"

echo "=== 2. filter.py: escapes, backspace, progress bar, split chunks, timestamps, redaction, wide Unicode ==="
python3 - "$REPO_DIR/scripts" <<'PYEOF'
import io, re, sys
sys.path.insert(0, sys.argv[1])
from filter import StreamFilter

# Basic + split-chunk escape handling + PROMPT_SP + DECKPAM + backspace + progress bar
buf = io.StringIO()
f = StreamFilter(buf)
raw = (
    "\x1b[1m\x1b[7m%\x1b[27m\x1b[0m   \r \r\r\x1b[J\r\n"
    "\x1b]0;win\x07\x1b[?2004h\x1b[>4;2m\x1b[1;32m❯\x1b[0m \x1b="
    "l\x08ls\x08\x08\x1b[32ml\x1b[32ms\x1b[39m\x1b>\r\n"
    "p: 10%\rp: 50%\rp: 100% DONE\r\n"
    "\x1b[38;2;255;100;0mOK\x1b[0m\r\n"
)
for i in range(0, len(raw), 3):
    f.process(raw[i:i + 3])
f.process("", final=True)
if f.buf:
    f.flush_line()
assert buf.getvalue() == "❯ ls\np: 100% DONE\nOK\n", repr(buf.getvalue())

# Wide CJK (width 2) overwrite + combining mark (width 0)
buf_u = io.StringIO()
fu = StreamFilter(buf_u)
fu.process("中a\x1b[3DX\r\n")     # 中(0..1) a(2), left 3 -> col 0, overwrite 中 with X -> "X a"
fu.process("e\u0301\r\n")         # combining acute accent attached to 'e'
assert buf_u.getvalue() == "X a\ne\u0301\n", repr(buf_u.getvalue())

# Omitted VT100 params (\x1b[D, \x1b[C), CSI 1K, CSI X, CSI P on wide char
buf_csi = io.StringIO()
fc = StreamFilter(buf_csi)
fc.process("abcd\x1b[D\x1b[DZ\r\n")       # abZd
fc.process("hello\x1b[2D\x1b[1K!\r\n")    # col 3 erased 0..3 -> "   !o"
fc.process("abcdef\x1b[4G\x1b[2X\r\n")    # "abc  f"
fc.process("中a\x1b[2G\x1b[P\r\n")        # 1-indexed col 2 = 2nd half of 中 -> " a"
assert buf_csi.getvalue() == "abZd\n   !o\nabc  f\n a\n", repr(buf_csi.getvalue())

# Runaway unterminated OSC (>4096 bytes) must NOT stall filter forever
buf_osc = io.StringIO()
fo = StreamFilter(buf_osc)
fo.process("\x1b]" + "A" * 5000)
fo.process("AFTER_RUNAWAY\n")
assert "AFTER_RUNAWAY\n" in buf_osc.getvalue(), repr(buf_osc.getvalue())

# collapse_blanks keeps at most 1 blank line between output blocks (still drops leading PROMPT_SP)
buf_cb = io.StringIO()
fcb = StreamFilter(buf_cb, collapse_blanks=True)
fcb.process("   \n\nHOST1\n\n\n\nHOST2\n")
assert buf_cb.getvalue() == "HOST1\n\nHOST2\n", repr(buf_cb.getvalue())

# Timestamps + secret redaction (including quoted spaces, Basic auth, env var prefixes)
buf_s = io.StringIO()
fs = StreamFilter(buf_s, timestamps=True, redact=True)
fs.process(
    "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijk123456\n"
    "Authorization: Basic dXNlcjpwYXNz\n"
    "AWS=AKIAIOSFODNN7EXAMPLE\n"
    "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY\n"
    "GH=ghp_1234567890abcdefghij1234\n"
    'password="my secret pass"\n'
    "DB_PASSWORD=topsecret\n"
)
lines = buf_s.getvalue().splitlines()
assert len(lines) == 7, lines
for ln in lines:
    assert re.match(r"^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] ", ln), ln
for leaked in ("eyJhbGci", "dXNlcjpwYXNz", "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI", "ghp_1234567890", "my secret pass", "topsecret"):
    assert leaked not in buf_s.getvalue(), f"leaked {leaked!r} in {buf_s.getvalue()!r}"
assert '"[REDACTED]"' in lines[5], lines[5]
PYEOF
pass "filter.py verified (splits, unicode, CSI, OSC cap, collapse_blanks, timestamps, redaction)"

echo "=== 3. @tmux-log-auto and @tmux-log-auto-pattern hooks ==="
LOG_AUTO="$TMP_ROOT/auto logs#1"
p_off=$(tmux -L "$SOCK" display-message -t main:0.0 -p '#{pane_id}')
p_off2=$(tmux -L "$SOCK" split-window -h -t "$p_off" -P -F '#{pane_id}')
sleep 0.3
[ "$(tmux -L "$SOCK" display-message -t "$p_off2" -p '#{pane_pipe}')" = "0" ] || fail "auto-log fired on normal session"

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

# Pattern-based auto-log on a brand-new session without per-session @tmux-log-auto
PAT_DIR="$TMP_ROOT/pat_logs"
tmux -L "$SOCK" set-option -g "@logging-path" "$PAT_DIR"
tmux -L "$SOCK" set-option -g "@tmux-log-auto-pattern" "*-recon|*-exploit"
p_pat=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s htb-exploit -x 100 -y 24)
sleep 0.4
[ "$(tmux -L "$SOCK" display-message -t "$p_pat" -p '#{pane_pipe}')" = "1" ] || fail "auto-log-pattern missed new matching session"
tmux -L "$SOCK" set-option -gu "@tmux-log-auto-pattern"
pass "auto-log and auto-log-pattern verified (dir 700, '#' & space safe)"

echo "=== 4. Header/footer banners, timestamps, redaction, idempotent start, collision suffix ==="
f_split=$(tmux -L "$SOCK" display-message -t "$p_on_split" -p '#{@tmux_log_file}')
grep -q '^=== tmux-log started | .* | session=sec-recon | ' "$f_split" || fail "missing start banner in $f_split"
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
# Verify end banner on stop (written by filter.py on EOF/SIGTERM, strictly after last line)
tmux -L "$SOCK" run-shell "$TL stop '$p_on_win'"
sleep 0.2
f_win=$(find "$LOG_AUTO" -name 'tmux-sec-recon-1-0-*.log' | head -n1)
if [ -z "$f_win" ] || ! tail -n 1 "$f_win" | grep -q '^=== tmux-log ended | '; then fail "missing trailing end banner in $f_win"; fi

# Verify live --timestamps and --redact options through tmux-log
TS_DIR="$TMP_ROOT/ts_logs"
p_ts=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s ts-box -x 100 -y 24)
tmux -L "$SOCK" set-option -t ts-box "@logging-path" "$TS_DIR"
tmux -L "$SOCK" set-option -t ts-box "@tmux-log-timestamps" "1"
tmux -L "$SOCK" set-option -t ts-box "@tmux-log-redact" "1"
tmux -L "$SOCK" run-shell "$TL start '$p_ts'"
f_ts=$(tmux -L "$SOCK" display-message -t "$p_ts" -p '#{@tmux_log_file}')
tmux -L "$SOCK" send-keys -t "$p_ts" 'echo "token=myverysecretval"' Enter
sleep 0.5
grep -qE '^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\] .*\[REDACTED\]' "$f_ts" || fail "live timestamps/redaction failed: $(cat "$f_ts")"
! grep -q 'myverysecretval' "$f_ts" || fail "secret leaked!"
tmux -L "$SOCK" run-shell "$TL stop '$p_ts'"
pass "banners, live timestamps/redaction, mode 600, idempotent start, -2 suffix, atomic write"

echo "=== 5. session action, preview helper, color snapshot ==="
SESS_DIR="$TMP_ROOT/sess_logs"
p_s1=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s multi -x 80 -y 24)
p_s2=$(tmux -L "$SOCK" new-window -t multi -P -F '#{pane_id}')
tmux -L "$SOCK" set-option -t multi "@logging-path" "$SESS_DIR"
tmux -L "$SOCK" set-option -t multi "@save-complete-history-path" "$SESS_DIR"
tmux -L "$SOCK" run-shell "$TL session '$p_s1'"
sleep 0.3
[ "$(tmux -L "$SOCK" display-message -t "$p_s1" -p '#{pane_pipe}')" = "1" ] || fail "session action missed pane 1"
[ "$(tmux -L "$SOCK" display-message -t "$p_s2" -p '#{pane_pipe}')" = "1" ] || fail "session action missed window 2"
tmux -L "$SOCK" send-keys -t "$p_s1" 'printf "\033[31mCOLOR_MARK\033[0m\n"' Enter
sleep 0.5
tmux -L "$SOCK" set-option -t multi "@tmux-log-color" "1"
tmux -L "$SOCK" run-shell "$TL history '$p_s1'"
sleep 0.2
cfile=$(find "$SESS_DIR" -name 'tmux-history-multi-*.log' | head -n1)
grep -q $'\x1b\[31mCOLOR_MARK' "$cfile" || fail "color snapshot did not preserve SGR escape"
prev=$("$TL" _preview "${cfile}:2:COLOR_MARK")
printf '%s\n' "$prev" | grep -q '^>     2 |' || fail "preview helper output unexpected: $prev"
pass "session action, _preview helper, and @tmux-log-color=1 verified"

echo "=== 6. Label sanitization, copy, compress, .log.gz search/preview, ':' paths, multi-dir, tilde, prune ==="
# shellcheck disable=SC2016
tmux -L "$SOCK" set-option -gq @tmux_log_label '../../$(id) before:exploit!'
tmux -L "$SOCK" run-shell "$TL label '$p_on_split'"
sleep 0.2
lbl=$(find "$LOG_AUTO" -name 'tmux-history-*-id-before-exploit.log' | head -n1)
if [ -z "$lbl" ] || ! grep -q "FINDING_42" "$lbl"; then fail "labeled snapshot failed"; fi
tmux -L "$SOCK" run-shell "$TL copy '$p_on_split'"
tmux -L "$SOCK" save-buffer - | grep -q "FINDING_42" || fail "copy failed"
tmux -L "$SOCK" run-shell "$TL compress '$p_on_split'"
sleep 0.2
[ -f "$f_split" ] || fail "compress touched active live log"
[ -f "${lbl}.gz" ] || fail "compress skipped idle log"

# Verify _preview works on compressed .log.gz files AND paths containing ':'
prev_gz=$("$TL" _preview "${lbl}.gz:1:FINDING_42")
printf '%s\n' "$prev_gz" | grep -q '^>     1 |' || fail "gz preview failed: $prev_gz"
COLON_DIR="$TMP_ROOT/a:b"
mkdir -p "$COLON_DIR"
c_log="$COLON_DIR/tmux-colon-1-1-20261227T120000.log"
printf 'first line\n12:34:56 COLON_HIT\nthird line\n' >"$c_log"
prev_col=$("$TL" _preview "${c_log}:2:12:34:56 COLON_HIT")
printf '%s\n' "$prev_col" | grep -q '^>     2 | 12:34:56 COLON_HIT' || fail "colon path preview failed: $prev_col"

# Verify '~/' expansion does not create literal '~' directory in cwd
HOME_SUB="$TMP_ROOT/fakehome"
mkdir -p "$HOME_SUB"
p_tilde=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s tilde -x 80 -y 24)
# shellcheck disable=SC2088
tmux -L "$SOCK" set-option -t tilde "@logging-path" "~/tlog_test"
# shellcheck disable=SC2088
tmux -L "$SOCK" set-option -t tilde "@screen-capture-path" "~/tlog_test"
HOME="$HOME_SUB" tmux -L "$SOCK" run-shell "HOME='$HOME_SUB' '$TL' screen '$p_tilde'"
[ -d "$HOME_SUB/tlog_test" ] || fail "tilde path did not expand into HOME"
[ ! -d "$PWD/~" ] || fail "literal ~ directory created in cwd!"

# Verify multi-dir compress covers separate @screen-capture-path
SNAP_DIR="$TMP_ROOT/sep_snaps"
mkdir -p "$SNAP_DIR"
tmux -L "$SOCK" set-option -t sec-recon "@screen-capture-path" "$SNAP_DIR"
tmux -L "$SOCK" run-shell "$TL screen '$p_on_split'"
tmux -L "$SOCK" run-shell "$TL compress '$p_on_split'"
[ "$(find "$SNAP_DIR" -name '*.log.gz' | wc -l)" -eq 1 ] || fail "multi-dir compress missed separate @screen-capture-path"

old="$LOG_AUTO/tmux-old-0-0-20200101T000000.log"
echo "old" >"$old"; touch -d "30 days ago" "$old"
tmux -L "$SOCK" set-option -t sec-recon "@tmux-log-retain-days" "14"
tmux -L "$SOCK" set-option -t sec-recon "@tmux-log-retain-max" "1"
tmux -L "$SOCK" run-shell "$TL prune '$p_on_split'"
[ -f "$f_split" ] || fail "prune deleted active live log"
[ ! -e "$old" ] || fail "prune kept expired log"
pass "label, copy, compress, .log.gz & ':' preview, '~/' expand, multi-dir, and prune verified"

echo "=== 7. Rolling + output-only + stale-state-free toggle ==="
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
grep -q "ROLL_A" "$rf" || fail "rolling mode missing ROLL_A"
grep -q "ROLL_B" "$rf" || fail "rolling mode missing ROLL_B"
hf=$(find "$ROLL_DIR" -name 'tmux-history-roll-*.log' | head -n1)
grep -q '^ROLL_B$' "$hf" || fail "output-only missing ROLL_B"
! grep -qE '^[[:space:]]*[#$%>❯]' "$hf" || fail "output-only kept prompt line"
tmux -L "$SOCK" kill-pane -t "$p_roll"
p_re=$(env -u TMUX -u TMUX_PANE tmux -L "$SOCK" new-session -d -P -F '#{pane_id}' -s roll -x 80 -y 24)
tmux -L "$SOCK" set-option -t roll "@logging-path" "$ROLL_DIR"
tmux -L "$SOCK" run-shell "$TL toggle '$p_re'"
sleep 0.2
[ "$(tmux -L "$SOCK" display-message -t "$p_re" -p '#{pane_pipe}')" = "1" ] || fail "stale state broke recreated session"
pass "rolling, output-only, and kill/recreate toggle verified"

echo "=== 8. Stateful UI: menu (C-b M-l -> P), status, toggle-opt, stop-session ==="
python3 - <<PYEOF
import fcntl, os, pty, select, shutil, struct, subprocess, tempfile, termios, time
tmp = tempfile.mkdtemp()
sock = f"tmux-log-pty-{os.getpid()}"
env = {k: v for k, v in os.environ.items() if k not in ("TMUX", "TMUX_PANE")}
env["TERM"] = "xterm-256color"
subprocess.run(["tmux", "-L", sock, "-f", "/dev/null", "new-session", "-d", "-s", "m", "-x", "100", "-y", "35"], env=env, check=True)
subprocess.run(["tmux", "-L", sock, "set-option", "-g", "@logging-path", tmp], env=env, check=True)
subprocess.run(["tmux", "-L", sock, "run-shell", "$PLUGIN"], env=env, check=True)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe("tmux", ["tmux", "-L", sock, "attach-session", "-t", "m"], env)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 35, 100, 0, 0))
def drain(dur=0.45):
    time.sleep(dur)
    out = b""
    while select.select([fd], [], [], 0.1)[0]:
        try:
            chunk = os.read(fd, 8192)
            if not chunk:
                break
            out += chunk
        except OSError:
            break
    return out
time.sleep(0.5)
os.write(fd, b"\x02\x1bl")
out_off = drain()
assert "Start live log".encode() in out_off and b"Log whole session" in out_off and b"Timestamps" in out_off, f"off menu bad: {out_off[-400:]!r}"
os.write(fd, b"P")
time.sleep(0.5)
pipe = subprocess.check_output(["tmux", "-L", sock, "display-message", "-t", "%0", "-p", "#{pane_pipe}"], env=env, text=True).strip()
assert pipe == "1", f"expected pane_pipe=1, got {pipe!r}"

# Open menu again while recording -> must show Stop live log and active filename
os.write(fd, b"\x02\x1bl")
out_on = drain()
assert "Stop live log".encode() in out_on and b"tmux-m-" in out_on and b"REC" in out_on, f"on menu bad: {out_on[-400:]!r}"
os.write(fd, b"\x1b")  # close menu
time.sleep(0.2)

# Verify status, toggle-opt, and stop-session
st = subprocess.check_output(["$TL", "status", "%0"], env={**env, "TMUX": subprocess.check_output(["tmux", "-L", sock, "display-message", "-p", "#{socket_path},#{pid},0"], env=env, text=True).strip()}, text=True)
assert "RECORDING" in st and "tmux-m-" in st, st
subprocess.run(["$TL", "toggle-opt", "%0", "timestamps"], env={**env, "TMUX": subprocess.check_output(["tmux", "-L", sock, "display-message", "-p", "#{socket_path},#{pid},0"], env=env, text=True).strip()}, check=True)
ts_val = subprocess.check_output(["tmux", "-L", sock, "show-option", "-t", "m", "-qv", "@tmux-log-timestamps"], env=env, text=True).strip()
assert ts_val == "1", ts_val
subprocess.run(["$TL", "stop-session", "%0"], env={**env, "TMUX": subprocess.check_output(["tmux", "-L", sock, "display-message", "-p", "#{socket_path},#{pid},0"], env=env, text=True).strip()}, check=True)
pipe2 = subprocess.check_output(["tmux", "-L", sock, "display-message", "-t", "%0", "-p", "#{pane_pipe}"], env=env, text=True).strip()
assert pipe2 == "0", f"expected pane_pipe=0 after stop-session, got {pipe2!r}"

subprocess.run(["tmux", "-L", sock, "kill-server"], env=env, check=False)
os.close(fd)
shutil.rmtree(tmp)
PYEOF
pass "stateful UI menu (OFF/ON), status, toggle-opt, and stop-session verified"

echo "ALL TESTS PASSED"
