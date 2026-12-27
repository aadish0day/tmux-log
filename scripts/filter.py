#!/usr/bin/env python3
"""Streaming terminal-aware filter for tmux pipe-pane logs.

Strips ANSI/CSI/OSC/DCS/Kitty/charset/DECKPAM (ESC=, ESC>) sequences and
applies real carriage returns (\\r), backspaces (\\x08), erase-line (K/J),
and basic cursor motion (C/D/G/P) with Unicode display-width awareness so
interactive zsh redraws and progress bars become clean, readable lines.
"""

import argparse
import codecs
from datetime import datetime
import re
import signal
import sys
import unicodedata

TOKEN_RE = re.compile(
    r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"   # OSC (titles, hyperlinks, etc.)
    r"|\x1bP[^\x1b]*\x1b\\"                # DCS
    r"|\x1b\[[?>=!]*[0-9;:]*[ -/]*[@-~]"   # CSI (colors, cursor, Kitty, sync, K/J/C/D/G/P)
    r"|\x1b[()][0-9A-Za-z]"                # Character set selection
    r"|\x1b[=>c78DEHMNOPVWXZ\\^_]"         # Single-char VT100 (ESC=, ESC>, etc.)
    r"|\r\n|\n|\r|\x08"                    # Line / cursor control
)

# Hold back an incomplete escape sequence split across read chunks.
PARTIAL_ESC_RE = re.compile(
    r"\x1b(?:\][^\x07\x1b]*|P[^\x1b]*|\[[?>=!]*[0-9;:]*[ -/]*|[()])?$"
)

# Opt-in secret redaction rules (applied only when --redact is passed).
REDACT_RULES = [
    (re.compile(r"(Authorization:\s*Bearer\s+)[A-Za-z0-9._~+/=-]+", re.I), r"\1[REDACTED]"),
    (re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"), "[REDACTED_AWS_KEY]"),
    (re.compile(r"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"), "[REDACTED_GH_TOKEN]"),
    (re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b"), "[REDACTED_API_KEY]"),
    (re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"), "[REDACTED_SLACK_TOKEN]"),
    (re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"), "[REDACTED_JWT]"),
    (re.compile(r"(?i)\b((?:password|passwd|pwd|secret|token|api[_-]?key)\s*[=:]\s*)(['\"]?)[^\s'\"&;]+(\2)"), r"\1\2[REDACTED]\3"),
]

# Sentinel placed in the second column of a double-width character.
_WIDE_CONT = "\x00"


def char_width(ch: str) -> int:
    if unicodedata.combining(ch):
        return 0
    if unicodedata.category(ch) in ("Cf", "Mn", "Me"):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def redact_line(line: str) -> str:
    for pattern, repl in REDACT_RULES:
        line = pattern.sub(repl, line)
    return line


class StreamFilter:
    def __init__(self, out, timestamps: bool = False, redact: bool = False):
        self.out = out
        self.timestamps = timestamps
        self.redact = redact
        self.buf = []
        self.col = 0
        self.pending = ""

    def _ensure_len(self, length: int) -> None:
        if len(self.buf) < length:
            self.buf.extend([" "] * (length - len(self.buf)))

    def _clear_wide_overlap(self, start: int, end: int) -> None:
        # If overwriting the second half of a wide char, blank its lead cell.
        if 0 < start < len(self.buf) and self.buf[start] == _WIDE_CONT:
            self.buf[start - 1] = " "
        # If overwriting the lead cell of a wide char, blank its trailing continuation.
        if end + 1 < len(self.buf) and self.buf[end + 1] == _WIDE_CONT:
            self.buf[end + 1] = " "

    def put(self, text: str) -> None:
        buf = self.buf
        col = self.col
        for ch in text:
            w = char_width(ch)
            if w == 0:
                # Attach combining mark to the preceding visible character cell.
                target = col - 1
                while target >= 0 and buf[target] == _WIDE_CONT:
                    target -= 1
                if target >= 0:
                    buf[target] += ch
                continue
            if w == 2:
                self._ensure_len(col + 2)
                self._clear_wide_overlap(col, col + 1)
                buf[col] = ch
                buf[col + 1] = _WIDE_CONT
                col += 2
            else:
                self._ensure_len(col + 1)
                self._clear_wide_overlap(col, col)
                buf[col] = ch
                col += 1
        self.col = col

    def flush_line(self) -> None:
        line = "".join(c for c in self.buf if c != _WIDE_CONT).rstrip()
        if line:
            if self.redact:
                line = redact_line(line)
            if self.timestamps:
                ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
                line = f"[{ts}] {line}"
            self.out.write(line + "\n")
            self.out.flush()
        self.buf.clear()
        self.col = 0

    def process(self, data: str, final: bool = False) -> None:
        data = self.pending + data
        self.pending = ""
        if not final:
            m = PARTIAL_ESC_RE.search(data)
            if m:
                self.pending = data[m.start():]
                data = data[:m.start()]

        pos = 0
        for m in TOKEN_RE.finditer(data):
            if m.start() > pos:
                self.put(data[pos:m.start()])
            tok = m.group(0)
            pos = m.end()

            if tok in ("\r\n", "\n"):
                self.flush_line()
            elif tok == "\r":
                self.col = 0
            elif tok == "\x08":
                if self.col > 0:
                    self.col -= 1
                    while self.col > 0 and self.col < len(self.buf) and self.buf[self.col] == _WIDE_CONT:
                        self.col -= 1
            elif tok.startswith("\x1b["):
                final_ch = tok[-1]
                param = tok[2:-1]
                if final_ch in ("K", "J") and param in ("", "0"):
                    if self.col > 0 and self.col < len(self.buf) and self.buf[self.col] == _WIDE_CONT:
                        self.buf[self.col - 1] = " "
                    del self.buf[self.col:]
                elif final_ch == "K" and param == "2":
                    self.buf.clear()
                    self.col = 0
                elif final_ch == "C" and param.isdigit():
                    self.col += int(param)
                    self._ensure_len(self.col)
                elif final_ch == "D" and param.isdigit():
                    self.col = max(0, self.col - int(param))
                elif final_ch == "G" and param.isdigit():
                    self.col = max(0, int(param) - 1)
                    self._ensure_len(self.col)
                elif final_ch == "P":
                    n = int(param) if param.isdigit() else 1
                    del self.buf[self.col:self.col + n]

        if pos < len(data):
            self.put(data[pos:])


def main() -> int:
    parser = argparse.ArgumentParser(description="Clean terminal output stream for tmux-log.")
    parser.add_argument("--timestamps", action="store_true", help="Prefix each line with [YYYY-MM-DD HH:MM:SS].")
    parser.add_argument("--redact", action="store_true", help="Mask common secret/token patterns.")
    args = parser.parse_args()

    flt = StreamFilter(sys.stdout, timestamps=args.timestamps, redact=args.redact)
    stopping = False

    def _stop(_signum, _frame):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    # Binary stdin avoids universal-newline conversion of standalone \r -> \n.
    stdin = sys.stdin.buffer
    decoder = codecs.getincrementaldecoder("utf-8")("replace")
    try:
        while not stopping:
            chunk = stdin.read1(4096) if hasattr(stdin, "read1") else stdin.read(4096)
            if not chunk:
                break
            flt.process(decoder.decode(chunk, final=False))
        tail = decoder.decode(b"", final=True)
        if tail or flt.pending:
            flt.process(tail, final=True)
        if flt.buf:
            flt.flush_line()
    except BrokenPipeError:
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
