import 'dart:async';
import 'package:flutter/material.dart';
import '../main.dart';
import '../services/terminal_service.dart';
import '../services/diagnostic_logger.dart';
import '../services/termux_bridge_service.dart';
import '../services/kali_bridge_service.dart';

/// Cor de acento do terminal: verde Kali por defeito, ciano no modo futurista.
Color _terminalAccent() => isFutureMode()
    ? FutureColors.border
    : const Color(0xFF22C55E);

/// Superfície do terminal: quase-preto por defeito, navy no modo futurista.
Color _terminalSurface() => isFutureMode()
    ? FutureColors.surface
    : const Color(0xFF06080F);

Color _terminalBorder() => isFutureMode()
    ? FutureColors.border.withValues(alpha: 0.4)
    : Colors.white12;

/// Terminal completo do PrivateAgent.
///
/// - Tab **Ao Vivo**: comandos que a IA executa + respostas brutas dos
///   servidores (Termux/Kali) em tempo real, com auto-scroll.
/// - Tab **Manual**: terminal interativo onde o utilizador escreve comandos e
///   escolhe o alvo (Termux no telefone ou Kali PC).
///
/// Tudo vive em memória (via [TerminalService]) — some ao fechar a app.
class TerminalScreen extends StatefulWidget {
  final TermuxBridgeService termuxBridge;
  final KaliBridgeService kaliBridge;

