"""Out-of-tree functional, Tcl, persistence, module, and immutability CTest driver."""

from __future__ import annotations

import argparse
import contextlib
import os
import random
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Sequence
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
from typing import Union


class DriverErrorCode(Enum):
    """Unified error code enumeration for all out-of-tree CTest driver failures."""

    INVALID_ARGUMENT = "INVALID_ARGUMENT"
    PORT_ALLOCATION_FAILED = "PORT_ALLOCATION_FAILED"
    SERVER_START_FAILED = "SERVER_START_FAILED"
    SERVER_STOP_FAILED = "SERVER_STOP_FAILED"
    PROTOCOL_ERROR = "PROTOCOL_ERROR"
    ASSERTION_FAILED = "ASSERTION_FAILED"
    SUBPROCESS_FAILED = "SUBPROCESS_FAILED"
    IMMUTABILITY_VIOLATION = "IMMUTABILITY_VIOLATION"


class RedisCtestError(Exception):
    """Unified typed exception raised by the out-of-tree Redis CTest driver."""

    def __init__(self, code: DriverErrorCode, message: str) -> None:
        """Initialize a typed driver error with an enum code and human-readable detail."""
        super().__init__(f"[{code.value}] {message}")
        self.code: DriverErrorCode = code
        self.message: str = message


@dataclass(frozen=True)
class RespError:
    """Represents a RESP protocol error reply (``-ERR ...``) returned by Redis."""

    message: str


RespValue = Union[str, int, None, RespError, list["RespValue"]]


def build_command(executable: Path, args: Sequence[str], emulator: str | None = None) -> list[str]:
    """Construct a subprocess command vector, prepending Wine/emulator when configured."""
    prefix: list[str] = [emulator] if emulator else []
    return [*prefix, str(executable), *args]


def allocate_ephemeral_port(
    base_port: int = 26379,
    port_span: int = 8000,
    max_attempts: int = 64,
) -> int:
    """Select an unused localhost TCP port in ``[base_port, base_port + port_span)``."""
    if port_span <= 0 or max_attempts <= 0:
        raise RedisCtestError(
            DriverErrorCode.INVALID_ARGUMENT,
            "port_span and max_attempts must be positive integers",
        )
    start_offset = random.randint(0, port_span - 1)
    for attempt in range(max_attempts):
        candidate = base_port + ((start_offset + attempt) % port_span)
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            try:
                probe.bind(("127.0.0.1", candidate))
            except OSError:
                continue
            return candidate
    raise RedisCtestError(
        DriverErrorCode.PORT_ALLOCATION_FAILED,
        f"Unable to allocate free TCP port in [{base_port}, {base_port + port_span})",
    )


def encode_resp_command(parts: Sequence[str]) -> bytes:
    """Encode a Redis command argument vector as a RESP2 multibulk byte stream."""
    chunks: list[bytes] = [f"*{len(parts)}\r\n".encode()]
    for item in parts:
        raw = item.encode("utf-8")
        chunks.append(f"${len(raw)}\r\n".encode())
        chunks.append(raw + b"\r\n")
    return b"".join(chunks)


class RespBufferReader:
    """Buffered streaming RESP2 reply parser over a byte-oriented TCP socket."""

    def __init__(self, sock: socket.socket) -> None:
        """Bind the buffered RESP2 parser to an active connected socket."""
        self._sock: socket.socket = sock
        self._buf: bytearray = bytearray()

    def _read_exact(self, count: int) -> bytes:
        """Read exactly ``count`` bytes from the internal buffer and socket."""
        while len(self._buf) < count:
            chunk = self._sock.recv(4096)
            if not chunk:
                raise RedisCtestError(
                    DriverErrorCode.PROTOCOL_ERROR,
                    "Unexpected EOF while reading RESP payload",
                )
            self._buf.extend(chunk)
        result = bytes(self._buf[:count])
        del self._buf[:count]
        return result

    def _read_line(self) -> bytes:
        """Read a CRLF-terminated line from the socket, stripping the trailing CRLF."""
        while True:
            idx = self._buf.find(b"\r\n")
            if idx != -1:
                line = bytes(self._buf[:idx])
                del self._buf[: idx + 2]
                return line
            chunk = self._sock.recv(4096)
            if not chunk:
                raise RedisCtestError(
                    DriverErrorCode.PROTOCOL_ERROR,
                    "Unexpected EOF while waiting for CRLF in RESP reply",
                )
            self._buf.extend(chunk)

    def read_reply(self) -> RespValue:
        """Parse and return one complete RESP2 reply value."""
        header = self._read_line()
        if not header:
            raise RedisCtestError(DriverErrorCode.PROTOCOL_ERROR, "Empty RESP reply line")
        prefix = chr(header[0])
        payload = header[1:].decode("utf-8", errors="replace")
        if prefix == "+":
            return payload
        if prefix == "-":
            return RespError(payload)
        if prefix == ":":
            return int(payload)
        if prefix == "$":
            length = int(payload)
            if length < 0:
                return None
            raw = self._read_exact(length + 2)
            return raw[:-2].decode("utf-8", errors="replace")
        if prefix == "*":
            count = int(payload)
            if count < 0:
                return None
            return [self.read_reply() for _ in range(count)]
        raise RedisCtestError(
            DriverErrorCode.PROTOCOL_ERROR,
            f"Unrecognized RESP type prefix: {prefix!r}",
        )


