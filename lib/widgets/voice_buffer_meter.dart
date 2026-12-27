import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Coluna vertical de "buffer" de voz à direita do chat.
///
/// Barras empilhadas de baixo para cima. O nível é sintetizado:
/// - IA a falar ou utilizador a falar → onda de fala (picos).
/// - Em repouso → oscilação suave contínua ("a respirar").
/// No rodapé tem o botão de mudo das respostas da IA.
class VoiceBufferMeter extends StatefulWidget {
  final bool isSpeaking;
  final bool isListening;
  final bool outputMuted;
  final VoidCallback onToggleMute;

  const VoiceBufferMeter({
    super.key,
    required this.isSpeaking,
    required this.isListening,
    required this.outputMuted,
    required this.onToggleMute,
  });

  @override
  State<VoiceBufferMeter> createState() => _VoiceBufferMeterState();
}

class _VoiceBufferMeterState extends State<VoiceBufferMeter>
    with SingleTickerProviderStateMixin {
  static const int _segments = 20;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  bool get _active => widget.isSpeaking || widget.isListening;

  double _level(double t) {
    if (_active) {
      // Onda de fala: duas frequências + um toque de jitter.
      final slow = (math.sin(2 * math.pi * t * 2.0) + 1) / 2;
      final fast = (math.sin(2 * math.pi * t * 5.0) + 1) / 2;
      final jitter = math.sin(2 * math.pi * t * 31.0) * 0.05;
      final level = 0.35 + 0.55 * (0.6 * slow + 0.4 * fast) + jitter;
      return level.clamp(0.05, 1.0);
    }
    // Respiração lenta em repouso.
    final breath = (math.sin(2 * math.pi * t * 0.25) + 1) / 2;
    return 0.04 + 0.10 * breath;
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cyan = Theme.of(context).colorScheme.secondary;
    final barColor = widget.outputMuted ? Colors.amberAccent : cyan;

    return Container(
      width: 52,
      margin: const EdgeInsets.only(right: 6, top: 8, bottom: 8),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.outputMuted
              ? Colors.amberAccent.withValues(alpha: 0.5)
              : cyan.withValues(alpha: 0.4),
          width: 1.2,
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final segH =
                    (constraints.maxHeight / _segments) - 2;
                return AnimatedBuilder(
                  animation: _anim,
                  builder: (context, _) {
                    final level = _level(_anim.value);
                    final lit = (level * _segments).round();
                    return Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (var i = _segments - 1; i >= 0; i--)
                          Container(
                            height: segH.clamp(2.0, 24.0).toDouble(),
                            margin: const EdgeInsets.symmetric(vertical: 1),
                            decoration: BoxDecoration(
                              color: i < lit
                                  ? barColor.withValues(alpha: 0.9)
                                  : cyan.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          GestureDetector(
            onTap: widget.onToggleMute,
            behavior: HitTestBehavior.opaque,
            child: Tooltip(
              message: widget.outputMuted
                  ? 'Ativar voz da IA'
                  : 'Mudo das respostas da IA',
              child: Icon(
                widget.outputMuted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                size: 16,
                color: widget.outputMuted ? Colors.amberAccent : cyan,
              ),
            ),
          ),
        ],
      ),
    );
  }
}