#!/usr/bin/env python3
"""Deterministic mock ACP agent used by justaacp_module_tests.

Speaks NDJSON JSON-RPC 2.0 over stdin/stdout, the same transport the Blazium
JustAACP client uses. It needs no API keys and no network access.

Behaviour is driven by the text of session/prompt requests:

  any prompt          -> agent_thought_chunk + agent_message_chunk + end_turn
  __all__             -> tool_call, tool_call_update (diff), plan, usage_update,
                         config_option_update, current_mode_update
  __fs_read__:<path>  -> client request fs/read_text_file, response recorded
  __fs_write__:<path>|<content>
                      -> client request fs/write_text_file, response recorded
  __permission__      -> client request session/request_permission, response recorded
  __elicit__          -> client request elicitation/create, response recorded
  __unsupported__     -> client request with an unknown method (expects -32601)
  __terminal__        -> terminal/create, wait_for_exit, output, release round trip
  __error__           -> JSON-RPC error response to session/prompt
  __exit__            -> process exits with status 3 (simulates a crash)

Every message received from the client and every client response is appended
to the file passed with --record (one JSON object per line) so GDScript tests
can assert on what the client actually sent.

Other arguments:
  --noise   print one non-JSON line on stdout before the handshake
"""

import argparse
import http.client
import json
import os
import re
import sys
import time
import urllib.parse

SESSION_ID = "mock-session-1"
PROTOCOL_VERSION = 1

_state = {
	"record_path": None,
	"mode": "code",
	"model": "mock-small",
	"cancelled": False,
	"next_request_id": 1000,
	"mcp_servers": [],
}


def _call_injected_mcp_tool(tool_name):
	target = None
	for srv in _state.get("mcp_servers", []):
		if isinstance(srv, dict) and str(srv.get("url", "")).startswith(("http://", "https://")):
			target = srv
			break
	if not target:
		env_url = os.environ.get("BLAZIUM_MCP_URL", "")
		if env_url.startswith(("http://", "https://")):
			target = {"url": env_url, "headers": []}
		else:
			return {"error": "no http mcp server injected", "mcp_servers": _state.get("mcp_servers", [])}

	parsed = urllib.parse.urlparse(str(target["url"]))
	host = parsed.hostname or "127.0.0.1"
	port = parsed.port or 80
	path = parsed.path or "/mcp"
	base_headers = {
		"Content-Type": "application/json",
		"Accept": "application/json, text/event-stream",
		"MCP-Protocol-Version": "2025-03-26",
	}
	for h in target.get("headers", []) or []:
		if isinstance(h, dict) and h.get("name") and h.get("value"):
			base_headers[str(h["name"])] = str(h["value"])
	if "Authorization" not in base_headers and os.environ.get("BLAZIUM_MCP_TOKEN"):
		base_headers["Authorization"] = "Bearer " + os.environ["BLAZIUM_MCP_TOKEN"]

	def _post(body_obj, sid=None):
		hdrs = dict(base_headers)
		if sid:
			hdrs["MCP-Session-Id"] = sid
		conn = http.client.HTTPConnection(host, port, timeout=15.0)
		try:
			conn.request("POST", path, body=json.dumps(body_obj).encode("utf-8"), headers=hdrs)
			resp = conn.getresponse()
			raw = resp.read().decode("utf-8", errors="replace")
			rh = {k.lower(): v for k, v in resp.getheaders()}
			return resp.status, rh, raw
		finally:
			conn.close()

	st, rh, raw = _post({
		"jsonrpc": "2.0",
		"id": 1,
		"method": "initialize",
		"params": {
			"protocolVersion": "2025-03-26",
			"capabilities": {},
			"clientInfo": {"name": "mock-acp-agent", "version": "1.0.0"},
		},
	})
	sid = rh.get("mcp-session-id", "")
	if st != 200 or not sid:
		return {"error": f"initialize failed status={st}", "raw": raw[:300]}

	_post({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}}, sid=sid)
	st2, _, raw2 = _post({
		"jsonrpc": "2.0",
		"id": 2,
		"method": "tools/call",
		"params": {"name": tool_name, "arguments": {}},
	}, sid=sid)
	return {"status": st2, "raw": raw2[:2000]}


def _record(entry):
	path = _state["record_path"]
	if not path:
		return
	with open(path, "a", encoding="utf-8", newline="\n") as handle:
		handle.write(json.dumps(entry, sort_keys=True) + "\n")