class RespClient:
    """Minimal synchronous RESP2 TCP client for deterministic out-of-tree testing."""

    def __init__(self, host: str, port: int, timeout: float = 15.0) -> None:
        """Connect to ``host:port`` and initialize the RESP2 stream parser."""
        self._sock: socket.socket = socket.create_connection((host, port), timeout=timeout)
        self._reader: RespBufferReader = RespBufferReader(self._sock)

    def close(self) -> None:
        """Close the underlying TCP socket connection."""
        self._sock.close()

    def __enter__(self) -> RespClient:
        """Enter context manager returning the connected ``RespClient``."""
        return self

    def __exit__(self, exc_type: object, exc: object, tb: object) -> None:
        """Ensure the TCP socket is closed when leaving a ``with`` block."""
        self.close()

    def execute(self, *parts: str) -> RespValue:
        """Send one RESP2 command and return its decoded reply."""
        self._sock.sendall(encode_resp_command(parts))
        return self._reader.read_reply()


def assert_equal(actual: object, expected: object, context: str) -> None:
    """Raise a typed ``ASSERTION_FAILED`` error if ``actual != expected``."""
    if actual != expected:
        raise RedisCtestError(
            DriverErrorCode.ASSERTION_FAILED,
            f"{context}: expected {expected!r}, got {actual!r}",
        )


def assert_true(condition: bool, context: str) -> None:
    """Raise a typed ``ASSERTION_FAILED`` error if ``condition`` is false."""
    if not condition:
        raise RedisCtestError(DriverErrorCode.ASSERTION_FAILED, context)


