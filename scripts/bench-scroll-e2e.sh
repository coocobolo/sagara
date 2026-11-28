#!/usr/bin/env python3
"""End-to-end PTY + terminal scrolling benchmark without Linux n_tty ONLCR overhead.

Run inside a live terminal window (Sagara, Alacritty, Foot, Ghostty, Kitty, etc.):
    scripts/bench-scroll-e2e.sh [--samples 20] [--mib 1] [--filter NAME]

Temporarily disables ONLCR (and ICANON/ECHO for DSR sync) on the controlling
TTY, restoring original termios unconditionally on exit. Payloads emit '\\r\\n'
directly (or CSI SU) so Linux n_tty does not spend ~180 ms/MiB expanding '\\n'
to '\\r\\n'. Each sample ends with a DSR (CSI 6 n) barrier so timing includes
full terminal processing, not just kernel PTY buffering.
"""

import argparse
import math
import os
import select
import shutil
import signal
import sys
import termios
import time


def write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    off = 0
    total = len(view)
    while off < total:
        n = os.write(fd, view[off : off + 65536])
        off += n


def wait_dsr(fd: int, timeout_s: float = 5.0) -> None:
    """Send CSI 6 n (CPR) and wait until the terminal replies with '...R'."""
    os.write(fd, b"\x1b[6n")
    deadline = time.monotonic() + timeout_s
    buf = bytearray()
    while True:
        rem = deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError("timed out waiting for DSR (CSI 6 n) reply")
        r, _, _ = select.select([fd], [], [], rem)
        if not r:
            continue
        chunk = os.read(fd, 64)
        if not chunk:
            raise EOFError("TTY closed while waiting for DSR reply")
        buf.extend(chunk)
        if b"R" in buf:
            return


def build_payload(kind: str, nbytes: int, cols: int) -> bytes:
    if kind == "short":
        unit = b"y\r\n"
    elif kind == "full":
        line_len = max(cols, 4)
        unit = (b"A" * (line_len - 2)) + b"\r\n"
    elif kind == "csi_su":
        unit = b"\x1b[1S"
    else:
        raise ValueError(f"unknown payload kind: {kind}")
    reps = max(1, nbytes // len(unit))
    return unit * reps


def percentile(sorted_vals: list[float], p: float) -> float:
    if not sorted_vals:
        return 0.0
    idx = min(len(sorted_vals) - 1, int(math.ceil(p * len(sorted_vals))) - 1)
    return sorted_vals[max(0, idx)]


def main() -> int:
    parser = argparse.ArgumentParser(description="ONLCR-free end-to-end terminal scrolling benchmark")
    parser.add_argument("--samples", type=int, default=20, help="Samples per case (default: 20)")
    parser.add_argument("--warmup", type=int, default=2, help="Warmup samples per case (default: 2)")
    parser.add_argument("--mib", type=float, default=1.0, help="Payload size in MiB per sample (default: 1.0)")
    parser.add_argument("--filter", type=str, default="", help="Only run cases containing this substring")
    args = parser.parse_args()

    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        print("error: run bench-scroll-e2e.sh interactively inside a terminal window", file=sys.stderr)
        return 1

    fd = sys.stdin.fileno()
    out_fd = sys.stdout.fileno()
    size = shutil.get_terminal_size((80, 24))
    cols, rows = size.columns, size.lines
    nbytes = int(args.mib * 1024 * 1024)

    small_top = max(1, rows - 4)
    cases = [
        ("scrolling", 1, rows, "short"),
        ("scrolling_bottom_region", 2, rows, "short"),
        ("scrolling_top_region", 1, max(2, rows - 1), "short"),
        ("scrolling_bottom_small_region", small_top, rows, "short"),
        ("scrolling_top_small_region", 1, min(rows, 5), "short"),
        ("scrolling_fullscreen", 1, rows, "full"),
        ("scrolling_csi_su", 1, rows, "csi_su"),
    ]
    if args.filter:
        cases = [c for c in cases if args.filter in c[0]]
    if not cases:
        print(f"error: no cases match filter {args.filter!r}", file=sys.stderr)
        return 1

    orig_termios = termios.tcgetattr(fd)
    results = []

    def restore_tty(*_args) -> None:
        try:
            write_all(out_fd, b"\x1b[r\x1b[?25h")
        except OSError:
            pass
        try:
            termios.tcsetattr(fd, termios.TCSANOW, orig_termios)
        except termios.error:
            pass

    def handle_sig(_signum, _frame) -> None:
        restore_tty()
        sys.exit(130)

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)

    try:
        raw = list(orig_termios)
        raw[1] &= ~termios.ONLCR
        raw[3] &= ~(termios.ICANON | termios.ECHO)
        raw[6][termios.VMIN] = 1
        raw[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, raw)

        # Hide cursor during benchmark runs.
        write_all(out_fd, b"\x1b[?25l")
        wait_dsr(fd)

        for name, top, bottom, kind in cases:
            payload = build_payload(kind, nbytes, cols)
            setup = f"\x1b[{top};{bottom}r\x1b[{bottom};1H".encode()
            write_all(out_fd, setup)
            wait_dsr(fd)

            for _ in range(args.warmup):
                write_all(out_fd, payload)
                wait_dsr(fd)

            times_ms: list[float] = []
            for _ in range(args.samples):
                t0 = time.perf_counter()
                write_all(out_fd, payload)
                wait_dsr(fd)
                times_ms.append((time.perf_counter() - t0) * 1000.0)

            times_ms.sort()
            avg = sum(times_ms) / len(times_ms)
            p50 = percentile(times_ms, 0.50)
            p90 = percentile(times_ms, 0.90)
            var = sum((x - avg) ** 2 for x in times_ms) / len(times_ms)
            std = math.sqrt(var)
            mib_s = (len(payload) / (1024 * 1024)) / (avg / 1000.0)
            results.append((name, len(payload), avg, p50, p90, std, mib_s))

        write_all(out_fd, b"\x1b[r\x1b[2J\x1b[H\x1b[?25h")
    finally:
        restore_tty()

    print(f"End-to-end scrolling benchmark (ONLCR=off, {cols}x{rows}, {args.samples} samples @ {args.mib:.2f} MiB):\n")
    print(f"{'Case':<32} {'avg (ms)':>9} {'p50 (ms)':>9} {'p90 (ms)':>9} {'+-std':>8} {'MiB/s':>9}")
    print("-" * 80)
    for name, _sz, avg, p50, p90, std, mib_s in results:
        print(f"{name:<32} {avg:9.2f} {p50:9.2f} {p90:9.2f} {std:8.2f} {mib_s:9.1f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