  const TerminalScreen({
    super.key,
    required this.termuxBridge,
    required this.kaliBridge,
  });

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen>
    with SingleTickerProviderStateMixin {
  final TerminalService _terminal = TerminalService.instance;
  late final TabController _tabController;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _manualController = TextEditingController();
  StreamSubscription<List<TerminalEntry>>? _subscription;
  StreamSubscription<Map<String, dynamic>>? _runtimeSubscription;

  TerminalTarget _manualTarget = TerminalTarget.kali;

  bool _termuxOnline = false;
  bool _kaliOnline = false;
  bool _manualRunning = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _subscription = _terminal.stream.listen((entries) {
      if (!mounted) return;
      setState(() {});
      _scrollToBottom();
      if (entries.isNotEmpty) {
        final latest = entries.last;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(DiagnosticLogger.instance.log('TERMINAL_UI', 'TERMINAL_ENTRY_RENDERED',
            traceId: latest.traceId, status: 'RENDERED',
            details: {'target': latest.targetLabel, 'entry_type': latest.type.name,
              'characters': latest.text.length}));
        });
      }
    });
    _runtimeSubscription = widget.termuxBridge.realtimeEvents.listen((event) {
      if (!mounted) return;
      final type = event['type']?.toString() ?? '';
      final message = event['message']?.toString() ?? '';
      if (type == 'output' && message.isNotEmpty) {
        _terminal.logOutput(TerminalTarget.termux, message);
      } else if (type == 'started') {
        _terminal.logInfo('Termux: tarefa em execução.');
      } else if (type == 'completed' || type == 'failed' || type == 'cancelled') {
        _terminal.logInfo('Termux: ' + message);
      }
    });
    _checkServers();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _runtimeSubscription?.cancel();
    _tabController.dispose();
    _scrollController.dispose();
    _manualController.dispose();
    super.dispose();
  }

  Future<void> _checkServers() async {
    final results = await Future.wait([
      widget.termuxBridge.isServerRunning(),
      widget.kaliBridge.isServerRunning(),
    ]);
    if (!mounted) return;
    setState(() {
      _termuxOnline = results[0];
      _kaliOnline = results[1];
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _runManual() async {
    final text = _manualController.text.trim();
    if (text.isEmpty || _manualRunning) return;
    _manualController.clear();

    final target = _manualTarget;
    _terminal.logCmd(target, text);

    setState(() => _manualRunning = true);

    try {
      if (target == TerminalTarget.kali) {
        final result = await widget.kaliBridge.executeCommand(text);
        final status = result['status']?.toString() ?? 'error';
        final output = result['output']?.toString() ?? '';
        final code = (result['return_code'] as num?)?.toInt();
        _terminal.logOutput(target, output);
        _terminal.logResult(target, status: status, returnCode: code);
      } else {
        final result = await widget.termuxBridge.executeCommand(text);
        final status = result['status']?.toString() ?? 'error';
        final output = result['output']?.toString() ?? '';
        final code = (result['return_code'] as num?)?.toInt();
        _terminal.logOutput(target, output);
        _terminal.logResult(target, status: status, returnCode: code);
      }
    } catch (e) {
      final nome = target == TerminalTarget.kali ? 'Kali' : 'Termux';
      _terminal.logError('Erro ao executar no $nome: $e');
    } finally {
      if (mounted) setState(() => _manualRunning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: isFutureMode()
          ? FutureColors.bg
          : const Color(0xFF090B12),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.terminal, color: _terminalAccent()),
            const SizedBox(width: 10),
            const Text('Terminal', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Limpar terminal',
            onPressed: _terminal.isEmpty
                ? null
                : () {
                    _terminal.clear();
                    setState(() {});
                  },
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: _terminalAccent(),
          labelColor: _terminalAccent(),
          unselectedLabelColor: Colors.white54,
          tabs: const [
            Tab(text: '📟 Ao Vivo'),
            Tab(text: '⌨️ Manual'),
          ],
        ),
      ),
      body: SafeArea(
        child: TabBarView(
          controller: _tabController,
          children: [
            _buildLiveTab(),
            _buildManualTab(),
          ],
        ),
      ),
    );
  }

  // ── Tab 1: Ao Vivo ──────────────────────────────────────
  Widget _buildLiveTab() {
    final entries = _terminal.entries;
    if (entries.isEmpty) {
      return _buildEmptyState(
        icon: Icons.terminal,
        text: 'Nenhuma atividade ainda.\n'
            'Os comandos da IA e as respostas dos servidores\n'
            'aparecem aqui em tempo real.',
      );
    }
    return Container(
      color: _terminalSurface(),
      child: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(12),
              itemCount: entries.length,
              itemBuilder: (context, index) => _buildEntry(entries[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEntry(TerminalEntry entry) {
    final Color color;
    switch (entry.type) {
      case TerminalEntryType.cmd:
        color = entry.target == TerminalTarget.kali
            ? const Color(0xFF34D399)
            : const Color(0xFFFBBF24);
        break;
      case TerminalEntryType.output:
        color = const Color(0xFFE5E7EB);
        break;
      case TerminalEntryType.result:
        color = entry.status == 'SUCCESS'
            ? const Color(0xFF4ADE80)
            : const Color(0xFFF87171);
        break;
      case TerminalEntryType.info:
        color = const Color(0xFF94A3B8);
        break;
      case TerminalEntryType.error:
        color = const Color(0xFFF87171);
        break;
    }

    final time = TerminalService.getTimestamp(entry);

    switch (entry.type) {
      case TerminalEntryType.cmd:
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: RichText(
            text: TextSpan(
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
              ),
              children: [
                TextSpan(text: '[$time] ', style: TextStyle(color: Colors.white30)),
                TextSpan(
                  text: '${entry.targetLabel} \$ ${entry.text}',
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        );
      case TerminalEntryType.output:
        return Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 4),
          child: SelectableText(
            entry.text,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12.5,
              color: Color(0xFFE5E7EB),
              height: 1.4,
            ),
          ),
        );
      case TerminalEntryType.result:
        final code = entry.returnCode != null ? ' (exit ${entry.returnCode})' : '';
        return Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 10),
          child: Text(
            '└─ [$time] ${entry.status}$code',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      default:
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '[$time] ${entry.text}',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: color,
              fontStyle: FontStyle.italic,
            ),
          ),
        );
    }
  }

  Widget _buildEmptyState({required IconData icon, required String text}) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 52, color: Colors.white24),
          const SizedBox(height: 14),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white38, fontSize: 14, height: 1.5),
          ),
        ],
      ),
    );
  }

  // ── Tab 2: Manual ───────────────────────────────────────
  Widget _buildManualTab() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Estado dos servidores
          Row(
            children: [
              Expanded(
                child: _buildStatusChip(
                  label: 'Kali PC',
                  online: _kaliOnline,
                  colorOn: _terminalAccent(),
                  colorOff: const Color(0xFFF87171),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildStatusChip(
                  label: 'Termux',
                  online: _termuxOnline,
                  colorOn: const Color(0xFF3B82F6),
                  colorOff: const Color(0xFFF87171),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: _checkServers,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Verificar servidores'),
          ),
          const SizedBox(height: 6),
          // Seletor de alvo
          Text(
            'Alvo do comando',
            style: TextStyle(
              color: Colors.white.withOpacity(0.7),
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _buildTargetOption(
                  target: TerminalTarget.kali,
                  icon: Icons.laptop_mac_rounded,
                  label: 'Kali',
                  on: _manualTarget == TerminalTarget.kali,
                  color: _terminalAccent(),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildTargetOption(
                  target: TerminalTarget.termux,
                  icon: Icons.smartphone_rounded,
                  label: 'Termux',
                  on: _manualTarget == TerminalTarget.termux,
                  color: const Color(0xFF3B82F6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Terminal de entrada
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: _terminalSurface(),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _terminalBorder()),
              ),
              padding: const EdgeInsets.all(12),
              child: _terminal.entries.isEmpty
                  ? Center(
                      child: Text(
                        '${_manualTarget == TerminalTarget.kali ? 'kali' : 'termux'}\$ ',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 15,
                          color: Colors.white24,
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      itemCount: _terminal.entries.length,
                      itemBuilder: (context, index) =>
                          _buildEntry(_terminal.entries[index]),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _manualController,
                  enabled: !_manualRunning,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    color: Colors.white,
                    fontSize: 14,
                  ),
                  decoration: InputDecoration(
                    hintText: '${_manualTarget == TerminalTarget.kali ? 'kali' : 'termux'}\$ comando...',
                    hintStyle: TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF111827),
                    border: OutlineInputBorder(
                      borderSide: BorderSide.none,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                  ),
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _runManual(),
                ),
              ),
              const SizedBox(width: 10),
              InkWell(
                onTap: _runManual,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: _manualRunning
                        ? const Color(0xFF22C55E).withOpacity(0.3)
                        : const Color(0xFF22C55E),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: _manualRunning
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.play_arrow_rounded, color: Colors.white),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusChip({
    required String label,
    required bool online,
    required Color colorOn,
    required Color colorOff,
  }) {
    final color = online ? colorOn : colorOff;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          Icon(
            online ? Icons.circle : Icons.circle_outlined,
            color: color,
            size: 12,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
          Text(
            online ? 'online' : 'offline',
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildTargetOption({
    required TerminalTarget target,
    required IconData icon,
    required String label,
    required bool on,
    required Color color,
  }) {
    return GestureDetector(
      onTap: () => setState(() => _manualTarget = target),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: on ? color.withOpacity(0.16) : const Color(0xFF111827),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: on ? color : Colors.white12,
            width: on ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: on ? color : Colors.white38, size: 20),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: on ? color : Colors.white54,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}