class ManagedRedisServer:
    """Lifecycle context manager for an isolated ephemeral-port ``redis-server`` process."""

    def __init__(
        self,
        server_bin: Path,
        work_dir: Path,
        port: int,
        extra_args: Sequence[str] = (),
        emulator: str | None = None,
        startup_timeout: float = 45.0,
    ) -> None:
        """Configure a managed ``redis-server`` instance rooted in ``work_dir``."""
        self.server_bin: Path = server_bin
        self.work_dir: Path = work_dir
        self.port: int = port
        self.extra_args: list[str] = list(extra_args)
        self.emulator: str | None = emulator
        self.startup_timeout: float = startup_timeout
        self.proc: subprocess.Popen[bytes] | None = None
        self.stdout_path: Path = work_dir / "server_stdout.txt"
        self._stdout_handle: object | None = None

    def start(self) -> None:
        """Launch ``redis-server`` and wait until it responds ``PONG`` on ``127.0.0.1:port``."""
        self.work_dir.mkdir(parents=True, exist_ok=True)
        base_args = [
            "--bind",
            "127.0.0.1",
            "--protected-mode",
            "no",
            "--port",
            str(self.port),
            "--dir",
            ".",
            *self.extra_args,
        ]
        cmd = build_command(self.server_bin, base_args, self.emulator)
        out_fh = self.stdout_path.open("wb")
        self._stdout_handle = out_fh
        self.proc = subprocess.Popen(
            cmd,
            cwd=str(self.work_dir),
            stdout=out_fh,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
        )

        deadline = time.monotonic() + self.startup_timeout
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                out_fh.flush()
                logs = self.stdout_path.read_text(encoding="utf-8", errors="replace")
                raise RedisCtestError(
                    DriverErrorCode.SERVER_START_FAILED,
                    f"redis-server exited prematurely (rc={self.proc.returncode}):\n{logs}",
                )
            try:
                with RespClient("127.0.0.1", self.port, timeout=2.0) as client:
                    if client.execute("PING") == "PONG":
                        return
            except (OSError, RedisCtestError):
                time.sleep(0.15)

        self.stop()
        logs = self.stdout_path.read_text(encoding="utf-8", errors="replace")
        raise RedisCtestError(
            DriverErrorCode.SERVER_START_FAILED,
            f"Timed out waiting for redis-server on port {self.port}:\n{logs}",
        )

    def stop(self, save: bool = False) -> None:
        """Send graceful ``SHUTDOWN`` if still alive and reap the subprocess."""
        if self.proc is not None and self.proc.poll() is None:
            mode = "SAVE" if save else "NOSAVE"
            with (
                contextlib.suppress(OSError, RedisCtestError),
                RespClient(
                    "127.0.0.1",
                    self.port,
                    timeout=5.0,
                ) as client,
            ):
                client.execute("SHUTDOWN", mode)
            try:
                self.proc.wait(timeout=20.0)
            except subprocess.TimeoutExpired as exc:
                self.proc.kill()
                self.proc.wait(timeout=5.0)
                self._close_stdout()
                raise RedisCtestError(
                    DriverErrorCode.SERVER_STOP_FAILED,
                    "redis-server did not exit after SHUTDOWN",
                ) from exc
        self._close_stdout()

    def _close_stdout(self) -> None:
        """Close the captured stdout log file handle if still open."""
        if self._stdout_handle is not None:
            close_fn = getattr(self._stdout_handle, "close", None)
            if callable(close_fn):
                close_fn()
            self._stdout_handle = None

    def __enter__(self) -> ManagedRedisServer:
        """Start the managed ``redis-server`` on context entry."""
        self.start()
        return self

    def __exit__(self, exc_type: object, exc: object, tb: object) -> None:
        """Stop the managed ``redis-server`` on context exit."""
        self.stop(save=False)


def run_checked_command(
    cmd: Sequence[str],
    cwd: Path,
    timeout: float = 180.0,
) -> subprocess.CompletedProcess[str]:
    """Execute ``cmd`` in ``cwd`` and raise ``SUBPROCESS_FAILED`` on non-zero exit."""
    completed = subprocess.run(
        list(cmd),
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdin=subprocess.DEVNULL,
        timeout=timeout,
        check=False,
    )
    if completed.returncode != 0:
        raise RedisCtestError(
            DriverErrorCode.SUBPROCESS_FAILED,
            f"Command {list(cmd)!r} failed (rc={completed.returncode}):\n"
            f"STDOUT:\n{completed.stdout}\nSTDERR:\n{completed.stderr}",
        )
    return completed


def create_run_dir(work_root: Path, prefix: str) -> Path:
    """Create a fresh isolated per-test run directory under ``work_root``."""
    work_root.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=f"{prefix}_", dir=str(work_root)))


