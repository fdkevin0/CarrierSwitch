#!/usr/bin/env python3
"""Deterministically restore tracked file mtimes to their last Git commit timestamp.

actions/checkout sets every checked-out file's mtime to "now", which defeats
incremental xcodebuild and SwiftPM dependency tracking across CI runs. Walking
Git history once in reverse chronological order and setting (atime, mtime) on
every clean tracked file restores true incremental build cache hits in <0.5s.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import time
from pathlib import Path


def git_output(repo: Path, *args: str) -> bytes:
    return subprocess.check_output(["git", "-C", str(repo), *args])


def tracked_files(repo: Path) -> set[bytes]:
    out = git_output(repo, "ls-files", "-z")
    return {entry for entry in out.split(b"\x00") if entry}


def dirty_files(repo: Path) -> set[bytes]:
    # Porcelain v1 -z emits "XY PATH\0" (and for renames/copies "XY NEW\0OLD\0").
    out = git_output(repo, "status", "--porcelain", "-z", "--untracked-files=no")
    dirty: set[bytes] = set()
    tokens = out.split(b"\x00")
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        i += 1
        if len(tok) < 4:
            continue
        xy = tok[:2]
        path = tok[3:]
        if path:
            dirty.add(path)
        if b"R" in xy or b"C" in xy:
            if i < len(tokens) and tokens[i]:
                dirty.add(tokens[i])
            i += 1
    return dirty


def collect_commit_mtimes(repo: Path, remaining: set[bytes]) -> dict[bytes, int]:
    """Stream git log once, recording the newest commit timestamp per file."""
    if not remaining:
        return {}

    mtimes: dict[bytes, int] = {}
    pending = set(remaining)

    # -m includes merge-commit diff paths; --no-renames avoids rename pairs.
    proc = subprocess.Popen(
        [
            "git",
            "-C",
            str(repo),
            "log",
            "-m",
            "--format=%x1e%ct",
            "--name-only",
            "-z",
            "--no-renames",
        ],
        stdout=subprocess.PIPE,
    )
    assert proc.stdout is not None

    current_ts: int | None = None
    expect_first_file = False
    buf = b""
    early_stop = False

    try:
        while True:
            chunk = proc.stdout.read(262144)
            if not chunk:
                break
            buf += chunk
            parts = buf.split(b"\x00")
            buf = parts.pop()
            for tok in parts:
                if expect_first_file and tok.startswith(b"\n"):
                    tok = tok[1:]
                if not tok:
                    continue
                if tok.startswith(b"\x1e"):
                    current_ts = int(tok[1:])
                    expect_first_file = True
                    continue
                expect_first_file = False
                if current_ts is not None and tok in pending:
                    mtimes[tok] = current_ts
                    pending.remove(tok)
                    if not pending:
                        early_stop = True
                        break
            if early_stop:
                break
    finally:
        proc.stdout.close()
        if early_stop:
            proc.terminate()
        rc = proc.wait()
        if not early_stop and rc != 0:
            raise subprocess.CalledProcessError(rc, proc.args)

    return mtimes


def head_timestamp(repo: Path) -> int:
    return int(git_output(repo, "log", "-1", "--format=%ct").strip())


def apply_mtime(path: Path, ts: int, supports_nofollow: bool) -> bool:
    try:
        if supports_nofollow:
            os.utime(path, (ts, ts), follow_symlinks=False)
        else:
            if path.is_symlink():
                return False
            os.utime(path, (ts, ts))
        return True
    except FileNotFoundError:
        return False


def restore_repo_mtimes(repo: Path, quiet: bool = False) -> tuple[int, int, int, int]:
    t0 = time.monotonic()
    tracked = tracked_files(repo)
    dirty = dirty_files(repo) & tracked
    clean = tracked - dirty

    mtimes = collect_commit_mtimes(repo, clean)

    fallback_count = 0
    missing = clean - mtimes.keys()
    if missing:
        # Shallow clones may omit older commits; fall back deterministically to HEAD.
        head_ts = head_timestamp(repo)
        for rel in missing:
            mtimes[rel] = head_ts
            fallback_count += 1

    supports_nofollow = os.utime in os.supports_follow_symlinks
    restored = 0
    for rel, ts in mtimes.items():
        full_path = repo / os.fsdecode(rel)
        if apply_mtime(full_path, ts, supports_nofollow):
            restored += 1

    dt = time.monotonic() - t0
    if not quiet:
        print(
            f"[mtimes] restored {restored}/{len(tracked)} tracked files in {dt:.3f}s "
            f"(skipped {len(dirty)} dirty, fallback {fallback_count})",
            flush=True,
        )
    return restored, len(tracked), len(dirty), fallback_count


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Restore tracked Git files' mtimes to their last commit timestamp."
    )
    parser.add_argument(
        "--repo",
        default=".",
        help="Path to the Git working tree (default: current directory).",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Suppress summary output.",
    )
    args = parser.parse_args(argv)
    restore_repo_mtimes(Path(args.repo).resolve(), quiet=args.quiet)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
