"""Unit test suite achieving 100% line and branch coverage for redis_ctest_driver."""

from __future__ import annotations

import argparse
import socket
import subprocess
import threading
from pathlib import Path
from typing import Callable
from unittest import mock

import pytest

from scripts import redis_ctest_driver as driver


class FakeSocket:
    """Deterministic in-memory fake socket for RESP2 reader/client unit testing."""

    def __init__(self, chunks: list[bytes]) -> None:
        """Initialize the fake socket with pre-recorded byte chunks."""
        self._chunks: list[bytes] = list(chunks)
        self.sent: bytearray = bytearray()
        self.closed: bool = False

    def recv(self, _bufsize: int) -> bytes:
        """Pop and return the next queued byte chunk or ``b''`` on EOF."""
        if not self._chunks:
            return b""
        return self._chunks.pop(0)

    def sendall(self, data: bytes) -> None:
        """Record outbound bytes written by the client."""
        self.sent.extend(data)

    def close(self) -> None:
        """Mark the fake socket closed."""
        self.closed = True


def _run_mini_resp_server(
    handler: Callable[[list[str], dict[str, object]], bytes],
    state: dict[str, object],
) -> tuple[int, threading.Event, threading.Thread]:
    """Start a lightweight background TCP server speaking RESP2 for unit testing."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    port = int(srv.getsockname()[1])
    srv.listen(8)
    srv.settimeout(0.005)
    stop_event = threading.Event()
    idle_tick = threading.Event()

    def _serve() -> None:
        """Accept client connections and respond to RESP2 multibulk requests."""
        try:
            while not stop_event.is_set():
                try:
                    conn, _ = srv.accept()
                except socket.timeout:
                    idle_tick.set()
                    continue
                with conn:
                    reader = driver.RespBufferReader(conn)
                    while True:
                        try:
                            req = reader.read_reply()
                        except (OSError, driver.RedisCtestError):
                            break
                        assert isinstance(req, list)
                        cmd = [str(x) for x in req]
                        reply = handler(cmd, state)
                        conn.sendall(reply)
        finally:
            srv.close()

    thread = threading.Thread(target=_serve, daemon=True)
    thread.start()
    idle_tick.wait(timeout=1.0)
    return port, stop_event, thread


def test_error_and_helpers() -> None:
    """Verify RedisCtestError formatting, build_command, and assertion helpers."""
    err = driver.RedisCtestError(driver.DriverErrorCode.INVALID_ARGUMENT, "bad arg")
    assert err.code == driver.DriverErrorCode.INVALID_ARGUMENT
    assert err.message == "bad arg"
    assert "[INVALID_ARGUMENT] bad arg" in str(err)

    assert driver.build_command(Path("/bin/echo"), ["hi"], None) == ["/bin/echo", "hi"]
    assert driver.build_command(Path("app.exe"), ["a"], "wine") == ["wine", "app.exe", "a"]

    driver.assert_equal(1, 1, "ok")
    with pytest.raises(driver.RedisCtestError) as exc_eq:
        driver.assert_equal(1, 2, "mismatch")
    assert exc_eq.value.code == driver.DriverErrorCode.ASSERTION_FAILED

    driver.assert_true(True, "ok")
    with pytest.raises(driver.RedisCtestError) as exc_tr:
        driver.assert_true(False, "false cond")
    assert exc_tr.value.code == driver.DriverErrorCode.ASSERTION_FAILED


def test_allocate_ephemeral_port_success_and_failures() -> None:
    """Verify allocate_ephemeral_port handles invalid args, busy ports, and exhaustion."""
    with pytest.raises(driver.RedisCtestError) as exc_inv:
        driver.allocate_ephemeral_port(port_span=0)
    assert exc_inv.value.code == driver.DriverErrorCode.INVALID_ARGUMENT

    port = driver.allocate_ephemeral_port(base_port=28000, port_span=200, max_attempts=10)
    assert 28000 <= port < 28200

    with mock.patch("socket.socket") as mock_sock_cls:
        fake_probe = mock.MagicMock()
        fake_probe.__enter__.return_value = fake_probe
        fake_probe.bind.side_effect = [OSError("busy"), None]
        mock_sock_cls.return_value = fake_probe
        chosen = driver.allocate_ephemeral_port(base_port=29000, port_span=10, max_attempts=3)
        assert 29000 <= chosen < 29010

    with mock.patch("socket.socket") as mock_sock_cls2:
        fake_probe2 = mock.MagicMock()
        fake_probe2.__enter__.return_value = fake_probe2
        fake_probe2.bind.side_effect = OSError("all busy")
        mock_sock_cls2.return_value = fake_probe2
        with pytest.raises(driver.RedisCtestError) as exc_busy:
            driver.allocate_ephemeral_port(base_port=29500, port_span=5, max_attempts=3)
        assert exc_busy.value.code == driver.DriverErrorCode.PORT_ALLOCATION_FAILED


def test_resp_encoding_and_reader_all_types() -> None:
    """Verify RESP2 encoding and decoding across all prefixes and error conditions."""
    encoded = driver.encode_resp_command(["SET", "k", "v"])
    assert encoded == b"*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$1\r\nv\r\n"

    stream = [
        b"+PONG\r\n-ERR boom\r\n:42\r\n",
        b"$5\r\nhello",
        b"\r\n$-1\r\n*2\r\n+OK\r\n:7\r\n*-1\r\n",
    ]
    fake = FakeSocket(stream)
    reader = driver.RespBufferReader(fake)  # type: ignore[arg-type]
    assert reader.read_reply() == "PONG"
    assert reader.read_reply() == driver.RespError("ERR boom")
    assert reader.read_reply() == 42
    assert reader.read_reply() == "hello"
    assert reader.read_reply() is None
    assert reader.read_reply() == ["OK", 7]
    assert reader.read_reply() is None

    # EOF while waiting for line
    with pytest.raises(driver.RedisCtestError):
        driver.RespBufferReader(FakeSocket([])).read_reply()  # type: ignore[arg-type]

    # Empty line
    with pytest.raises(driver.RedisCtestError):
        driver.RespBufferReader(FakeSocket([b"\r\n"])).read_reply()  # type: ignore[arg-type]

    # EOF inside bulk payload
    with pytest.raises(driver.RedisCtestError):
        driver.RespBufferReader(FakeSocket([b"$10\r\nabc"])).read_reply()  # type: ignore[arg-type]

    # Unknown RESP prefix
    with pytest.raises(driver.RedisCtestError):
        driver.RespBufferReader(FakeSocket([b"?wat\r\n"])).read_reply()  # type: ignore[arg-type]


def test_resp_client_context_manager() -> None:
    """Verify RespClient connects, sends commands, and closes on exit."""
    fake = FakeSocket([b"+PONG\r\n"])
    with mock.patch("socket.create_connection", return_value=fake), driver.RespClient("127.0.0.1", 26379) as client:
        assert client.execute("PING") == "PONG"
    assert fake.closed is True
    assert b"PING" in bytes(fake.sent)


def test_managed_redis_server_lifecycle_and_errors(tmp_path: Path) -> None:
    """Verify ManagedRedisServer start, premature exit, timeout, and shutdown timeout paths."""
    # 1. Premature exit during startup
    fake_proc_dead = mock.MagicMock()
    fake_proc_dead.poll.return_value = 1
    fake_proc_dead.returncode = 1
    with mock.patch("subprocess.Popen", return_value=fake_proc_dead):
        srv_dead = driver.ManagedRedisServer(Path("/bin/false"), tmp_path / "dead", 26380)
        with pytest.raises(driver.RedisCtestError) as exc_dead:
            srv_dead.start()
        assert exc_dead.value.code == driver.DriverErrorCode.SERVER_START_FAILED
        srv_dead.stop()

    # 2. Startup timeout when PING keeps failing (also covers PING != PONG branch)
    fake_proc_hang = mock.MagicMock()
    fake_proc_hang.poll.return_value = None
    fake_client = mock.MagicMock()
    fake_client.__enter__.return_value = fake_client
    fake_client.execute.side_effect = ["LOADING", OSError("not ready"), OSError("closed")]
    with (
        mock.patch("subprocess.Popen", return_value=fake_proc_hang),
        mock.patch.object(driver, "RespClient", return_value=fake_client),
        mock.patch("time.monotonic", side_effect=[0.0, 0.1, 0.2, 5.0]),
        mock.patch("time.sleep"),
    ):
        srv_timeout = driver.ManagedRedisServer(
            Path("/bin/sleep"),
            tmp_path / "timeout",
            26381,
            startup_timeout=1.0,
        )
        with pytest.raises(driver.RedisCtestError) as exc_to:
            srv_timeout.start()
        assert exc_to.value.code == driver.DriverErrorCode.SERVER_START_FAILED

    # 3. Stop timeout when process ignores SHUTDOWN and RespClient.execute raises
    fake_proc_stuck = mock.MagicMock()
    fake_proc_stuck.poll.return_value = None
    fake_proc_stuck.wait.side_effect = [
        subprocess.TimeoutExpired(cmd="redis-server", timeout=20.0),
        0,
    ]
    err_client = mock.MagicMock()
    err_client.__enter__.return_value = err_client
    err_client.execute.side_effect = OSError("connection reset on shutdown")
    srv_stuck = driver.ManagedRedisServer(Path("/bin/sleep"), tmp_path / "stuck", 26382)
    srv_stuck.proc = fake_proc_stuck
    srv_stuck._stdout_handle = object()  # non-closeable handle branch
    with mock.patch.object(driver, "RespClient", return_value=err_client):
        with pytest.raises(driver.RedisCtestError) as exc_stop:
            srv_stuck.stop(save=True)
        assert exc_stop.value.code == driver.DriverErrorCode.SERVER_STOP_FAILED
    fake_proc_stuck.kill.assert_called_once()


def test_run_checked_command_success_and_failure(tmp_path: Path) -> None:
    """Verify run_checked_command returns CompletedProcess on 0 and raises on non-zero."""
    ok_proc = subprocess.CompletedProcess(args=["true"], returncode=0, stdout="ok\n", stderr="")
    with mock.patch("subprocess.run", return_value=ok_proc):
        res = driver.run_checked_command(["true"], cwd=tmp_path)
        assert res.stdout == "ok\n"

    bad_proc = subprocess.CompletedProcess(args=["false"], returncode=2, stdout="o", stderr="e")
    with mock.patch("subprocess.run", return_value=bad_proc):
        with pytest.raises(driver.RedisCtestError) as exc_sub:
            driver.run_checked_command(["false"], cwd=tmp_path)
        assert exc_sub.value.code == driver.DriverErrorCode.SUBPROCESS_FAILED


def test_functional_suites_end_to_end_with_mini_resp_server(tmp_path: Path) -> None:
    """Exercise protocol, lua, module, and persistence suites against an in-memory RESP server."""
    state: dict[str, object] = {"kv": {}, "mods": 0}

    def _handler(cmd: list[str], st: dict[str, object]) -> bytes:
        """Emulate Redis replies required by protocol, lua, module, and persistence tests."""
        op = cmd[0].upper()
        kv = st["kv"]
        assert isinstance(kv, dict)
        if op == "PING":
            if len(cmd) > 1:
                arg = cmd[1].encode("utf-8")
                return f"${len(arg)}\r\n".encode() + arg + b"\r\n"
            return b"+PONG\r\n"
        if op == "SET":
            kv[cmd[1]] = cmd[2]
            return b"+OK\r\n"
        if op == "GET":
            raw = str(kv[cmd[1]]).encode("utf-8")
            return f"${len(raw)}\r\n".encode() + raw + b"\r\n"
        if op == "HSET":
            pairs = (len(cmd) - 2) // 2
            for idx in range(pairs):
                kv[f"{cmd[1]}:{cmd[2 + idx * 2]}"] = cmd[3 + idx * 2]
            return f":{pairs}\r\n".encode()
        if op == "HGET":
            hval = kv.get(f"{cmd[1]}:{cmd[2]}")
            if hval is None:
                return b"$-1\r\n"
            raw = str(hval).encode("utf-8")
            return f"${len(raw)}\r\n".encode() + raw + b"\r\n"
        if op == "HEXPIRE":
            return b"*1\r\n:1\r\n"
        if op == "HTTL":
            return b"*2\r\n:119\r\n:-1\r\n"
        if op == "HPEXPIRE":
            kv.pop(f"{cmd[1]}:{cmd[-1]}", None)
            return b"*1\r\n:1\r\n"
        if op == "LPUSH":
            return b":3\r\n"
        if op == "RPOP":
            return b"$5\r\nfirst\r\n"
        if op == "LPOP":
            return b"$5\r\nthird\r\n"
        if op == "RPUSH":
            return b":2\r\n"
        if op == "LRANGE":
            return b"*2\r\n$5\r\nitem1\r\n$5\r\nitem2\r\n"
        if op == "ZADD":
            return f":{(len(cmd) - 2) // 2}\r\n".encode()
        if op == "ZRANGE":
            if cmd[1] == "z_key":
                return b"*3\r\n$5\r\nalpha\r\n$4\r\nbeta\r\n$5\r\ngamma\r\n"
            return b"*1\r\n$8\r\nmember42\r\n"
        if op == "EVAL":
            if "SET" in cmd[1]:
                kv[cmd[3]] = cmd[4]
                return b"+OK\r\n"
            raw = str(kv[cmd[3]]).encode("utf-8")
            return f"${len(raw)}\r\n".encode() + raw + b"\r\n"
        if op == "SCRIPT":
            tag = "r" * 40 if "GET" in cmd[2] else "w" * 40
            return b"$40\r\n" + tag.encode("utf-8") + b"\r\n"
        if op in ("EVALSHA", "EVAL_RO", "EVALSHA_RO"):
            if op in ("EVAL_RO", "EVALSHA_RO") and ("SET" in cmd[1] or cmd[1] == "w" * 40):
                return b"-ERR Write commands are not allowed from read-only scripts.\r\n"
            raw = str(kv[cmd[3]]).encode("utf-8")
            return f"${len(raw)}\r\n".encode() + raw + b"\r\n"
        if op == "MODULE":
            mods_val = st["mods"]
            assert isinstance(mods_val, int)
            if cmd[1].upper() == "LOAD":
                st["mods"] = mods_val + 1
                return b"+OK\r\n"
            return f"*{mods_val}\r\n".encode() + (b"+mod\r\n" * mods_val)
        if cmd[0] == "test.basics":
            return b"+ALL TESTS PASSED\r\n"
        if cmd[0] == "test.string.append":
            return b"$6\r\nfoobar\r\n"
        return b"+OK\r\n"

    port, stop_event, thread = _run_mini_resp_server(_handler, state)
    try:
        fake_popen = mock.MagicMock()
        fake_popen.poll.return_value = None
        fake_popen.wait.return_value = 0

        def _fake_start(self: driver.ManagedRedisServer) -> None:
            """Redirect ManagedRedisServer to the in-memory RESP server and seed files."""
            self.work_dir.mkdir(parents=True, exist_ok=True)
            self.port = port
            self.proc = fake_popen
            if "--logfile" in self.extra_args:
                lf = self.work_dir / "redis-server.log"
                lf.write_text("Server initialized\nReady to accept connections\n", encoding="utf-8")
                (self.work_dir / "dump.rdb").write_bytes(b"REDIS0012")
                aof_dir = self.work_dir / "appendonlydir"
                aof_dir.mkdir(exist_ok=True)
                (aof_dir / "appendonly.aof.manifest").write_text("file a.aof seq 1 type i\n", encoding="utf-8")

        def _fake_stop(self: driver.ManagedRedisServer, save: bool = False) -> None:
            """No-op stop keeping the shared mini RESP server alive across suites."""
            _ = save
            self._close_stdout()

        def _fake_run_cmd(
            cmd: list[str],
            cwd: Path,
            timeout: float = 180.0,
        ) -> subprocess.CompletedProcess[str]:
            """Simulate external CLI helpers (redis-cli, cmd.exe, redis-check-rdb/aof)."""
            _ = (cwd, timeout)
            joined = " ".join(cmd)
            if "PING" in joined:
                return subprocess.CompletedProcess(cmd, 0, stdout="PONG\n", stderr="")
            if "cmd.exe" in joined:
                return subprocess.CompletedProcess(cmd, 0, stdout="Ready to accept connections\n", stderr="")
            if "check-rdb" in joined:
                return subprocess.CompletedProcess(cmd, 0, stdout="\\o/ RDB looks OK!\n", stderr="")
            return subprocess.CompletedProcess(cmd, 0, stdout="AOF manifest is valid\n", stderr="")

        mod1 = tmp_path / "basics.dll"
        mod1.write_bytes(b"MZ")
        mod2 = tmp_path / "commandfilter.dll"
        mod2.write_bytes(b"MZ")

        with (
            mock.patch.object(driver, "allocate_ephemeral_port", return_value=port),
            mock.patch.object(driver.ManagedRedisServer, "start", _fake_start),
            mock.patch.object(driver.ManagedRedisServer, "stop", _fake_stop),
            mock.patch.object(driver, "run_checked_command", side_effect=_fake_run_cmd),
            mock.patch("time.sleep"),
        ):
            driver.run_protocol_suite(Path("redis-server"), Path("redis-cli"), tmp_path / "w")
            driver.run_lua_suite(Path("redis-server"), tmp_path / "w")
            driver.run_module_suite(Path("redis-server"), mod1, None, tmp_path / "w")
            state["mods"] = 0
            driver.run_module_suite(Path("redis-server"), mod1, mod2, tmp_path / "w", emulator="wine")
            driver.run_persistence_suite(
                Path("redis-server"),
                Path("redis-check-rdb"),
                Path("redis-check-aof"),
                tmp_path / "w",
                emulator="wine",
            )
            driver.run_persistence_suite(
                Path("redis-server"),
                Path("redis-check-rdb"),
                Path("redis-check-aof"),
                tmp_path / "w",
                emulator=None,
            )

        # Missing module validation branches
        with pytest.raises(driver.RedisCtestError):
            driver.run_module_suite(Path("s"), tmp_path / "missing.dll", None, tmp_path / "w")
        with pytest.raises(driver.RedisCtestError):
            driver.run_module_suite(Path("s"), mod1, tmp_path / "missing2.dll", tmp_path / "w")
    finally:
        stop_event.set()
        thread.join(timeout=2.0)


def test_tcl_workspace_and_immutability_and_cli_dispatch(tmp_path: Path) -> None:
    """Verify Tcl workspace mirroring (POSIX & Windows), immutability gate, and CLI main."""
    # Missing test_helper.tcl error
    bad_redis = tmp_path / "bad_redis"
    bad_redis.mkdir()
    with pytest.raises(driver.RedisCtestError):
        driver.prepare_out_of_tree_tcl_workspace(bad_redis, tmp_path / "run0")

    # Valid upstream skeleton
    fake_redis = tmp_path / "redis_src"
    (fake_redis / ".git").mkdir(parents=True)
    (fake_redis / "tests" / "support").mkdir(parents=True)
    (fake_redis / "tests" / "tmp").mkdir(parents=True)
    (fake_redis / "tests" / "test_helper.tcl").write_text("puts ok\n", encoding="utf-8")
    (fake_redis / "tests" / "support" / "server.tcl").write_text("proc tags_acceptable {t e} {}\n", encoding="utf-8")

    # POSIX symlink mode
    ws_posix = driver.prepare_out_of_tree_tcl_workspace(fake_redis, tmp_path / "run_posix")
    assert (ws_posix / "tests" / "test_helper.tcl").exists()

    # Windows copy fallback mode
    with mock.patch("scripts.redis_ctest_driver.os.name", "nt"):
        ws_nt = driver.prepare_out_of_tree_tcl_workspace(fake_redis, tmp_path / "run_nt")
        assert (ws_nt / "tests" / "support" / "server.tcl").is_file()

    # Tcl suite both direct and generated launcher modes
    with (
        mock.patch.object(driver.ManagedRedisServer, "start"),
        mock.patch.object(driver.ManagedRedisServer, "stop"),
        mock.patch.object(
            driver,
            "run_checked_command",
            return_value=subprocess.CompletedProcess(["tclsh"], 0, stdout="ok", stderr=""),
        ) as mock_tcl_cmd,
    ):
        driver.run_tcl_suite(
            Path("redis-server"),
            fake_redis,
            Path("tclsh"),
            "unit/protocol",
            tmp_path / "wtcl",
            tcl_only=None,
            use_generated_launcher=False,
        )
        driver.run_tcl_suite(
            Path("redis-server"),
            fake_redis,
            Path("tclsh"),
            "unit/type/hash-field-expire",
            tmp_path / "wtcl",
            tcl_only="HEXPIRE test",
            use_generated_launcher=True,
            emulator="wine",
        )
        assert mock_tcl_cmd.call_count == 2

    # Immutability suite: non-git error, dirty error, clean pass
    with pytest.raises(driver.RedisCtestError):
        driver.run_immutability_suite(bad_redis)

    with mock.patch.object(
        driver,
        "run_checked_command",
        return_value=subprocess.CompletedProcess(["git"], 0, stdout=" M src/server.c\n", stderr=""),
    ):
        with pytest.raises(driver.RedisCtestError) as exc_dirty:
            driver.run_immutability_suite(fake_redis)
        assert exc_dirty.value.code == driver.DriverErrorCode.IMMUTABILITY_VIOLATION

    with mock.patch.object(
        driver,
        "run_checked_command",
        return_value=subprocess.CompletedProcess(["git"], 0, stdout="", stderr=""),
    ):
        assert (
            driver.main(
                [
                    "--suite",
                    "immutability",
                    "--redis-source-dir",
                    str(fake_redis),
                    "--work-root",
                    str(tmp_path / "wim"),
                ]
            )
            == 0
        )

    # CLI dispatch branches & error return code
    assert (
        driver.main(
            [
                "--suite",
                "protocol",
                "--work-root",
                str(tmp_path / "werr"),
            ]
        )
        == 1
    )

    with (
        mock.patch.object(driver, "run_protocol_suite") as m_proto,
        mock.patch.object(driver, "run_lua_suite") as m_lua,
        mock.patch.object(driver, "run_module_suite") as m_mod,
        mock.patch.object(driver, "run_persistence_suite") as m_pers,
        mock.patch.object(driver, "run_tcl_suite") as m_tcl,
    ):
        base = ["--redis-server", "s", "--work-root", str(tmp_path / "wd")]
        assert driver.main(["--suite", "protocol", "--redis-cli", "c", *base]) == 0
        assert driver.main(["--suite", "lua", *base]) == 0
        assert driver.main(["--suite", "module", "--module-lib", "m.dll", *base]) == 0
        assert (
            driver.main(
                [
                    "--suite",
                    "persistence",
                    "--check-rdb",
                    "r",
                    "--check-aof",
                    "a",
                    *base,
                ]
            )
            == 0
        )
        assert (
            driver.main(
                [
                    "--suite",
                    "tcl-launcher",
                    "--redis-source-dir",
                    str(fake_redis),
                    "--tclsh",
                    "tclsh",
                    "--tcl-unit",
                    "unit/protocol",
                    *base,
                ]
            )
            == 0
        )
        # Missing --tcl-unit branch
        assert driver.main(["--suite", "tcl", *base]) == 1
        assert m_proto.called and m_lua.called and m_mod.called and m_pers.called and m_tcl.called

    # Unknown suite defensive branch
    bad_ns = argparse.Namespace(suite="unknown", work_root=tmp_path, emulator=None, redis_server=Path("s"))
    with pytest.raises(driver.RedisCtestError):
        driver.dispatch_suite(bad_ns)
