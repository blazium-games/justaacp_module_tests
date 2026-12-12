extends AutoworkTest

## Terminal capability: the agent creates a process through the host, waits for
## its exit, reads its output, and releases it. The mock agent records each
## host response in the record file.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const TERMINAL_SIGNALS: PackedStringArray = ["session_ready", "prompt_completed", "protocol_error"]


func _start(tag: String, helpers: Helpers, log: Helpers.SignalLog) -> Array:
	var record := Helpers.fresh_record_path(tag)
	var client := JustAACPClient.new()
	Helpers.watch(client, TERMINAL_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	return [client, record]


func test_terminal_create_wait_output_release_round_trip() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("terminal", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__terminal__")
	var done := await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0, 30.0)
	assert_true(done, "the terminal round trip should complete the prompt")

	var records := Helpers.read_records(record)
	var created: Dictionary = Helpers.client_response_for(records, "terminal/create").get("message", {})
	assert_true(created.has("result"), "terminal/create should succeed: " + str(created))
	var terminal_id := str(created.get("result", {}).get("terminalId", ""))
	assert_false(terminal_id.is_empty(), "terminal/create should return a terminalId")

	var waited: Dictionary = Helpers.client_response_for(records, "terminal/wait_for_exit").get("message", {})
	assert_eq(int(waited.get("result", {}).get("exitCode", -1)), 0, "the spawned command should exit with code 0")
	assert_false(bool(waited.get("result", {}).get("timedOut", true)), "wait_for_exit should not time out")

	var output_message: Dictionary = Helpers.client_response_for(records, "terminal/output").get("message", {})
	assert_true(str(output_message.get("result", {}).get("output", "")).contains("term-ok"), "terminal/output should include the command output")

	assert_true(Helpers.client_response_for(records, "terminal/release").has("message"), "terminal/release should be answered")
	assert_eq(log.count("protocol_error"), 0, "the terminal round trip should not raise protocol errors")
	client.stop_agent()
	client.free()
