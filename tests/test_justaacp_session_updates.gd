extends AutoworkTest

## Verifies every session/update kind the engine client routes to signals, the
## prompt lifecycle, mode and config changes, load/list, and cancel.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const UPDATE_SIGNALS: PackedStringArray = [
	"session_ready", "agent_message_chunk", "agent_thought_chunk", "tool_call_updated",
	"plan_updated", "commands_updated", "mode_updated", "config_options_updated",
	"usage_updated", "prompt_completed", "disconnected", "protocol_error",
]


func _start_ready_client(tag: String, helpers: Helpers, log: Helpers.SignalLog, record: String) -> JustAACPClient:
	var client := JustAACPClient.new()
	Helpers.watch(client, UPDATE_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	return client


func test_every_session_update_kind_is_routed() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("updates_all")
	var log := Helpers.SignalLog.new()
	var client := _start_ready_client("all", helpers, log, record)

	var ready := await helpers.pump_until(self, func(): return log.count("session_ready") > 0 and log.count("commands_updated") > 0)
	assert_true(ready, "session should become ready and advertise commands")
	assert_eq(client.get_available_commands().size(), 2, "available_commands_update should populate commands")

	client.send_session_prompt("__all__")
	var done := await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	assert_true(done, "prompt_completed should fire after the prompt returns")

	assert_gte(log.count("agent_thought_chunk"), 1, "agent_thought_chunk should be routed")
	assert_gte(log.count("agent_message_chunk"), 1, "agent_message_chunk should be routed")
	assert_eq(str(log.args("agent_message_chunk")[0]), "mock-acp reply: __all__", "message chunk text should be extracted from content")
	assert_gte(log.count("tool_call_updated"), 2, "tool_call and tool_call_update should both route to tool_call_updated")
	assert_gte(log.count("plan_updated"), 1, "plan should route to plan_updated")
	assert_gte(log.count("mode_updated"), 2, "session/new and current_mode_update should both route to mode_updated")
	assert_gte(log.count("config_options_updated"), 2, "session/new and config_option_update should both emit config_options_updated")
	assert_gte(log.count("usage_updated"), 1, "usage_update should route to usage_updated")

	var result = log.args("prompt_completed")[0]
	assert_true(result is Dictionary, "prompt_completed should carry the prompt result")
	if result is Dictionary:
		assert_eq(str(result.get("stopReason", "")), "end_turn", "a normal prompt should end with end_turn")

	var tool_update = log.args("tool_call_updated")[0]
	assert_true(tool_update is Dictionary, "tool_call_updated should carry the update dictionary")
	client.stop_agent()
	client.free()


func test_set_mode_and_set_config_option_update_client_state() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("updates_mode")
	var log := Helpers.SignalLog.new()
	var client := _start_ready_client("mode", helpers, log, record)
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)

	client.send_session_set_mode("architect")
	var mode_changed := await helpers.pump_until(self, func(): return client.get_current_mode() == "architect")
	assert_true(mode_changed, "session/set_mode should update the current mode")

	client.send_session_set_config_option("model", "mock-large")
	var config_changed := await helpers.pump_until(self, func():
		var options := client.get_config_options()
		return options.size() > 0 and str(options[0].get("currentValue", "")) == "mock-large")
	assert_true(config_changed, "session/set_config_option should refresh config options")

	var records := Helpers.read_records(record)
	assert_false(Helpers.find_records(records, "client_to_agent", "session/set_mode").is_empty(), "agent should receive session/set_mode")
	assert_false(Helpers.find_records(records, "client_to_agent", "session/set_config_option").is_empty(), "agent should receive session/set_config_option")
	client.stop_agent()
	client.free()


func test_cancel_is_forwarded_and_affects_next_stop_reason() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("updates_cancel")
	var log := Helpers.SignalLog.new()
	var client := _start_ready_client("cancel", helpers, log, record)
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)

	client.send_session_cancel()
	client.send_session_prompt("after cancel")
	var done := await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	assert_true(done, "prompt after cancel should still complete")
	if log.count("prompt_completed") > 0:
		var result = log.args("prompt_completed")[0]
		assert_eq(str(result.get("stopReason", "")) if result is Dictionary else "", "cancelled", "agent should report cancelled after session/cancel")

	var records := Helpers.read_records(record)
	assert_false(Helpers.find_records(records, "client_to_agent", "session/cancel").is_empty(), "session/cancel should be sent as a notification")
	client.stop_agent()
	client.free()


func test_session_load_and_list_round_trip() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var record := Helpers.fresh_record_path("updates_load")
	var log := Helpers.SignalLog.new()
	var client := _start_ready_client("load", helpers, log, record)
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)

	client.send_session_list()
	client.send_session_load("mock-session-1", Helpers.project_root())
	var reloaded := await helpers.pump_until(self, func(): return log.count("session_ready") >= 2)
	assert_true(reloaded, "session/load should emit session_ready again")
	assert_eq(client.get_session_id(), "mock-session-1", "loaded session id should be active")
	assert_eq(log.count("protocol_error"), 0, "list and load should not raise protocol errors")

	var records := Helpers.read_records(record)
	assert_false(Helpers.find_records(records, "client_to_agent", "session/list").is_empty(), "agent should receive session/list")
	var load_records := Helpers.find_records(records, "client_to_agent", "session/load")
	assert_false(load_records.is_empty(), "agent should receive session/load")
	if not load_records.is_empty():
		assert_eq(str(load_records[0].get("params", {}).get("sessionId", "")), "mock-session-1")
	client.stop_agent()
	client.free()