def run_protocol_suite(
    server_bin: Path,
    cli_bin: Path,
    work_root: Path,
    emulator: str | None = None,
) -> None:
    """Verify core RESP commands (PING, SET/GET, HSET/HEXPIRE, LPUSH/RPOP, ZADD/ZRANGE)."""
    run_dir = create_run_dir(work_root, "protocol")
    port = allocate_ephemeral_port()
    with ManagedRedisServer(
        server_bin,
        run_dir,
        port,
        extra_args=("--save", "", "--appendonly", "no"),
        emulator=emulator,
    ):
        cli_cmd = build_command(
            cli_bin,
            ["--no-raw", "-h", "127.0.0.1", "-p", str(port), "PING"],
            emulator,
        )
        cli_res = run_checked_command(cli_cmd, cwd=run_dir, timeout=60.0)
        assert_true("PONG" in cli_res.stdout, f"Expected PONG from redis-cli, got {cli_res.stdout!r}")

        with RespClient("127.0.0.1", port) as client:
            assert_equal(client.execute("PING"), "PONG", "PING simple")
            assert_equal(client.execute("PING", "hello-redis"), "hello-redis", "PING bulk")

            assert_equal(client.execute("SET", "str_key", "win_value"), "OK", "SET")
            assert_equal(client.execute("GET", "str_key"), "win_value", "GET")

            assert_equal(
                client.execute("HSET", "h_key", "f_exp", "v1", "f_keep", "v2"),
                2,
                "HSET",
            )
            assert_equal(client.execute("HGET", "h_key", "f_exp"), "v1", "HGET")
            assert_equal(
                client.execute("HEXPIRE", "h_key", "120", "FIELDS", "1", "f_exp"),
                [1],
                "HEXPIRE",
            )
            ttls = client.execute("HTTL", "h_key", "FIELDS", "2", "f_exp", "f_keep")
            valid_ttls = (
                isinstance(ttls, list) and len(ttls) == 2 and isinstance(ttls[0], int) and ttls[0] > 0 and ttls[1] == -1
            )
            assert_true(valid_ttls, f"Unexpected HTTL reply: {ttls!r}")
            assert_equal(
                client.execute("HPEXPIRE", "h_key", "40", "FIELDS", "1", "f_exp"),
                [1],
                "HPEXPIRE",
            )
            time.sleep(0.15)
            assert_equal(client.execute("HGET", "h_key", "f_exp"), None, "Expired hash field")
            assert_equal(client.execute("HGET", "h_key", "f_keep"), "v2", "Persistent hash field")

            assert_equal(client.execute("LPUSH", "l_key", "first", "second", "third"), 3, "LPUSH")
            assert_equal(client.execute("RPOP", "l_key"), "first", "RPOP")
            assert_equal(client.execute("LPOP", "l_key"), "third", "LPOP")

            assert_equal(
                client.execute("ZADD", "z_key", "10", "alpha", "30", "gamma", "20", "beta"),
                3,
                "ZADD",
            )
            assert_equal(
                client.execute("ZRANGE", "z_key", "0", "-1"),
                ["alpha", "beta", "gamma"],
                "ZRANGE",
            )


def run_lua_suite(
    server_bin: Path,
    work_root: Path,
    emulator: str | None = None,
) -> None:
    """Verify Lua EVAL, SCRIPT LOAD, EVALSHA, EVAL_RO, and EVALSHA_RO read-only enforcement."""
    run_dir = create_run_dir(work_root, "lua")
    port = allocate_ephemeral_port()
    with (
        ManagedRedisServer(
            server_bin,
            run_dir,
            port,
            extra_args=("--save", "", "--appendonly", "no"),
            emulator=emulator,
        ),
        RespClient("127.0.0.1", port) as client,
    ):
        write_script = "return redis.call('SET', KEYS[1], ARGV[1])"
        read_script = "return redis.call('GET', KEYS[1])"

        assert_equal(
            client.execute("EVAL", write_script, "1", "lua_key", "lua_val"),
            "OK",
            "EVAL write",
        )
        assert_equal(
            client.execute("EVAL", read_script, "1", "lua_key"),
            "lua_val",
            "EVAL read",
        )

        read_sha = client.execute("SCRIPT", "LOAD", read_script)
        assert_true(
            isinstance(read_sha, str) and len(read_sha) == 40,
            f"Expected 40-char SHA1 from SCRIPT LOAD, got {read_sha!r}",
        )
        assert_equal(
            client.execute("EVALSHA", str(read_sha), "1", "lua_key"),
            "lua_val",
            "EVALSHA read",
        )
        assert_equal(
            client.execute("EVAL_RO", read_script, "1", "lua_key"),
            "lua_val",
            "EVAL_RO read",
        )
        assert_equal(
            client.execute("EVALSHA_RO", str(read_sha), "1", "lua_key"),
            "lua_val",
            "EVALSHA_RO read",
        )

        ro_err = client.execute("EVAL_RO", write_script, "1", "lua_key", "blocked")
        assert_true(
            isinstance(ro_err, RespError) and "Write commands are not allowed from read-only scripts" in ro_err.message,
            f"Expected read-only rejection from EVAL_RO, got {ro_err!r}",
        )

        write_sha = client.execute("SCRIPT", "LOAD", write_script)
        sha_ro_err = client.execute("EVALSHA_RO", str(write_sha), "1", "lua_key", "blocked")
        assert_true(
            isinstance(sha_ro_err, RespError)
            and "Write commands are not allowed from read-only scripts" in sha_ro_err.message,
            f"Expected read-only rejection from EVALSHA_RO, got {sha_ro_err!r}",
        )
        assert_equal(client.execute("GET", "lua_key"), "lua_val", "Value unchanged after EVAL_RO error")


