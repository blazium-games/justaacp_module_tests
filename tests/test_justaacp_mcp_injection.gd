extends AutoworkTest

## MCP server injection on session/new. The engine client always adds the
## blazium-cli Code-Mode stdio server, and adds the live editor JustAMCP HTTP
## server when it is running. The mock agent records the params it receives.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")


func _find_server(servers: Array, server_name: String) -> Dictionary:
	for server in servers:
		if server is Dictionary and str(server.get("name", "")) == server_name:
			return server
	return {}


func test_build_session_new_params_injects_cli_code_mode_server() -> void:
	var client := JustAACPClient.new()
	client.set_workspace_root(Helpers.project_root())
	var params := client.build_session_new_params(Helpers.project_root())

	assert_true(params.has("cwd"), "session/new params should include cwd")
	assert_true(params.has("mcpServers"), "session/new params should include mcpServers")
	var servers: Array = params.get("mcpServers", [])
	var cli_server := _find_server(servers, "blazium-cli-mcp")
	assert_false(cli_server.is_empty(), "the blazium-cli Code-Mode server should always be injected")
	if not cli_server.is_empty():
		var expected_command := "blazium-cli.exe" if OS.has_feature("windows") else "blazium-cli"
		assert_eq(str(cli_server.get("command", "")), expected_command, "the injected command should be the platform blazium-cli binary")
		assert_eq(cli_server.get("args", []), ["mcp"], "the injected server should run the mcp subcommand")
	client.free()


func test_editor_jsonrpc_server_is_injected_only_while_running() -> void:
	var client := JustAACPClient.new()
	if not ClassDB.class_exists("JustAMCPServer"):
		var params_nobuild := client.build_session_new_params(Helpers.project_root())
		var editor_nobuild := _find_server(params_nobuild.get("mcpServers", []), "blazium-editor-mcp")
		assert_true(editor_nobuild.is_empty(), "no editor MCP entry should exist when JustAMCP is not built")
		client.free()
		pending("JustAMCP is not built into this editor; the live editor MCP entry was not checked")
		return

	# Instantiate a JustAMCPServer (sets the C++ singleton while alive).
	var srv = ClassDB.instantiate("JustAMCPServer")
	assert_not_null(srv, "JustAMCPServer should instantiate when JustAMCP is built")
	if srv == null:
		client.free()
		return

	# When server is NOT running, blazium-editor-mcp must NOT be injected.
	var params_stopped := client.build_session_new_params(Helpers.project_root())
	var editor_stopped := _find_server(params_stopped.get("mcpServers", []), "blazium-editor-mcp")
	assert_true(editor_stopped.is_empty(), "blazium-editor-mcp must NOT be injected when JustAMCPServer is stopped")

	srv.free()
	client.free()


func test_live_session_new_payload_reaches_agent() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("mcp_payload")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, PackedStringArray(["session_ready"]), log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	assert_eq(log.count("session_ready"), 1, "session should become ready")

	var sent := Helpers.find_records(Helpers.read_records(record), "client_to_agent", "session/new")
	assert_false(sent.is_empty(), "the agent should receive session/new")
	if not sent.is_empty():
		var params: Dictionary = sent[0].get("params", {})
		var servers: Array = params.get("mcpServers", [])
		assert_false(_find_server(servers, "blazium-cli-mcp").is_empty(), "the agent should receive the blazium-cli Code-Mode server")
		assert_eq(str(params.get("cwd", "")).replace("\\", "/"), Helpers.project_root().replace("\\", "/"), "cwd should be the workspace root")
	client.stop_agent()
	client.free()
