#!/usr/bin/env python3
"""External commandline E2E test suite for Blazium JustAACP + blazium-cli + live JustAMCP flows.

Usage:
    python scripts/test_justaacp_cli_flows.py --blazium-exe <path> --blazium-cli <path> --project-dir <path>
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.parse
from pathlib import Path
from typing import IO


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def is_port_open(host: str, port: int, timeout: float = 0.25) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def _read_log_tail(log_file: IO[bytes] | None) -> str:
    if log_file is None:
        return ""
    try:
        log_file.flush()
        log_file.seek(0)
        return log_file.read().decode("utf-8", "replace")[-2000:]
    except OSError:
        return ""


def wait_for_server(
    port: int,
    proc: subprocess.Popen[bytes],
    timeout: float = 120.0,
    log_file: IO[bytes] | None = None,
) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(
                f"Blazium exited prematurely with code {proc.returncode}\n"
                f"OUTPUT:\n{_read_log_tail(log_file)}"
            )
        if is_port_open("127.0.0.1", port, timeout=0.3):
            return
        time.sleep(0.25)
    raise TimeoutError(
        f"Timed out waiting for MCP server on 127.0.0.1:{port}\n"
        f"OUTPUT:\n{_read_log_tail(log_file)}"
    )


def stop_proc(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)


def run_cli(cli_exe: Path, args: list[str], env: dict[str, str] | None = None, timeout: float = 30.0) -> subprocess.CompletedProcess[bytes]:
    merged_env = dict(os.environ)
    if env:
        merged_env.update(env)
    return subprocess.run(
        [str(cli_exe)] + args,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=merged_env,
        timeout=timeout,
        check=False,
    )


def test_cli_help(cli_exe: Path) -> None:
    print("[TEST] blazium-cli --help / acp --help / mcp --help")
    for sub in ([["--help"], ["acp", "--help"], ["mcp", "--help"]]):
        res = run_cli(cli_exe, sub)
        assert res.returncode == 0, f"blazium-cli {' '.join(sub)} failed: rc={res.returncode} stderr={res.stderr!r}"


def test_acp_run_failure_and_timeout_flows(cli_exe: Path, project_dir: Path) -> None:
    mock_agent = project_dir / "tests" / "fixtures" / "mock_acp_agent.py"
    assert mock_agent.is_file(), f"mock_acp_agent.py missing: {mock_agent}"

    print("[TEST] blazium-cli acp run handles __error__")
    res_err = run_cli(
        cli_exe,
        [
            "acp", "run",
            "--command", sys.executable,
            "--args", str(mock_agent),
            "--prompt", "__error__",
            "--cwd", str(project_dir),
            "--policy", "auto-safe",
            "--timeout", "20s",
        ],
    )
    assert res_err.returncode != 0, f"acp run __error__ should exit non-zero, got 0: {res_err.stdout!r}"

    print("[TEST] blazium-cli acp run handles __exit__ (agent crash)")
    res_crash = run_cli(
        cli_exe,
        [
            "acp", "run",
            "--command", sys.executable,
            "--args", str(mock_agent),
            "--prompt", "__exit__",
            "--cwd", str(project_dir),
            "--policy", "auto-safe",
            "--timeout", "20s",
        ],
    )
    assert res_crash.returncode != 0, f"acp run __exit__ should exit non-zero, got 0: {res_crash.stdout!r}"

    print("[TEST] blazium-cli acp run enforces --timeout on slow agent")
    t0 = time.monotonic()
    res_to = run_cli(
        cli_exe,
        [
            "acp", "run",
            "--command", sys.executable,
            "--args", str(mock_agent),
            "--prompt", "__sleep__:12",
            "--cwd", str(project_dir),
            "--policy", "auto-safe",
            "--timeout", "2s",
        ],
        timeout=15.0,
    )
    elapsed = time.monotonic() - t0
    assert res_to.returncode != 0, f"acp run timeout should exit non-zero, got 0"
    assert elapsed < 10.0, f"acp run timeout took too long: {elapsed:.2f}s"


def test_live_editor_doctor_and_proxy_mcp_call(blazium_exe: Path, cli_exe: Path, project_dir: Path) -> None:
    mock_agent = project_dir / "tests" / "fixtures" / "mock_acp_agent.py"
    port = find_free_port()
    mcp_url = f"http://127.0.0.1:{port}/mcp"

    cid = "ci_acp_id"
    csec = "ci_acp_secret"
    print(f"[TEST] Launching headless editor with JustAMCP on {mcp_url}")
    log_file = tempfile.TemporaryFile()
    proc = subprocess.Popen(
        [
            str(blazium_exe),
            "--headless",
            "--editor",
            "--path",
            str(project_dir),
            "--enable-mcp",
            "--mcp-port",
            str(port),
            "--mcp-client-id",
            cid,
            "--mcp-client-secret",
            csec,
        ],
        stdout=log_file,
        stderr=subprocess.STDOUT,
    )
    try:
        wait_for_server(port, proc, timeout=150.0, log_file=log_file)
        time.sleep(1.5)

        # Obtain an OAuth Bearer token from /oauth/token for authenticated live MCP calls.
        tok_conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15.0)
        try:
            form = urllib.parse.urlencode(
                {"grant_type": "client_credentials", "client_id": cid, "client_secret": csec}
            )
            tok_conn.request(
                "POST",
                "/oauth/token",
                body=form.encode("utf-8"),
                headers={"Content-Type": "application/x-www-form-urlencoded"},
            )
            tok_resp = tok_conn.getresponse()
            tok_body = tok_resp.read().decode("utf-8", errors="replace")
            assert tok_resp.status == 200, f"POST /oauth/token failed: {tok_resp.status} {tok_body!r}"
            access_token = json.loads(tok_body).get("access_token", "")
            assert access_token, f"/oauth/token missing access_token: {tok_body!r}"
        finally:
            tok_conn.close()

        print("[TEST] blazium-cli doctor --json live ping against running JustAMCP")
        doc_res = run_cli(
            cli_exe,
            ["doctor", "--project-dir", str(project_dir), "--json"],
            env={"BLAZIUM_MCP_URL": mcp_url, "BLAZIUM_MCP_TOKEN": access_token},
            timeout=30.0,
        )
        doc_text = doc_res.stdout.decode("utf-8", errors="replace").strip()
        assert doc_text, f"doctor --json produced empty stdout; stderr={doc_res.stderr!r}"
        parsed_doc = json.loads(doc_text)
        assert isinstance(parsed_doc, (dict, list)), f"doctor --json unexpected JSON: {parsed_doc!r}"

        print("[TEST] blazium-cli acp proxy -> mock agent executes live JustAMCP HTTP tool call")
        proxy_env = dict(os.environ)
        proxy_env["BLAZIUM_MCP_URL"] = mcp_url
        proxy_env["BLAZIUM_MCP_TOKEN"] = access_token
        proxy = subprocess.Popen(
            [
                str(cli_exe),
                "acp",
                "proxy",
                "--cwd",
                str(project_dir),
                "--",
                sys.executable,
                str(mock_agent),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=proxy_env,
        )
        try:
            assert proxy.stdin and proxy.stdout
            msgs = [
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "initialize",
                    "params": {"protocolVersion": 1, "clientCapabilities": {}},
                },
                {
                    "jsonrpc": "2.0",
                    "id": 2,
                    "method": "session/new",
                    "params": {"cwd": str(project_dir), "mcpServers": []},
                },
                {
                    "jsonrpc": "2.0",
                    "id": 3,
                    "method": "session/prompt",
                    "params": {
                        "sessionId": "mock-session-1",
                        "prompt": [{"type": "text", "text": "__mcp_call__:blazium_get_project_info"}],
                    },
                },
            ]
            for m in msgs:
                proxy.stdin.write((json.dumps(m) + "\n").encode("utf-8"))
                proxy.stdin.flush()

            saw_mcp_result = False
            saw_prompt_done = False
            deadline = time.monotonic() + 30.0
            while time.monotonic() < deadline and not saw_prompt_done:
                line = proxy.stdout.readline()
                if not line:
                    break
                text = line.decode("utf-8", errors="replace").strip()
                if not text:
                    continue
                try:
                    obj = json.loads(text)
                except json.JSONDecodeError:
                    continue
                if obj.get("method") == "session/update":
                    upd = obj.get("params", {}).get("update", {})
                    content = upd.get("content", {})
                    chunk_txt = str(content.get("text", "")) if isinstance(content, dict) else ""
                    if chunk_txt.startswith("mcp-result:"):
                        payload = json.loads(chunk_txt[len("mcp-result:"):].strip())
                        assert payload.get("status") == 200, f"Live MCP tool call via proxy failed: {payload!r}"
                        assert "result" in str(payload.get("raw", "")), f"Live MCP tool call missing result: {payload!r}"
                        saw_mcp_result = True
                if obj.get("id") == 3 and "result" in obj:
                    saw_prompt_done = True

            assert saw_mcp_result, "Mock agent never returned live MCP tool call result through acp proxy"
            assert saw_prompt_done, "session/prompt through acp proxy did not complete"
        finally:
            stop_proc(proxy)
    finally:
        stop_proc(proc)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--blazium-exe", required=True, type=Path)
    parser.add_argument("--blazium-cli", required=True, type=Path)
    parser.add_argument("--project-dir", required=True, type=Path)
    args = parser.parse_args()

    test_cli_help(args.blazium_cli)
    test_acp_run_failure_and_timeout_flows(args.blazium_cli, args.project_dir)
    test_live_editor_doctor_and_proxy_mcp_call(args.blazium_exe, args.blazium_cli, args.project_dir)

    print("ALL JUSTAACP CLI E2E FLOWS PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