def run_module_suite(
    server_bin: Path,
    module_lib: Path,
    secondary_module_lib: Path | None,
    work_root: Path,
    emulator: str | None = None,
) -> None:
    """Verify dynamic Redis module loading (dlopen, .dll S_IXUSR, RM_GetApi LLP64)."""
    if not module_lib.is_file():
        raise RedisCtestError(
            DriverErrorCode.INVALID_ARGUMENT,
            f"Module shared library not found: {module_lib}",
        )
    run_dir = create_run_dir(work_root, "module")
    local_mod = run_dir / module_lib.name
    shutil.copy2(module_lib, local_mod)

    local_sec: Path | None = None
    if secondary_module_lib is not None:
        if not secondary_module_lib.is_file():
            raise RedisCtestError(
                DriverErrorCode.INVALID_ARGUMENT,
                f"Secondary module shared library not found: {secondary_module_lib}",
            )
        local_sec = run_dir / secondary_module_lib.name
        shutil.copy2(secondary_module_lib, local_sec)

    port = allocate_ephemeral_port()
    with (
        ManagedRedisServer(
            server_bin,
            run_dir,
            port,
            extra_args=("--save", "", "--appendonly", "no", "--enable-module-command", "yes"),
            emulator=emulator,
        ),
        RespClient("127.0.0.1", port) as client,
    ):
        assert_equal(
            client.execute("MODULE", "LOAD", f"./{local_mod.name}"),
            "OK",
            f"MODULE LOAD ./{local_mod.name}",
        )
        if not emulator:
            assert_equal(
                client.execute("test.basics"),
                "ALL TESTS PASSED",
                "test.basics RM_GetApi self-test",
            )
        else:
            assert_equal(
                client.execute("test.call"),
                "OK",
                "test.call RM_Call self-test",
            )
            assert_equal(
                client.execute("test.unlink"),
                "OK",
                "test.unlink",
            )
        assert_equal(client.execute("SET", "mod_str", "abc"), "OK", "SET mod_str")
        assert_equal(
            client.execute("test.string.append"),
            "foobar",
            "test.string.append",
        )
        assert_equal(client.execute("GET", "mod_str"), "abc", "GET mod_str")

        if local_sec is not None:
            sec_args = ("@log", "0") if "commandfilter" in local_sec.name else ()
            assert_equal(
                client.execute("MODULE", "LOAD", f"./{local_sec.name}", *sec_args),
                "OK",
                f"MODULE LOAD ./{local_sec.name}",
            )
            mod_list = client.execute("MODULE", "LIST")
            assert_true(
                isinstance(mod_list, list) and len(mod_list) >= 2,
                f"Expected at least 2 loaded modules, got {mod_list!r}",
            )


