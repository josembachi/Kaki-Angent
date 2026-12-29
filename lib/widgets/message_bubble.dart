import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import '../main.dart';
import '../models/chat_message.dart';
import 'dashed_border.dart';

class MessageBubble extends StatelessWidget {
  final ChatMessage message;

  const MessageBubble({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final isAutopilot = message.isAutopilot;
    final isCerebro = message.isCerebro;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(20),
      topRight: const Radius.circular(20),
      bottomLeft: Radius.circular(isUser ? 20 : 4),
      bottomRight: Radius.circular(isUser ? 4 : 20),
    );
    final sealColor = isFutureMode() ? FutureColors.accent : Colors.amber;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: CustomPaint(
        // Selo do Autopiloto: moldura tracejada com a mesma forma da bolha.
        foregroundPainter: isAutopilot || isCerebro
            ? DashedBorderPainter(color: sealColor)
            : null,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.88,
          ),
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: isUser
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.surface,
            borderRadius: radius,
            border: isUser
                ? null
                : Border.all(
                    color: isAutopilot || isCerebro
                        ? Colors.transparent
                        : isFutureMode()
                        ? FutureColors.border.withValues(alpha: 0.4)
                        : Colors.green.withValues(alpha: 0.4),
                    width: 1.2,
                  ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(
                  Theme.of(context).brightness == Brightness.dark ? 0.15 : 0.02,
                ),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
              if (isAutopilot)
                BoxShadow(
                  color: sealColor.withValues(alpha: 0.18),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isAutopilot || isCerebro) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome,
                      size: 12,
                      color: isFutureMode()
                          ? FutureColors.accent
                          : Colors.amber,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isCerebro ? 'IA · CÉREBRO' : 'IA · AUTOPILOTO',
                      style: TextStyle(
                        fontSize: 10,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w700,
                        color: isFutureMode()
                            ? FutureColors.accent
                            : Colors.amber,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              // Action result badge
              if (message.actionResult != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    // Sucesso fica ciano no modo futurista, verde no dark/light;
                    // erro mantém-se vermelho.
                    color: message.actionResult!.success
                        ? (isFutureMode()
                              ? FutureColors.border.withValues(alpha: 0.12)
                              : Colors.green.withOpacity(0.12))
                        : Colors.red.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: message.actionResult!.success
                          ? (isFutureMode()
                                ? FutureColors.border.withValues(alpha: 0.3)
                                : Colors.green.withOpacity(0.3))
                          : Colors.red.withOpacity(0.3),
                      width: 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        message.actionResult!.success
                            ? Icons.check_circle_rounded
                            : Icons.error_rounded,
                        size: 14,
                        color: message.actionResult!.success
                            ? (isFutureMode()
                                  ? FutureColors.border
                                  : Colors.green)
                            : Colors.red,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        message.actionResult!.actionType
                            .toUpperCase()
                            .replaceAll('_', ' '),
                        style: TextStyle(
                          fontSize: 10,
                          color: message.actionResult!.success
                              ? (isFutureMode()
                                    ? FutureColors.border
                                    : Colors.green)
                              : Colors.red,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              // Message text
              if (isUser)
                SelectableText(
                  message.content,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                )
              else
                MarkdownBody(
                  data: message.content,
                  selectable: true,
                  styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                      .copyWith(
                        p: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 13,
                          height: 1.45,
                        ),
                        listBullet: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 13,
                        ),
                      ),
                ),
              // Timestamp
              const SizedBox(height: 4),
              Text(
                _formatTime(message.timestamp),
                style: TextStyle(
                  fontSize: 11,
                  color: isUser
                      ? Theme.of(
                          context,
                        ).colorScheme.onPrimary.withValues(alpha: 0.6)
                      : Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
}
