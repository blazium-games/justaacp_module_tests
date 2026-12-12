extends AutoworkTest

## Agent-initiated requests: session/request_permission, elicitation/create,
## and unsupported client methods. The mock agent records the client's
## responses so each test can check the exact JSON-RPC result.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const REQUEST_SIGNALS := PackedStringArray([
	"session_ready", "permission_requested", "elicitation_requested",
	"prompt_completed", "protocol_error",
])


func _start(tag: String, helpers: Helpers, log: Helpers.SignalLog) -> Array:
	var record := Helpers.fresh_record_path(tag)
	var client := JustAACPClient.new()
	Helpers.watch(client, REQUEST_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	return [client, record]


func test_permission_request_selected_option() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("perm_selected", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__permission__")
	var asked := await helpers.pump_until(self, func(): return log.count("permission_requested") > 0)
	assert_true(asked, "session/request_permission should emit permission_requested")
	if log.count("permission_requested") > 0:
		var request_id = log.args("permission_requested")[0]
		var params = log.args("permission_requested")[1]
		assert_true(params is Dictionary and params.get("options", []).size() == 2, "permission_requested should carry the two options")
		client.respond_permission(request_id, "selected", "allow-once")

	var done := await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	assert_true(done, "the prompt should complete after the permission answer")
	var response := Helpers.client_response_for(Helpers.read_records(record), "session/request_permission")
	var outcome: Dictionary = response.get("message", {}).get("result", {}).get("outcome", {})
	assert_eq(str(outcome.get("outcome", "")), "selected", "selected permission should be answered as selected")
	assert_eq(str(outcome.get("optionId", "")), "allow-once", "the chosen option id should be echoed back")
	client.stop_agent()
	client.free()


func test_permission_request_cancelled() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("perm_cancelled", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__permission__")
	await helpers.pump_until(self, func(): return log.count("permission_requested") > 0)
	if log.count("permission_requested") > 0:
		client.respond_permission(log.args("permission_requested")[0], "cancelled")

	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var response := Helpers.client_response_for(Helpers.read_records(record), "session/request_permission")
	var outcome: Dictionary = response.get("message", {}).get("result", {}).get("outcome", {})
	assert_eq(str(outcome.get("outcome", "")), "cancelled", "cancelled permission should be answered as cancelled")
	assert_false(outcome.has("optionId"), "cancelled permission should not carry an option id")
	client.stop_agent()
	client.free()


func test_elicitation_accept_with_content() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("elicit_accept", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__elicit__")
	await helpers.pump_until(self, func(): return log.count("elicitation_requested") > 0)
	assert_gte(log.count("elicitation_requested"), 1, "elicitation/create should emit elicitation_requested")
	if log.count("elicitation_requested") > 0:
		client.respond_elicitation(log.args("elicitation_requested")[0], "accept", {"name": "Player1"})

	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var response := Helpers.client_response_for(Helpers.read_records(record), "elicitation/create")
	var result: Dictionary = response.get("message", {}).get("result", {})
	assert_eq(str(result.get("action", "")), "accept", "accept should be echoed as the action")
	assert_eq(str(result.get("content", {}).get("name", "")), "Player1", "accepted content should reach the agent")
	client.stop_agent()
	client.free()


func test_elicitation_decline_has_no_content() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("elicit_decline", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__elicit__")
	await helpers.pump_until(self, func(): return log.count("elicitation_requested") > 0)
	if log.count("elicitation_requested") > 0:
		client.respond_elicitation(log.args("elicitation_requested")[0], "decline")

	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var response := Helpers.client_response_for(Helpers.read_records(record), "elicitation/create")
	var result: Dictionary = response.get("message", {}).get("result", {})
	assert_eq(str(result.get("action", "")), "decline", "decline should be echoed as the action")
	assert_false(result.has("content"), "decline should not carry content")
	client.stop_agent()
	client.free()


func test_unsupported_agent_method_gets_method_not_found() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("unsupported", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__unsupported__")
	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var response := Helpers.client_response_for(Helpers.read_records(record), "mock/unsupported")
	var error: Dictionary = response.get("message", {}).get("error", {})
	assert_eq(int(error.get("code", 0)), -32601, "unknown client methods should be answered with -32601")
	assert_true(str(error.get("message", "")).contains("mock/unsupported"), "the error should name the unsupported method")
	client.stop_agent()
	client.free()