def run_persistence_suite(
    server_bin: Path,
    check_rdb_bin: Path,
    check_aof_bin: Path,
    work_root: Path,
    emulator: str | None = None,
) -> None:
    """Verify SAVE, AOF, fsyncFileDir, redis-check-rdb, redis-check-aof, and shared-read logfile."""
    run_dir = create_run_dir(work_root, "persistence")
    port = allocate_ephemeral_port()
    logfile_name = "redis-server.log"

    server = ManagedRedisServer(
        server_bin,
        run_dir,
        port,
        extra_args=(
            "--logfile",
            logfile_name,
            "--dbfilename",
            "dump.rdb",
            "--appendonly",
            "yes",
            "--appendfsync",
            "always",
        ),
        emulator=emulator,
    )
    server.start()
    try:
        # Shared-read logfile check while redis-server holds logfile open for writing
        logfile_path = run_dir / logfile_name
        assert_true(logfile_path.is_file(), "Expected server.logfile to exist")
        live_log = logfile_path.read_text(encoding="utf-8", errors="replace")
        assert_true(
            "Ready to accept connections" in live_log or "Server initialized" in live_log,
            f"Expected startup banner in shared-read logfile, got:\n{live_log}",
        )
        if emulator:
            win_read = run_checked_command(
                [emulator, "cmd.exe", "/c", "type", logfile_name],
                cwd=run_dir,
                timeout=30.0,
            )
            assert_true(
                "Ready to accept connections" in win_read.stdout or "Server initialized" in win_read.stdout,
                "Windows process failed shared-read access to active server.logfile",
            )

        with RespClient("127.0.0.1", port) as client:
            assert_equal(client.execute("SET", "persist_str", "durable_value"), "OK", "SET persist_str")
            assert_equal(client.execute("HSET", "persist_hash", "k1", "v1"), 1, "HSET persist_hash")
            assert_equal(client.execute("RPUSH", "persist_list", "item1", "item2"), 2, "RPUSH persist_list")
            assert_equal(client.execute("ZADD", "persist_zset", "42", "member42"), 1, "ZADD persist_zset")
            assert_equal(client.execute("SAVE"), "OK", "Synchronous RDB SAVE + fsyncFileDir")
    finally:
        server.stop(save=True)

    rdb_path = run_dir / "dump.rdb"
    assert_true(rdb_path.is_file(), "Expected dump.rdb after SAVE")
    rdb_res = run_checked_command(
        build_command(check_rdb_bin, ["dump.rdb"], emulator),
        cwd=run_dir,
        timeout=60.0,
    )
    assert_true("RDB looks OK" in rdb_res.stdout, f"Unexpected redis-check-rdb output:\n{rdb_res.stdout}")

    aof_manifest = run_dir / "appendonlydir" / "appendonly.aof.manifest"
    assert_true(aof_manifest.is_file(), "Expected appendonlydir/appendonly.aof.manifest")
    aof_res = run_checked_command(
        build_command(check_aof_bin, ["appendonlydir/appendonly.aof.manifest"], emulator),
        cwd=run_dir,
        timeout=60.0,
    )
    assert_true("is valid" in aof_res.stdout, f"Unexpected redis-check-aof output:\n{aof_res.stdout}")

    # Restart server from RDB only and verify reload
    port_rdb = allocate_ephemeral_port()
    with (
        ManagedRedisServer(
            server_bin,
            run_dir,
            port_rdb,
            extra_args=("--dbfilename", "dump.rdb", "--appendonly", "no", "--save", ""),
            emulator=emulator,
        ),
        RespClient("127.0.0.1", port_rdb) as client,
    ):
        assert_equal(client.execute("GET", "persist_str"), "durable_value", "RDB reload string")
        assert_equal(client.execute("HGET", "persist_hash", "k1"), "v1", "RDB reload hash")
        assert_equal(client.execute("LRANGE", "persist_list", "0", "-1"), ["item1", "item2"], "RDB reload list")
        assert_equal(client.execute("ZRANGE", "persist_zset", "0", "-1"), ["member42"], "RDB reload zset")

    # Restart server from AOF and verify reload
    port_aof = allocate_ephemeral_port()
    with (
        ManagedRedisServer(
            server_bin,
            run_dir,
            port_aof,
            extra_args=("--appendonly", "yes", "--save", ""),
            emulator=emulator,
        ),
        RespClient("127.0.0.1", port_aof) as client,
    ):
        assert_equal(client.execute("GET", "persist_str"), "durable_value", "AOF reload string")
        assert_equal(client.execute("HGET", "persist_hash", "k1"), "v1", "AOF reload hash")


def prepare_out_of_tree_tcl_workspace(redis_source_dir: Path, run_dir: Path) -> Path:
    """Create an out-of-tree Tcl workspace mirroring ``tests/`` via read-only links + local ``tmp/``."""
    upstream_tests = redis_source_dir / "tests"
    if not (upstream_tests / "test_helper.tcl").is_file():
        raise RedisCtestError(
            DriverErrorCode.INVALID_ARGUMENT,
            f"Upstream test_helper.tcl not found under {upstream_tests}",
        )
    ws_dir = run_dir / "tcl_ws"
    ws_tests = ws_dir / "tests"
    (ws_tests / "tmp").mkdir(parents=True, exist_ok=True)
    for entry in upstream_tests.iterdir():
        if entry.name == "tmp":
            continue
        dest = ws_tests / entry.name
        if os.name == "nt":
            if entry.is_dir():
                shutil.copytree(entry, dest)
            else:
                shutil.copy2(entry, dest)
        else:
            dest.symlink_to(entry.resolve())
    return ws_dir


