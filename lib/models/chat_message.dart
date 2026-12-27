class ChatMessage {
  final String role; // 'user' or 'assistant'
  final String content;
  final DateTime timestamp;
  final AgentActionResult? actionResult;

  /// Quem escreveu a mensagem. 'utilizador', 'sistema' ou null.
  /// Quando é 'autopiloto', a IA decidiu e agiu por conta própria (ver
  /// [isAutopilot]) — a mensagem fica visualmente selada.
  final String? authoredBy;

  ChatMessage({
    required this.role,
    required this.content,
    DateTime? timestamp,
    this.actionResult,
    this.authoredBy,
  }) : timestamp = timestamp ?? DateTime.now();

  bool get isUser => role == 'user';
  bool get isAutopilot => authoredBy == 'autopiloto';
  bool get isCerebro => authoredBy == 'cerebro';

  Map<String, dynamic> toJson() => {
    'role': role,
    'content': content,
    'timestamp': timestamp.toIso8601String(),
    'actionResult': actionResult?.toJson(),
    'authoredBy': authoredBy,
  };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
    role: json['role'] as String,
    content: json['content'] as String,
    timestamp: DateTime.parse(json['timestamp'] as String),
    actionResult: json['actionResult'] != null
        ? AgentActionResult.fromJson(
            json['actionResult'] as Map<String, dynamic>,
          )
        : null,
    authoredBy: json['authoredBy'] as String?,
  );
}

class AgentActionResult {
  final String actionType;
  final bool success;
  final String? details;

  AgentActionResult({
    required this.actionType,
    required this.success,
    this.details,
  });

  Map<String, dynamic> toJson() => {
    'actionType': actionType,
    'success': success,
    'details': details,
  };

  factory AgentActionResult.fromJson(Map<String, dynamic> json) =>
      AgentActionResult(
        actionType: json['actionType'] as String,
        success: json['success'] as bool,
        details: json['details'] as String?,
      );
}
