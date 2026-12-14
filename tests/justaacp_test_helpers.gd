extends RefCounted
class_name JustAACPTestHelpers

## Shared helpers for the JustAACP suites.
##
## The suites drive the engine JustAACPClient against the official blazium-cli
## binary (acp proxy, acp run, acp presets/manifest, doctor, mcp) and a
## deterministic mock ACP agent in tests/fixtures/mock_acp_agent.py.
##
## Environment overrides:
##   BLAZIUM_CLI_BIN   path to the blazium-cli executable (default: blazium-cli on PATH)
##   BLAZIUM_PYTHON    python interpreter used to run the mock agent (default: python)

const MOCK_AGENT_RES := "res://tests/fixtures/mock_acp_agent.py"
const CLI_ENV := "BLAZIUM_CLI_BIN"
const PYTHON_ENV := "BLAZIUM_PYTHON"
const DEFAULT_TIMEOUT := 15.0


static func cli_path() -> String:
	var configured := OS.get_environment(CLI_ENV).strip_edges()
	if not configured.is_empty():
		return configured
	return "blazium-cli"


static func python_path() -> String:
	var configured := OS.get_environment(PYTHON_ENV).strip_edges()
	if not configured.is_empty():
		return configured
	return "python"


static func project_root() -> String:
	return ProjectSettings.globalize_path("res://").trim_suffix("/").trim_suffix("\\")


static func mock_agent_path() -> String:
	return ProjectSettings.globalize_path(MOCK_AGENT_RES)


## Runs the CLI with --json style args and returns {code, text}. code is -1 when
## the binary cannot be started.
static func run_cli(args: PackedStringArray) -> Dictionary:
	var output: Array = []
	var code := OS.execute(cli_path(), args, output, true)
	var text := ""
	for chunk in output:
		text += str(chunk)
	return {"code": code, "text": text}


static func cli_available() -> bool:
	return run_cli(PackedStringArray(["acp", "presets", "--json"]))["code"] == 0


static func python_available() -> bool:
	var output: Array = []
	return OS.execute(python_path(), PackedStringArray(["--version"]), output, true) == 0


static func parse_json(text: String) -> Variant:
	var stripped := text.strip_edges()
	if stripped.is_empty():
		return null
	return JSON.parse_string(stripped)


## Returns an absolute record-file path under user:// that starts empty.
static func fresh_record_path(tag: String) -> String:
	var user_path := "user://justaacp_%s.jsonl" % tag
	var absolute := ProjectSettings.globalize_path(user_path)
	if FileAccess.file_exists(user_path):
		DirAccess.remove_absolute(absolute)
	return absolute


static func read_records(absolute_path: String) -> Array:
	var records: Array = []
	if not FileAccess.file_exists(absolute_path):
		return records
	var file := FileAccess.open(absolute_path, FileAccess.READ)
	if file == null:
		return records
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		if line.is_empty():
			continue
		var parsed = JSON.parse_string(line)
		if parsed is Dictionary:
			records.append(parsed)
	file.close()
	return records


static func find_records(records: Array, direction: String, method: String = "") -> Array:
	var matches: Array = []
	for record in records:
		if str(record.get("direction", "")) != direction:
			continue
		if not method.is_empty() and str(record.get("method", "")) != method:
			continue
		matches.append(record)
	return matches


## Returns the response record for the given client request method, if any.
static func client_response_for(records: Array, method: String) -> Dictionary:
	for record in find_records(records, "client_response", method):
		return record
	return {}


## Builds the agent argument list for a direct stdio launch of the mock agent.
static func mock_args(record_path: String, extra: PackedStringArray = PackedStringArray()) -> PackedStringArray:
	var args := PackedStringArray([mock_agent_path(), "--record", record_path])
	for item in extra:
		args.append(item)
	return args


## Returns the running SceneTree. The suites run through `-s run_tests.gd`, which
## is a SceneTree, so frames are pumped there. Test objects are RefCounted and
## are not in any tree, so they cannot provide get_tree().
static func main_tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


## Awaits frames until condition returns true or the timeout elapses. The owner
## argument is kept for call-site readability; frames are pumped on the main tree.
func pump_until(_owner: Object, condition: Callable, timeout_sec: float = DEFAULT_TIMEOUT) -> bool:
	var tree := main_tree()
	if tree == null:
		push_error("pump_until requires a running SceneTree main loop")
		return condition.call()
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if condition.call():
			return true
		await tree.process_frame
	return condition.call()


## Records every emission of the signals it is connected to. Callable.bind()
## appends bound values after the emitted arguments, so each arity has its own
## recorder that takes the emitted values first and the signal name last.
class SignalLog extends RefCounted:
	var counts := {}
	var last := {}

	func _store(signal_name: String, a0: Variant, a1: Variant) -> void:
		counts[signal_name] = int(counts.get(signal_name, 0)) + 1
		last[signal_name] = [a0, a1]

	func record_0(signal_name: String) -> void:
		_store(signal_name, null, null)

	func record_1(a0: Variant, signal_name: String) -> void:
		_store(signal_name, a0, null)

	func record_2(a0: Variant, a1: Variant, signal_name: String) -> void:
		_store(signal_name, a0, a1)

	func count(signal_name: String) -> int:
		return int(counts.get(signal_name, 0))

	func args(signal_name: String) -> Array:
		return last.get(signal_name, [null, null])


static func watch(client: Object, signal_names: PackedStringArray, log: SignalLog) -> void:
	var arg_counts := {}
	for info in client.get_signal_list():
		arg_counts[str(info.get("name", ""))] = Array(info.get("args", [])).size()
	for signal_name in signal_names:
		match int(arg_counts.get(signal_name, 0)):
			0:
				client.connect(signal_name, log.record_0.bind(signal_name))
			1:
				client.connect(signal_name, log.record_1.bind(signal_name))
			_:
				client.connect(signal_name, log.record_2.bind(signal_name))
