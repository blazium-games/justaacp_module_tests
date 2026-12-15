extends AutoworkTest

## Direct stdio transport: handshake, shutdown, crash, non-JSON output, and
## protocol errors. These suites use the mock agent directly; the official CLI
## proxy path is covered by test_justaacp_official_cli.gd.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const LIFECYCLE_SIGNALS: PackedStringArray = [
	"connected", "initialized", "disconnected", "session_ready",
	"stderr_received", "protocol_error", "prompt_completed",
]


func _skip_without_python() -> bool:
	if Helpers.python_available():
		return false
	pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
	return true


func test_direct_handshake_reaches_session_ready() -> void:
	if _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("lifecycle_handshake")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, LIFECYCLE_SIGNALS, log)

	var err: int = client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	assert_eq(err, OK, "start_agent should launch the mock agent")
	assert_true(client.is_connected_to_agent(), "client should report connected right after launch")
	assert_eq(log.count("connected"), 1, "connected should be emitted once")

	var ready := await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	assert_true(ready, "session_ready should arrive after initialize and session/new")
	assert_true(client.is_initialized(), "client should be initialized after the handshake")
	assert_eq(client.get_session_id(), "mock-session-1", "session id should come from session/new")
	assert_eq(log.args("session_ready")[0], "mock-session-1", "session_ready should carry the session id")
	assert_eq(client.get_current_mode(), "code", "current mode should come from session/new modes")
	assert_eq(client.get_config_options().size(), 1, "session/new configOptions should be stored")

	var init_info = log.args("initialized")[0]
	assert_true(init_info is Dictionary, "initialized should carry the initialize result")
	if init_info is Dictionary:
		assert_eq(str(init_info.get("agentInfo", {}).get("name", "")), "mock-acp-agent")

	client.stop_agent()
	assert_false(client.is_connected_to_agent(), "stop_agent should disconnect the client")
	client.free()


func test_stop_agent_is_idempotent() -> void:
	if _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("lifecycle_stop")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, LIFECYCLE_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	client.stop_agent()
	client.stop_agent()
	assert_false(client.is_connected_to_agent(), "second stop_agent should be harmless")
	client.free()


func test_agent_exit_emits_disconnected() -> void:
	if _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("lifecycle_crash")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, LIFECYCLE_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)

	client.send_session_prompt("__exit__")
	var disconnected := await helpers.pump_until(self, func(): return log.count("disconnected") > 0)
	assert_true(disconnected, "an agent that exits should emit disconnected")
	assert_false(client.is_connected_to_agent(), "client should not report connected after the agent exits")
	if log.count("disconnected") > 0:
		assert_false(str(log.args("disconnected")[0]).is_empty(), "disconnected should carry a reason")
	client.stop_agent()
	client.free()


func test_non_json_stdout_is_reported_without_breaking_session() -> void:
	if _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("lifecycle_noise")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, LIFECYCLE_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record, PackedStringArray(["--noise"])), Helpers.project_root())

	var ready := await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	assert_true(ready, "a non-JSON banner line should not stop the handshake")
	var saw_noise := false
	if log.count("stderr_received") > 0:
		saw_noise = str(log.args("stderr_received")[0]).contains("this line is not JSON")
	assert_true(saw_noise, "non-JSON stdout should surface through stderr_received")
	client.stop_agent()
	client.free()


func test_agent_error_response_emits_protocol_error() -> void:
	if _skip_without_python():
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("lifecycle_error")
	var client := JustAACPClient.new()
	var log := Helpers.SignalLog.new()
	Helpers.watch(client, LIFECYCLE_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)

	client.send_session_prompt("__error__")
	var raised := await helpers.pump_until(self, func(): return log.count("protocol_error") > 0)
	assert_true(raised, "a JSON-RPC error response should emit protocol_error")
	if log.count("protocol_error") > 0:
		var message := str(log.args("protocol_error")[0])
		assert_true(message.contains("-32000"), "protocol_error should include the error code")
		assert_true(message.contains("mock prompt failure"), "protocol_error should include the error message")
	assert_eq(log.count("prompt_completed"), 0, "a failed prompt should not emit prompt_completed")
	client.stop_agent()
	client.free()
