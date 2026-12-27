class AgentAction {
  final String action;
  final Map<String, dynamic> params;
  final String response;

  AgentAction({
    required this.action,
    required this.params,
    required this.response,
  });

  factory AgentAction.fromJson(Map<String, dynamic> json) {
    return AgentAction(
      action: json['action'] as String? ?? 'general_query',
      params: json['params'] as Map<String, dynamic>? ?? {},
      response: json['response'] as String? ?? '',
    );
  }

  static const List<String> availableActions = [
    'open_app',
    'make_call',
    'send_sms',
    'search_contact',
    'set_alarm',
    'set_volume',
    'set_brightness',
    'read_notifications',
    'read_screen',
    'run_adb_command',
    'run_termux_command',
    'ensure_termux_runtime',
    'run_kali_command',
    'web_search',
    'get_location',
    'nearby_places',
    'start_location_tracking',
    'stop_location_tracking',
    'read_own_source',
    'list_source_tree',
    'inspect_runtime',
    'read_diagnostic_logs',
    'inspect_diagnostic_trace',
    'diagnose_recent_failures',
    'read_self_notes',
    'clear_self_notes',
    'general_query',
  ];
}