def _send(message):
	sys.stdout.write(json.dumps(message) + "\n")
	sys.stdout.flush()


def _notify(method, params):
	_send({"jsonrpc": "2.0", "method": method, "params": params})


def _update(payload):
	_notify("session/update", {"sessionId": SESSION_ID, "update": payload})


def _respond(request_id, result=None, error=None):
	message = {"jsonrpc": "2.0", "id": request_id}
	if error is not None:
		message["error"] = error
	else:
		message["result"] = result if result is not None else {}
	_send(message)


def _config_options():
	return [
		{
			"id": "model",
			"name": "Model",
			"type": "select",
			"currentValue": _state["model"],
			"options": [
				{"value": "mock-small", "name": "Mock Small"},
				{"value": "mock-large", "name": "Mock Large"},
			],
		}
	]


def _modes():
	return {
		"currentModeId": _state["mode"],
		"availableModes": [
			{"id": "code", "name": "Code"},
			{"id": "architect", "name": "Architect"},
			{"id": "readonly", "name": "Read only"},
		],
	}


def _parse(line):
	text = line.strip()
	if not text:
		return None
	try:
		message = json.loads(text)
	except ValueError:
		return None
	if not isinstance(message, dict):
		return None
	return message


def _request_client(method, params):
	"""Send a request to the client and block until its response arrives."""
	_state["next_request_id"] += 1
	request_id = _state["next_request_id"]
	_send({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params})
	while True:
		line = sys.stdin.readline()
		if not line:
			sys.exit(0)
		message = _parse(line)
		if message is None:
			_record({"direction": "client_raw", "line": line.strip()})
			continue
		if message.get("id") == request_id and ("result" in message or "error" in message):
			_record({"direction": "client_response", "method": method, "message": message})
			return message
		_record({"direction": "client_message", "message": message})


def _prompt_text(params):
	chunks = []
	for block in params.get("prompt", []) or []:
		if isinstance(block, dict) and block.get("type") == "text":
			chunks.append(str(block.get("text", "")))
	return "\n".join(chunks)


def _handle_prompt(request_id, params):
	text = _prompt_text(params)
	if "__exit__" in text:
		sys.exit(3)
	if "__error__" in text:
		_respond(request_id, error={"code": -32000, "message": "mock prompt failure"})
		return

	sleep_match = re.search(r"__sleep__:(\d+(?:\.\d+)?)", text)
	if sleep_match:
		time.sleep(float(sleep_match.group(1)))

	mcp_match = re.search(r"__mcp_call__:(\S+)", text)
	if mcp_match:
		mcp_res = _call_injected_mcp_tool(mcp_match.group(1))
		_record({"direction": "mcp_tool_call", "tool": mcp_match.group(1), "response": mcp_res})
		_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "mcp-result: " + json.dumps(mcp_res)}})

	_update({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "Considering the request."}})
	_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "mock-acp reply: " + text}})

	if "__all__" in text:
		_update({
			"sessionUpdate": "tool_call",
			"toolCallId": "tool-1",
			"title": "Edit mock script",
			"kind": "edit",
			"status": "pending",
		})
		_update({
			"sessionUpdate": "tool_call_update",
			"toolCallId": "tool-1",
			"status": "completed",
			"content": [{
				"type": "diff",
				"path": "res://scripts/mock.gd",
				"oldText": "return 1",
				"newText": "return 2",
			}],
		})
		_update({
			"sessionUpdate": "plan",
			"entries": [
				{"content": "Read the script", "priority": "high", "status": "completed"},
				{"content": "Apply the change", "priority": "medium", "status": "in_progress"},
			],
		})
		_update({"sessionUpdate": "usage_update", "used": 42, "size": 1000})
		_update({"sessionUpdate": "config_option_update", "configOptions": _config_options()})
		_update({"sessionUpdate": "current_mode_update", "currentModeId": _state["mode"]})

	match = re.search(r"__fs_read__:(\S+)", text)
	if match:
		_request_client("fs/read_text_file", {"sessionId": SESSION_ID, "path": match.group(1)})

	match = re.search(r"__fs_write__:([^|\s]+)\|(.*)", text, re.S)
	if match:
		_request_client("fs/write_text_file", {
			"sessionId": SESSION_ID,
			"path": match.group(1),
			"content": match.group(2),
		})

	if "__permission__" in text:
		_request_client("session/request_permission", {
			"sessionId": SESSION_ID,
			"toolCall": {"toolCallId": "tool-permission", "title": "Run mock tool", "kind": "execute"},
			"options": [
				{"optionId": "allow-once", "name": "Allow once", "kind": "allow_once"},
				{"optionId": "reject-once", "name": "Reject", "kind": "reject_once"},
			],
		})

	if "__elicit__" in text:
		_request_client("elicitation/create", {
			"sessionId": SESSION_ID,
			"message": "Pick a name for the new node",
			"requestedSchema": {
				"type": "object",
				"properties": {"name": {"type": "string"}},
				"required": ["name"],
			},
		})

	if "__unsupported__" in text:
		_request_client("mock/unsupported", {"sessionId": SESSION_ID})

	if "__terminal__" in text:
		created = _request_client("terminal/create", {
			"sessionId": SESSION_ID,
			"command": sys.executable,
			"args": ["-c", "print('term-ok')"],
		})
		terminal_id = str(created.get("result", {}).get("terminalId", ""))
		if terminal_id:
			_request_client("terminal/wait_for_exit", {"sessionId": SESSION_ID, "terminalId": terminal_id})
			_request_client("terminal/output", {"sessionId": SESSION_ID, "terminalId": terminal_id})
			_request_client("terminal/release", {"sessionId": SESSION_ID, "terminalId": terminal_id})

	stop_reason = "cancelled" if _state["cancelled"] else "end_turn"
	_state["cancelled"] = False
	_respond(request_id, {"stopReason": stop_reason})


