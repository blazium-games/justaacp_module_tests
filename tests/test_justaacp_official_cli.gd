extends AutoworkTest

## Showcase and verification of the official blazium-cli:
##   acp presets / acp manifest  (ACP catalogue)
##   doctor --json               (project health)
##   mcp                         (Code-Mode stdio MCP server, 3 tools)
##   acp proxy -- <agent>        (transparent proxy launched by JustAACPClient)
##   acp run                     (headless ACP client against the mock agent)
##
## Every test is pending when blazium-cli or python is unavailable, so the
## suite stays honest on machines that cannot run the official CLI.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const PROXY_SIGNALS: PackedStringArray = ["session_ready", "protocol_error", "disconnected"]


func _skip_without_cli() -> bool:
	if Helpers.cli_available():
		return false
	pending("blazium-cli is not available; set BLAZIUM_CLI_BIN or put blazium-cli on PATH")
	return true


func _skip_without_python() -> bool:
	if Helpers.python_available():
		return false
	pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
	return true


func test_presets_lists_builtin_agents() -> void:
	if _skip_without_cli():
		return
	var result := Helpers.run_cli(PackedStringArray(["acp", "presets", "--json"]))
	assert_eq(int(result["code"]), 0, "acp presets should exit 0")
	var parsed = Helpers.parse_json(str(result["text"]))
	assert_not_null(parsed, "acp presets --json should emit JSON")
	assert_true(str(result["text"]).contains("\"claude\""), "the claude preset should be listed")


func test_manifest_lists_modes_and_slash_commands() -> void:
	if _skip_without_cli():
		return
	var result := Helpers.run_cli(PackedStringArray(["acp", "manifest", "--json"]))
	assert_eq(int(result["code"]), 0, "acp manifest should exit 0")
	var parsed = Helpers.parse_json(str(result["text"]))
	assert_true(parsed is Dictionary, "acp manifest --json should emit an object")
	if parsed is Dictionary:
		var mode_ids: Array = []
		for mode in parsed.get("modes", []):
			mode_ids.append(str(mode.get("id", "")))
		assert_true(mode_ids.has("code"), "the code mode should be in the manifest")
		assert_true(mode_ids.has("architect"), "the architect mode should be in the manifest")


func test_doctor_emits_json_for_the_project() -> void:
	if _skip_without_cli():
		return
	var result := Helpers.run_cli(PackedStringArray([
		"doctor", "--no-ping", "--project-dir", Helpers.project_root(), "--json",
	]))
	assert_ne(int(result["code"]), -1, "doctor should start")
	var parsed = Helpers.parse_json(str(result["text"]))
	assert_not_null(parsed, "doctor --json should emit parseable JSON even when checks warn")


static func _read_lines(stdio: FileAccess, collected: Array, count: int) -> void:
	for i in range(count):
		var line := stdio.get_line()
		if line.is_empty():
			break
		collected.append(line)


func test_mcp_server_exposes_three_code_mode_tools() -> void:
	if _skip_without_cli():
		return
	var pipe := OS.execute_with_pipe(Helpers.cli_path(), PackedStringArray(["mcp"]))
	if pipe.is_empty() or not pipe.has("stdio"):
		assert_true(false, "blazium-cli mcp should start with a stdio pipe")
		return
	var stdio: FileAccess = pipe["stdio"]
	var pid := int(pipe.get("pid", 0))

	stdio.store_line(JSON.stringify({
		"jsonrpc": "2.0", "id": 1, "method": "initialize",
		"params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "justaacp_module_tests", "version": "1.0.0"}},
	}))
	stdio.store_line(JSON.stringify({"jsonrpc": "2.0", "method": "notifications/initialized"}))
	stdio.store_line(JSON.stringify({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}}))
	stdio.flush()

	var collected: Array = []
	var reader := Thread.new()
	reader.start(_read_lines.bind(stdio, collected, 2))
	var deadline := Time.get_ticks_msec() + 20000
	while reader.is_alive() and Time.get_ticks_msec() < deadline:
		await Helpers.main_tree().process_frame
	if reader.is_alive() and pid > 0:
		OS.kill(pid)
	reader.wait_to_finish()
	stdio.close()
	var stderr_pipe = pipe.get("stderr", null)
	if stderr_pipe is FileAccess:
		stderr_pipe.close()
	if pid > 0:
		OS.kill(pid)

	var tool_names: Array = []
	for line in collected:
		var message = Helpers.parse_json(str(line))
		if message is Dictionary and int(message.get("id", -1)) == 2:
			for tool in message.get("result", {}).get("tools", []):
				tool_names.append(str(tool.get("name", "")))
	assert_true(tool_names.has("blazium_search"), "blazium_search should be exposed")
	assert_true(tool_names.has("blazium_inspect"), "blazium_inspect should be exposed")
	assert_true(tool_names.has("blazium_execute"), "blazium_execute should be exposed")
	assert_eq(tool_names.size(), 3, "Code-Mode should expose exactly three tools")


func test_proxy_session_injects_blazium_mcp_servers() -> void:
	if _skip_without_cli() or _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("cli_proxy")
	var log := Helpers.SignalLog.new()
	var client := JustAACPClient.new()
	Helpers.watch(client, PROXY_SIGNALS, log)

	var proxy_args := PackedStringArray([
		"acp", "proxy", "--cwd", Helpers.project_root(), "--",
		Helpers.python_path(), Helpers.mock_agent_path(), "--record", record,
	])
	var err: int = client.start_agent(Helpers.cli_path(), proxy_args, Helpers.project_root())
	assert_eq(err, OK, "start_agent should launch blazium-cli acp proxy")

	var ready := await helpers.pump_until(self, func(): return log.count("session_ready") > 0, 30.0)
	assert_true(ready, "the proxied session should become ready")
	assert_eq(client.get_session_id(), "mock-session-1", "the proxied session id should come from the mock agent")

	var sent := Helpers.find_records(Helpers.read_records(record), "client_to_agent", "session/new")
	assert_false(sent.is_empty(), "the mock agent should receive session/new through the proxy")
	if not sent.is_empty():
		var names: Array = []
		for server in sent[0].get("params", {}).get("mcpServers", []):
			names.append(str(server.get("name", "")))
		assert_true(names.has("blazium"), "the proxy should inject the blazium Code-Mode server")
		assert_true(names.has("justamcp-http"), "the proxy should inject the JustAMCP HTTP server")
	assert_eq(log.count("protocol_error"), 0, "a healthy proxied session should not raise protocol errors")
	client.stop_agent()
	client.free()


func test_acp_run_completes_a_headless_prompt() -> void:
	if _skip_without_cli() or _skip_without_python():
		return
	var result := Helpers.run_cli(PackedStringArray([
		"acp", "run",
		"--command", Helpers.python_path(),
		"--args", Helpers.mock_agent_path(),
		"--prompt", "hello from justaacp",
		"--cwd", Helpers.project_root(),
		"--policy", "auto-safe",
		"--timeout", "60s",
	]))
	assert_eq(int(result["code"]), 0, "acp run should exit 0 for a completed prompt")
	assert_true(str(result["text"]).contains("mock-acp reply: hello from justaacp"), "acp run should print the agent reply")
