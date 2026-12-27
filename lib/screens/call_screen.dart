import 'dart:async';
import 'dart:developer' as developer;
import 'package:flutter/material.dart';
import '../main.dart';
import '../services/live_voice_service.dart';
import '../services/screen_automation_service.dart';
import '../services/visual_memory_service.dart';

/// Ecrã de chamada em full-screen com o mesmo tema da app.
/// Mostra timer 00:00, transcript ao vivo e botões Mute/Ver tela/Desligar.
class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.liveVoiceService,
    this.onTranscript,
    this.apiKey,
    this.baseUrl,
    this.model,
    this.partialStream,
    this.finalStream,
  });

  final LiveVoiceService liveVoiceService;
  final ValueChanged<String>? onTranscript;
  final String? apiKey;
  final String? baseUrl;
  final String? model;
  /// Stream de partials do SpeechRecognizer (texto ao vivo)
  final Stream<String>? partialStream;
  /// EventChannel events do LiveVoiceService (para speech_final)
  final Stream<Map<String, dynamic>>? finalStream;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  Timer? _timer;
  Duration _elapsed = Duration.zero;
  bool _isMuted = false;
  bool _isLooking = false;
  String? _lastDescription;
  String _livePartial = '';
  final List<String> _transcriptHistory = [];
  StreamSubscription<String>? _partialSub;
  StreamSubscription<Map<String, dynamic>>? _finalSub;
  ScrollController _transcriptScroll = ScrollController();
  final ScreenAutomationService _screen = ScreenAutomationService();
  final VisualMemoryService _visualMemory = VisualMemoryService();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _elapsed += const Duration(seconds: 1));
      }
    });
    // Escuta partials ao vivo
    _partialSub = widget.partialStream?.listen((partial) {
      if (mounted) {
        setState(() => _livePartial = partial);
      }
    });
    // Escuta frases finais — adiciona ao histórico
    _finalSub = widget.finalStream?.listen((event) {
      if (event['event'] == 'speech_final') {
        final text = event['text']?.toString() ?? '';
        if (text.isNotEmpty && mounted) {
          setState(() {
            _transcriptHistory.add(text);
            _livePartial = '';
          });
          _scrollTranscriptToBottom();
        }
      }
    });
  }

  void _scrollTranscriptToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_transcriptScroll.hasClients) {
        _transcriptScroll.animateTo(
          _transcriptScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _partialSub?.cancel();
    _finalSub?.cancel();
    _transcriptScroll.dispose();
    super.dispose();
  }

  String get _formattedTime {
    final m = _elapsed.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = _elapsed.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _endCall() async {
    _timer?.cancel();
    await widget.liveVoiceService.stopSingleListen();
    await widget.liveVoiceService.stopLiveSession();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _toggleMute() async {
    await widget.liveVoiceService.toggleMute();
    setState(() => _isMuted = !_isMuted);
  }

  /// Captura a tela, pede descrição ao modelo multimodal e guarda na memória visual.
  Future<void> _lookAtScreen() async {
    if (_isLooking) return;
    setState(() => _isLooking = true);
    try {
      final shot = await _screen.takeScreenshot();
      if (shot == null || shot.isEmpty) {
        setState(() => _lastDescription = 'Falha ao capturar tela.');
        return;
      }
      final desc = await _visualMemory.describeScreenshot(
        screenshotBase64: shot,
        apiKey: widget.apiKey ?? '',
        baseUrl: widget.baseUrl ?? '',
        model: widget.model ?? '',
      );
      if (desc != null && desc.isNotEmpty) {
        await _visualMemory.save(screenshotBase64: shot, description: desc);
        setState(() => _lastDescription = desc);
      } else {
        setState(() => _lastDescription =
            'Não consegui analisar a imagem. Verifica se o modelo suporta visão.');
      }
    } catch (e) {
      developer.log('lookAtScreen erro: $e', name: 'CallScreen');
      setState(() => _lastDescription = 'Erro: $e');
    } finally {
      if (mounted) setState(() => _isLooking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final future = isFutureMode();
    final bg = future
        ? FutureColors.bg
        : (isDark ? const Color(0xFF0C0A15) : const Color(0xFFFFFFFF));
    final primary = Theme.of(context).colorScheme.primary;

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 48),
            Text(
              'PrivateAgent',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: future
                    ? FutureColors.border
                    : (isDark ? Colors.white : const Color(0xFF1E293B)),
                letterSpacing: -0.5,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _formattedTime,
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w300,
                color: future
                    ? FutureColors.dim
                    : (isDark ? Colors.white70 : Colors.black54),
                letterSpacing: 2,
              ),
            ),
            const Spacer(),
            // Orb animado
            Container(
              width: 140,
              height: 140,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _isMuted
                    ? Colors.orangeAccent.withOpacity(0.15)
                    : primary.withOpacity(0.12),
                border: Border.all(
                  color: _isMuted ? Colors.orangeAccent : primary,
                  width: 2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (_isMuted ? Colors.orangeAccent : primary)
                        .withOpacity(0.3),
                    blurRadius: 40,
                    spreadRadius: 8,
                  ),
                ],
              ),
              child: Icon(
                _isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                size: 56,
                color: _isMuted ? Colors.orangeAccent : primary,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              _isMuted ? 'Microfone mudo' : 'Ouvindo...',
              style: TextStyle(
                fontSize: 14,
                color: isDark ? Colors.white60 : Colors.black45,
              ),
            ),
            // Transcript ao vivo — o que o usuário está a falar
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
              constraints: const BoxConstraints(minHeight: 72, maxHeight: 180),
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: future
                    ? FutureColors.surface
                    : (isDark ? Colors.white : Colors.black).withOpacity(0.04),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: future
                      ? FutureColors.border.withValues(alpha: 0.4)
                      : (isDark ? Colors.white24 : Colors.black12),
                ),
              ),
              child: _transcriptHistory.isEmpty && _livePartial.isEmpty
                  ? Center(
                      child: Text(
                        _isMuted ? 'Microfone desligado' : 'Fala alguma coisa...',
                        style: TextStyle(
                          fontSize: 13,
                          fontStyle: FontStyle.italic,
                          color: isDark ? Colors.white38 : Colors.black38,
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      controller: _transcriptScroll,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final line in _transcriptHistory)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                line,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: isDark ? Colors.white : Colors.black87,
                                ),
                              ),
                            ),
                          if (_livePartial.isNotEmpty)
                            Text(
                              '$_livePartial…',
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.4,
                                fontStyle: FontStyle.italic,
                                color: isDark ? Colors.white54 : Colors.black45,
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
            // Descrição visual (quando IA olha a tela)
            if (_lastDescription != null)
              Container(
                margin:
                    const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
                padding: const EdgeInsets.all(14),
                constraints: const BoxConstraints(maxHeight: 160),
                decoration: BoxDecoration(
                  color: (isDark ? Colors.white : Colors.black).withOpacity(0.05),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: (isDark ? Colors.white24 : Colors.black12),
                  ),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    _lastDescription!,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
              ),
            const Spacer(),
            // Botões
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _callButton(
                    icon: Icons.visibility_rounded,
                    label: 'Ver tela',
                    color: Colors.teal,
                    onTap: _isLooking ? null : _lookAtScreen,
                  ),
                  _callButton(
                    icon: _isMuted
                        ? Icons.mic_off_rounded
                        : Icons.mic_rounded,
                    label: _isMuted ? 'Ativar' : 'Mudo',
                    color: _isMuted ? Colors.orangeAccent : Colors.blueGrey,
                    onTap: _toggleMute,
                  ),
                  _callButton(
                    icon: Icons.call_end_rounded,
                    label: 'Desligar',
                    color: Colors.redAccent,
                    onTap: _endCall,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 48),
          ],
        ),
      ),
    );
  }

  Widget _callButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return Column(
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(36),
          child: Opacity(
            opacity: onTap == null ? 0.5 : 1.0,
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withOpacity(0.15),
                border: Border.all(color: color, width: 2),
              ),
              child: Icon(icon, size: 28, color: color),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