def run_tcl_suite(
    server_bin: Path,
    redis_source_dir: Path,
    tclsh_bin: Path,
    tcl_unit: str,
    work_root: Path,
    tcl_only: str | None = None,
    use_generated_launcher: bool = False,
    emulator: str | None = None,
) -> None:
    """Run an upstream Tcl unit out-of-tree against an ephemeral-port ``redis-server``."""
    run_dir = create_run_dir(work_root, "tcl")
    ws_dir = prepare_out_of_tree_tcl_workspace(redis_source_dir, run_dir)
    server_dir = run_dir / "server_data"
    port = allocate_ephemeral_port(base_port=26379, port_span=4000)
    tcl_baseport = allocate_ephemeral_port(base_port=31000, port_span=4000)

    entry_script = Path("tests/test_helper.tcl")
    if use_generated_launcher:
        # Generate an out-of-tree Tcl launcher inside ${CMAKE_BINARY_DIR} so units tagged
        # `external:skip needs:debug` (such as unit/type/hash-field-expire) execute cleanly
        # against our debug-enabled external server without modifying upstream Tcl files.
        launcher_path = ws_dir / "out_of_tree_launcher.tcl"
        launcher_path.write_text(
            "set _orig_source [info commands source]\n"
            "rename source _real_tcl_source\n"
            "proc source {file_path} {\n"
            "    uplevel 1 [list _real_tcl_source $file_path]\n"
            '    set is_srv [string match "*tests/support/server.tcl" $file_path]\n'
            "    if {$is_srv && [llength [info commands _orig_tags_acceptable]] == 0} {\n"
            "        rename tags_acceptable _orig_tags_acceptable\n"
            "        proc tags_acceptable {tags err_var} {\n"
            "            upvar 1 $err_var err\n"
            "            set filtered {}\n"
            "            foreach t $tags {\n"
            '                if {$t ne "external:skip"} { lappend filtered $t }\n'
            "            }\n"
            "            return [_orig_tags_acceptable $filtered err]\n"
            "        }\n"
            "    }\n"
            "}\n"
            "source tests/test_helper.tcl\n",
            encoding="utf-8",
        )
        entry_script = Path("out_of_tree_launcher.tcl")

    with ManagedRedisServer(
        server_bin,
        server_dir,
        port,
        extra_args=(
            "--save",
            "",
            "--appendonly",
            "no",
            "--enable-debug-command",
            "yes",
            "--enable-module-command",
            "yes",
        ),
        emulator=emulator,
    ):
        tcl_cmd = [
            str(tclsh_bin),
            str(entry_script),
            "--clients",
            "1",
            "--dont-pre-clean",
            "--dont-clean",
            "--baseport",
            str(tcl_baseport),
            "--host",
            "127.0.0.1",
            "--port",
            str(port),
            "--single",
            tcl_unit,
        ]
        if emulator:
            tcl_cmd.extend(["--tags", "-needs:repl"])
        if tcl_only:
            tcl_cmd.extend(["--only", tcl_only])
        run_checked_command(tcl_cmd, cwd=ws_dir, timeout=240.0)


