#!/usr/bin/env python3
"""Serialize managed operations sharing an Xcode build directory."""

from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import subprocess
import signal
import sys


@contextmanager
def build_lock(directory):
    directory = Path(directory).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / ".tabnax-build.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError(f"Another Tabnax operation is using {directory}; retry after it finishes.") from None
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def run(command):
    child = subprocess.Popen(command, start_new_session=True)
    try:
        return child.wait()
    except BaseException:
        os.killpg(child.pid, signal.SIGTERM)
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait()
        raise


def main(arguments=None):
    arguments = list(sys.argv[1:] if arguments is None else arguments)
    if len(arguments) < 3 or arguments[1] != "--":
        print("Usage: build_lock.py <build directory> -- <command...>", file=sys.stderr)
        return 2
    try:
        with build_lock(arguments[0]):
            return run(arguments[2:])
    except (OSError, RuntimeError) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
