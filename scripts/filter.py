#!/usr/bin/env python3
"""Streaming terminal-aware filter for tmux pipe-pane logs.

Strips ANSI/CSI/OSC/DCS/Kitty/charset/DECKPAM (ESC=, ESC>) sequences and
applies real carriage returns (\\r), backspaces (\\x08), erase-line (K/J),
and basic cursor motion (C/D/G/P) so interactive zsh redraws and progress
bars become clean, readable lines.
"""

import codecs
import re
import signal
import sys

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


class StreamFilter:
    def __init__(self, out):
        self.out = out
        self.buf = []
        self.col = 0
        self.pending = ""

    def put(self, text: str) -> None:
        buf = self.buf
        col = self.col
        for ch in text:
            if col < len(buf):
                buf[col] = ch
            else:
                buf.append(ch)
            col += 1
        self.col = col

    def flush_line(self) -> None:
        line = "".join(self.buf).rstrip()
        if line:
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
            elif tok.startswith("\x1b["):
                final_ch = tok[-1]
                param = tok[2:-1]
                if final_ch in ("K", "J") and param in ("", "0"):
                    del self.buf[self.col:]
                elif final_ch == "K" and param == "2":
                    self.buf.clear()
                    self.col = 0
                elif final_ch == "C" and param.isdigit():
                    self.col += int(param)
                    if len(self.buf) < self.col:
                        self.buf.extend([" "] * (self.col - len(self.buf)))
                elif final_ch == "D" and param.isdigit():
                    self.col = max(0, self.col - int(param))
                elif final_ch == "G" and param.isdigit():
                    self.col = max(0, int(param) - 1)
                    if len(self.buf) < self.col:
                        self.buf.extend([" "] * (self.col - len(self.buf)))
                elif final_ch == "P":
                    n = int(param) if param.isdigit() else 1
                    del self.buf[self.col:self.col + n]

        if pos < len(data):
            self.put(data[pos:])


def main() -> int:
    flt = StreamFilter(sys.stdout)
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
