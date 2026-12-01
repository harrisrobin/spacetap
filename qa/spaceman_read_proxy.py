#!/usr/bin/env python3
"""Read-only Spaceman proxy for the physical iPad health acceptance test.

Point only the QA SpaceTapCompanion process at this proxy's private support
directory. The installed Spaceman process and its control socket are untouched.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import socket
import subprocess
import threading
import time
from collections.abc import Callable


MAX_REQUEST = 4096
Forward = Callable[[str, str], tuple[str, str]]


def log(path: pathlib.Path, message: str) -> None:
    with path.open("a", encoding="utf-8") as stream:
        stream.write(f"{time.monotonic():.6f} {message}\n")


def forward(cli: str, command: str) -> tuple[str, str]:
    environment = os.environ.copy()
    environment.pop("SPACEMAN_APPLICATION_SUPPORT", None)
    environment.pop("SPACEMAN_CONFIG", None)
    result = subprocess.run(
        [cli, "ctl", command],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=environment,
        check=False,
    )
    if result.returncode == 0:
        return "ok", result.stdout.rstrip("\n")
    detail = result.stderr.strip() or result.stdout.strip() or "real Spaceman query failed"
    return "error", detail


def serve_connection(
    connection: socket.socket,
    cli: str,
    hold_file: pathlib.Path,
    log_file: pathlib.Path,
    forward_request: Forward = forward,
) -> None:
    with connection:
        request = bytearray()
        try:
            while len(request) <= MAX_REQUEST and not request.endswith(b"\n"):
                chunk = connection.recv(1024)
                if not chunk:
                    break
                request.extend(chunk)
        except OSError as error:
            log(log_file, f"request-error {error}")
            return

        if len(request) > MAX_REQUEST or not request.endswith(b"\n"):
            response = "error", "invalid control request"
        else:
            try:
                command = request.decode("utf-8").strip()
            except UnicodeDecodeError:
                command = ""
            if command not in {"status", "debug"}:
                log(log_file, f"refused {command!r}")
                response = "error", "QA proxy permits only status and debug"
            else:
                if command == "debug" and hold_file.exists():
                    log(log_file, "debug-held")
                    while hold_file.exists():
                        time.sleep(0.05)
                    log(log_file, "debug-released")
                try:
                    response = forward_request(cli, command)
                except (OSError, subprocess.SubprocessError) as error:
                    response = "error", f"real Spaceman query failed: {error}"
                log(log_file, f"{command} {response[0]}")

        prefix, message = response
        try:
            connection.sendall(f"{prefix}\n{message}\n".encode("utf-8"))
        except OSError as error:
            log(log_file, f"response-error {error}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--support-dir", required=True, type=pathlib.Path)
    parser.add_argument("--cli", default="/Applications/Spaceman.app/Contents/MacOS/spaceman")
    arguments = parser.parse_args()

    support = arguments.support_dir.resolve()
    support.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(support, 0o700)
    socket_path = support / "control.sock"
    hold_file = support / "hold-debug"
    log_file = support / "proxy.log"
    socket_path.unlink(missing_ok=True)

    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(socket_path))
    os.chmod(socket_path, 0o600)
    server.listen(16)
    log(log_file, "ready")
    try:
        while True:
            connection, _ = server.accept()
            threading.Thread(
                target=serve_connection,
                args=(connection, arguments.cli, hold_file, log_file),
                daemon=True,
            ).start()
    finally:
        server.close()
        socket_path.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