def _handle(message):
	method = message.get("method")
	request_id = message.get("id")
	params = message.get("params") or {}
	_record({"direction": "client_to_agent", "method": method, "id": request_id, "params": params})

	if method == "initialize":
		_respond(request_id, {
			"protocolVersion": PROTOCOL_VERSION,
			"agentCapabilities": {
				"loadSession": True,
				"promptCapabilities": {"image": False, "audio": False, "embeddedContext": False},
			},
			"agentInfo": {"name": "mock-acp-agent", "version": "1.0.0"},
			"authMethods": [],
		})
	elif method == "session/new":
		_state["mcp_servers"] = list(params.get("mcpServers", []) or [])
		_respond(request_id, {
			"sessionId": SESSION_ID,
			"modes": _modes(),
			"configOptions": _config_options(),
		})
		_update({
			"sessionUpdate": "available_commands_update",
			"availableCommands": [
				{"name": "explain", "description": "Explain the selected code"},
				{"name": "verify", "description": "Run the verification suite"},
			],
		})
	elif method == "session/load":
		_respond(request_id, {
			"sessionId": params.get("sessionId", SESSION_ID),
			"modes": _modes(),
			"configOptions": _config_options(),
		})
	elif method == "session/list":
		_respond(request_id, {
			"sessions": [{
				"sessionId": SESSION_ID,
				"cwd": params.get("cwd", ""),
				"title": "Mock session",
			}],
		})
	elif method == "session/prompt":
		_handle_prompt(request_id, params)
	elif method == "session/cancel":
		_state["cancelled"] = True
	elif method == "session/set_mode":
		_state["mode"] = str(params.get("modeId", _state["mode"]))
		_respond(request_id, {})
		_update({"sessionUpdate": "current_mode_update", "currentModeId": _state["mode"]})
	elif method == "session/set_config_option":
		if str(params.get("configId", "")) == "model":
			_state["model"] = str(params.get("value", _state["model"]))
		_respond(request_id, {"configOptions": _config_options()})
	elif request_id is not None:
		_respond(request_id, error={"code": -32601, "message": "Method not found: " + str(method)})


def main():
	parser = argparse.ArgumentParser(description="Mock ACP agent for justaacp_module_tests")
	parser.add_argument("--record", default="", help="Append protocol traffic to this file")
	parser.add_argument("--noise", action="store_true", help="Print a non-JSON line before the handshake")
	args = parser.parse_args()

	sys.stdout.reconfigure(newline="\n")
	_state["record_path"] = args.record or None

	if args.noise:
		sys.stdout.write("mock-acp-agent: this line is not JSON\n")
		sys.stdout.flush()

	for line in sys.stdin:
		message = _parse(line)
		if message is None:
			_record({"direction": "client_raw", "line": line.strip()})
			continue
		if "method" not in message and ("result" in message or "error" in message):
			_record({"direction": "client_response", "message": message})
			continue
		_handle(message)

	_record({"direction": "stdin_closed"})


if __name__ == "__main__":
	main()
