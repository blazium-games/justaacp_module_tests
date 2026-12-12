extends AutoworkTest

## ClassDB surface and editor integration. The public JustAACPClient methods
## and JustAACPAgentDock.get_client must be scriptable so Autowork and GDScript
## tooling can drive the client without private access.

const Helpers = preload("res://tests/justaacp_test_helpers.gd")

const CLIENT_METHODS := PackedStringArray([
	"start_agent", "stop_agent", "is_connected_to_agent", "is_initialized",
	"get_session_id", "get_current_mode", "get_available_commands", "get_config_options",
	"set_workspace_root", "get_workspace_root", "send_initialize", "send_session_new",
	"send_session_load", "send_session_list", "send_session_prompt", "send_session_cancel",
	"send_session_set_mode", "send_session_set_config_option", "respond_permission",
	"respond_elicitation", "build_session_new_params", "handle_incoming_message",
	"set_capture_outbound_for_tests", "take_test_outbound_messages",
])

const CLIENT_SIGNALS := PackedStringArray([
	"connected", "initialized", "disconnected", "session_ready", "agent_message_chunk",
	"agent_thought_chunk", "tool_call_updated", "plan_updated", "commands_updated",
	"mode_updated", "config_options_updated", "usage_updated", "prompt_completed",
	"permission_requested", "elicitation_requested", "stderr_received", "protocol_error",
])


func test_client_public_methods_are_bound() -> void:
	for method_name in CLIENT_METHODS:
		assert_true(ClassDB.class_has_method("JustAACPClient", method_name), "JustAACPClient should bind " + method_name)


func test_client_signals_are_registered() -> void:
	for signal_name in CLIENT_SIGNALS:
		assert_true(ClassDB.class_has_signal("JustAACPClient", signal_name), "JustAACPClient should declare signal " + signal_name)


func test_client_instance_exposes_bound_methods_to_scripts() -> void:
	var client := JustAACPClient.new()
	assert_true(client.has_method("send_session_prompt"), "scripts should see send_session_prompt on an instance")
	assert_true(client.has_method("build_session_new_params"), "scripts should see build_session_new_params on an instance")
	assert_false(client.is_connected_to_agent(), "a new client should not be connected")
	assert_eq(client.get_session_id(), "", "a new client should have no session")
	assert_eq(client.get_available_commands().size(), 0, "a new client should have no commands")
	client.free()


func test_dock_get_client_is_bound() -> void:
	if not ClassDB.class_exists("JustAACPAgentDock"):
		pending("JustAACPAgentDock is editor-only; it is not registered in this build")
		return
	assert_true(ClassDB.class_has_method("JustAACPAgentDock", "get_client"), "JustAACPAgentDock should bind get_client")


func test_dock_returns_a_usable_client() -> void:
	if not ClassDB.class_exists("JustAACPAgentDock"):
		pending("JustAACPAgentDock is editor-only; it is not registered in this build")
		return
	var dock = ClassDB.instantiate("JustAACPAgentDock")
	if dock == null:
		pending("JustAACPAgentDock could not be instantiated headless")
		return
	var client = dock.get_client()
	assert_not_null(client, "get_client should return the dock's JustAACPClient")
	if client != null:
		assert_true(client is JustAACPClient, "get_client should return a JustAACPClient")
		assert_false(client.is_connected_to_agent(), "a fresh dock client should not be connected")
	dock.free()


func test_editor_plugin_is_registered_when_available() -> void:
	if not ClassDB.class_exists("JustAACPEditorPlugin"):
		pending("JustAACPEditorPlugin is editor-only; it is not registered in this build")
		return
	assert_true(ClassDB.is_parent_class("JustAACPEditorPlugin", "EditorPlugin"), "the JustAACP plugin should extend EditorPlugin")
