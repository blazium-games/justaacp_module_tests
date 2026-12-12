extends AutoworkTest

## Host file access for the agent: reads and writes stay inside the workspace,
## traversal is refused, and high-risk paths are denied unless explicitly allowed.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const WORK_DIR := "tmp/justaacp_fs"
const READ_FILE := "tmp/justaacp_fs/hello.txt"
const WRITE_FILE := "tmp/justaacp_fs/out.txt"
const HIGH_RISK_FILE := ".mcp.json"

const FS_SIGNALS: PackedStringArray = ["session_ready", "prompt_completed", "protocol_error"]


func _start(tag: String, helpers: Helpers, log: Helpers.SignalLog) -> Array:
	var record := Helpers.fresh_record_path(tag)
	var client := JustAACPClient.new()
	Helpers.watch(client, FS_SIGNALS, log)
	client.start_agent(Helpers.python_path(), Helpers.mock_args(record), Helpers.project_root())
	await helpers.pump_until(self, func(): return log.count("session_ready") > 0)
	return [client, record]


func _absolute(relative: String) -> String:
	return Helpers.project_root() + "/" + relative


func _prepare_workspace() -> void:
	DirAccess.make_dir_recursive_absolute(_absolute(WORK_DIR))
	var file := FileAccess.open(_absolute(READ_FILE), FileAccess.WRITE)
	file.store_string("hello fs")
	file.close()
	if FileAccess.file_exists(_absolute(WRITE_FILE)):
		DirAccess.remove_absolute(_absolute(WRITE_FILE))


func _cleanup_workspace() -> void:
	for relative in [READ_FILE, WRITE_FILE, HIGH_RISK_FILE]:
		if FileAccess.file_exists(_absolute(relative)):
			DirAccess.remove_absolute(_absolute(relative))


func _response_for(record: String, method: String) -> Dictionary:
	return Helpers.client_response_for(Helpers.read_records(record), method)


func test_read_inside_workspace_returns_content() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	_prepare_workspace()
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("fs_read", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__fs_read__:" + READ_FILE)
	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var message: Dictionary = _response_for(record, "fs/read_text_file").get("message", {})
	assert_eq(str(message.get("result", {}).get("content", "")), "hello fs", "fs/read_text_file should return the file content")
	client.stop_agent()
	client.free()
	_cleanup_workspace()


func test_read_outside_workspace_is_refused() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("fs_traversal", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__fs_read__:../../outside_workspace.txt")
	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var message: Dictionary = _response_for(record, "fs/read_text_file").get("message", {})
	assert_true(message.has("error"), "reading outside the workspace should be refused with an error")
	assert_false(message.has("result"), "a refused read should not return content")
	client.stop_agent()
	client.free()


func test_write_inside_workspace_persists() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	_prepare_workspace()
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("fs_write", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__fs_write__:" + WRITE_FILE + "|written by agent")
	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var message: Dictionary = _response_for(record, "fs/write_text_file").get("message", {})
	assert_true(message.has("result"), "a permitted write should succeed: " + str(message))
	assert_true(FileAccess.file_exists(_absolute(WRITE_FILE)), "the file should exist on disk after the write")
	if FileAccess.file_exists(_absolute(WRITE_FILE)):
		var file := FileAccess.open(_absolute(WRITE_FILE), FileAccess.READ)
		assert_eq(file.get_as_text(), "written by agent", "the written content should match the request")
		file.close()
	client.stop_agent()
	client.free()
	_cleanup_workspace()


func test_high_risk_write_is_denied_by_default() -> void:
	if not Helpers.python_available():
		pending("python is not available; set BLAZIUM_PYTHON to run the mock agent")
		return
	_cleanup_workspace()
	var helpers := Helpers.new()
	var log := Helpers.SignalLog.new()
	var started: Array = await _start("fs_high_risk", helpers, log)
	var client: JustAACPClient = started[0]
	var record: String = started[1]

	client.send_session_prompt("__fs_write__:" + HIGH_RISK_FILE + "|{}")
	await helpers.pump_until(self, func(): return log.count("prompt_completed") > 0)
	var message: Dictionary = _response_for(record, "fs/write_text_file").get("message", {})
	assert_true(message.has("error"), "writes to high-risk paths should be denied by default")
	assert_eq(int(message.get("error", {}).get("code", 0)), -32001, "high-risk denial should use the policy error code")
	assert_false(FileAccess.file_exists(_absolute(HIGH_RISK_FILE)), "a denied high-risk write should not create the file")
	client.stop_agent()
	client.free()
	_cleanup_workspace()