def run_immutability_suite(redis_source_dir: Path) -> None:
    """Assert ``git -C <redis_source_dir> status --porcelain`` is completely empty."""
    if not (redis_source_dir / ".git").exists():
        raise RedisCtestError(
            DriverErrorCode.INVALID_ARGUMENT,
            f"Expected git checkout at {redis_source_dir}",
        )
    res = run_checked_command(
        ["git", "-C", str(redis_source_dir), "status", "--porcelain"],
        cwd=redis_source_dir,
        timeout=30.0,
    )
    if res.stdout.strip() != "":
        raise RedisCtestError(
            DriverErrorCode.IMMUTABILITY_VIOLATION,
            f"Upstream Redis checkout at {redis_source_dir} was modified:\n{res.stdout}",
        )


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    """Parse CLI arguments for ``redis_ctest_driver.py``."""
    parser = argparse.ArgumentParser(description="Out-of-tree Redis CTest verification driver.")
    parser.add_argument(
        "--suite",
        required=True,
        choices=("protocol", "lua", "module", "persistence", "tcl", "tcl-launcher", "immutability"),
        help="Verification suite to execute.",
    )
    parser.add_argument("--redis-server", type=Path, default=None, help="Path to built redis-server binary.")
    parser.add_argument("--redis-cli", type=Path, default=None, help="Path to built redis-cli binary.")
    parser.add_argument("--check-rdb", type=Path, default=None, help="Path to built redis-check-rdb binary.")
    parser.add_argument("--check-aof", type=Path, default=None, help="Path to built redis-check-aof binary.")
    parser.add_argument("--module-lib", type=Path, default=None, help="Path to primary test module (.dll/.so).")
    parser.add_argument(
        "--secondary-module-lib",
        type=Path,
        default=None,
        help="Path to optional secondary test module (.dll/.so).",
    )
    parser.add_argument("--redis-source-dir", type=Path, default=None, help="Path to pristine upstream Redis repo.")
    parser.add_argument("--tclsh", type=Path, default=None, help="Path to host tclsh interpreter.")
    parser.add_argument("--tcl-unit", type=str, default=None, help="Upstream Tcl unit name (e.g. unit/protocol).")
    parser.add_argument("--tcl-only", type=str, default=None, help="Optional --only test name filter for Tcl runner.")
    parser.add_argument("--work-root", type=Path, required=True, help="Out-of-tree temporary working root.")
    parser.add_argument("--emulator", type=str, default=None, help="Optional cross-compiling emulator (e.g. wine).")
    return parser.parse_args(list(argv))


def require_path(value: Path | None, flag_name: str) -> Path:
    """Validate that a required ``Path`` CLI option was supplied."""
    if value is None:
        raise RedisCtestError(
            DriverErrorCode.INVALID_ARGUMENT,
            f"Missing required option {flag_name}",
        )
    return value


def dispatch_suite(ns: argparse.Namespace) -> None:
    """Dispatch execution to the requested verification suite."""
    suite: str = str(ns.suite)
    work_root: Path = ns.work_root
    emulator: str | None = ns.emulator

    if suite == "immutability":
        run_immutability_suite(require_path(ns.redis_source_dir, "--redis-source-dir"))
        return

    server_bin = require_path(ns.redis_server, "--redis-server")
    if suite == "protocol":
        run_protocol_suite(
            server_bin=server_bin,
            cli_bin=require_path(ns.redis_cli, "--redis-cli"),
            work_root=work_root,
            emulator=emulator,
        )
    elif suite == "lua":
        run_lua_suite(server_bin=server_bin, work_root=work_root, emulator=emulator)
    elif suite == "module":
        run_module_suite(
            server_bin=server_bin,
            module_lib=require_path(ns.module_lib, "--module-lib"),
            secondary_module_lib=ns.secondary_module_lib,
            work_root=work_root,
            emulator=emulator,
        )
    elif suite == "persistence":
        run_persistence_suite(
            server_bin=server_bin,
            check_rdb_bin=require_path(ns.check_rdb, "--check-rdb"),
            check_aof_bin=require_path(ns.check_aof, "--check-aof"),
            work_root=work_root,
            emulator=emulator,
        )
    elif suite in ("tcl", "tcl-launcher"):
        if not ns.tcl_unit:
            raise RedisCtestError(DriverErrorCode.INVALID_ARGUMENT, "Missing required option --tcl-unit")
        run_tcl_suite(
            server_bin=server_bin,
            redis_source_dir=require_path(ns.redis_source_dir, "--redis-source-dir"),
            tclsh_bin=require_path(ns.tclsh, "--tclsh"),
            tcl_unit=str(ns.tcl_unit),
            work_root=work_root,
            tcl_only=ns.tcl_only,
            use_generated_launcher=(suite == "tcl-launcher"),
            emulator=emulator,
        )
    else:
        raise RedisCtestError(DriverErrorCode.INVALID_ARGUMENT, f"Unknown suite: {suite}")


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entry point returning ``0`` on success and ``1`` on typed ``RedisCtestError``."""
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    try:
        ns = parse_args(raw_argv)
        dispatch_suite(ns)
    except RedisCtestError as exc:
        sys.stderr.write(f"{exc}\n")
        return 1
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
