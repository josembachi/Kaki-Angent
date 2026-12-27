import 'dart:async';
import 'package:flutter/material.dart';
import '../services/autopilot_service.dart';
import '../services/system_monitor_service.dart';
import '../services/self_awareness_service.dart';
import '../widgets/realtime_graph.dart';

/// Tela de monitorização em tempo real estilo `htop`/`bmon`.
class MonitorScreen extends StatefulWidget {
  final Future<void> Function(String directive)? onBrainOrder;

  const MonitorScreen({super.key, this.onBrainOrder});

  @override
  State<MonitorScreen> createState() => _MonitorScreenState();
}

class _MonitorScreenState extends State<MonitorScreen> {
  final SystemMonitorService _monitor = SystemMonitorService.instance;
  final TextEditingController _quickOrderController = TextEditingController();

  final CircularBuffer _cpu = CircularBuffer(80);
  final CircularBuffer _ram = CircularBuffer(80);
  final CircularBuffer _netRx = CircularBuffer(80);
  final CircularBuffer _netTx = CircularBuffer(80);

  StreamSubscription<SystemMetrics>? _sub;
  SystemMetrics _last = SystemMetrics.empty();
  DateTime? _started;

  // Fase 3 — painel AI SELF // MIND (pensamento em tempo real).
  StreamSubscription<SelfMindEvent>? _mindSub;
  int _mindTick = 0;

  @override
  void initState() {
    super.initState();
    _started = DateTime.now();
    _sub = _monitor.stream.listen((m) {
      _cpu.add(m.cpuPercent);
      _ram.add(m.ramPercent * 100);
      _netRx.add(m.netRxKbs);
      _netTx.add(m.netTxKbs);
      setState(() => _last = m);
    });
    _monitor.start(interval: const Duration(milliseconds: 900));
    _mindSub = SelfAwarenessService.instance.events.listen((_) {
      if (mounted) setState(() => _mindTick++);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _mindSub?.cancel();
    _quickOrderController.dispose();
    super.dispose();
  }

  Color get _accent => Theme.of(context).colorScheme.primary;
  Color get _cyan => Theme.of(context).colorScheme.secondary;
  Color get _err => Theme.of(context).colorScheme.error;

  @override
  Widget build(BuildContext context) {
    final s = _last;
    final uptime = _fmtUptime(_started);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'SYS//MONITOR',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: 3,
            color: _accent,
          ),
        ),
      ),
      body: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _panel('CPU USAGE', _accent, [
                _bigValue('${s.cpuPercent.toStringAsFixed(3)}%', _accent),
                _graph(_cpu.values, _accent),
              ]),
              const SizedBox(height: 10),
              _panel('MEMORY', _cyan, [
                _bigValue(_ramLabel(s), _cyan),
                _bar(s.ramPercent, _cyan),
                _graph(_ram.values, _cyan),
              ]),
              const SizedBox(height: 10),
              _panel('NETWORK', _err, [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _kv('▽ RX', '${_fmtKb(s.netRxKbs)}/s', _err),
                    _kv('△ TX', '${_fmtKb(s.netTxKbs)}/s', _cyan),
                    _kv('CORES', '${s.cores}', _accent),
                  ],
                ),
                const SizedBox(height: 8),
                Row(children: [Expanded(child: _graph(_netRx.values, _err))]),
                const SizedBox(height: 4),
                Row(children: [Expanded(child: _graph(_netTx.values, _cyan))]),
              ]),
              const SizedBox(height: 10),
              _selfMindPanel(s),
              const SizedBox(height: 10),
              _panel('DIRECT ORDER', _accent, [
                const Text(
                  'Escreve a ordem imediata do CÉREBRO para o escravo.',
                  style: TextStyle(fontSize: 11, letterSpacing: 0.5),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _quickOrderController,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(
                    hintText: 'Ex.: abre o WhatsApp e envia uma mensagem ao João',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: _accent.withValues(alpha: 0.4)),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: () async {
                      final text = _quickOrderController.text.trim();
                      if (text.isEmpty) return;

                      if (!AutopilotService.instance.enabled) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Auto-piloto desligado: o Cérebro não executa ordens em modo normal.',
                            ),
                          ),
                        );
                        return;
                      }

                      if (widget.onBrainOrder != null) {
                        await widget.onBrainOrder!(text);
                        _quickOrderController.clear();
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Cérebro não está ligado a esta vista.'),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.send_rounded),
                    label: const Text('ORDEM DO CÉREBRO'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _accent,
                      foregroundColor: Colors.black,
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              Row(
                children: [
                  _mini(
                    'UPTIME',
                    uptime,
                    s.batteryPercent != null
                        ? 'BAT ${s.batteryPercent!.round()}%'
                        : 'BAT n/a',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selfMindPanel(SystemMetrics s) {
    final mind = SelfAwarenessService.instance;
    final reflection = mind.lastReflection ?? '—';
    final notes = mind.notes.take(5).toList();
    final lastAct = mind.lastActivityAt != null
        ? _fmtClock(mind.lastActivityAt!)
        : '—';
    return _panel('AI SELF // MIND', _cyan, [
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _kv(
            'REFLEXÃO',
            mind.reflectionEnabled ? 'ON' : 'OFF',
            mind.reflectionEnabled ? _cyan : _err,
          ),
          _kv(
            'BATIMENTO',
            mind.reflecting ? 'PENSANDO…' : lastAct,
            mind.reflecting ? _accent : _cyan,
          ),
          _kv('NOTAS', '${mind.notes.length}', _cyan),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          const Text(
            'auto-pensar (LLM)',
            style: TextStyle(fontSize: 11, letterSpacing: 0.5),
          ),
          const Spacer(),
          Switch(
            value: mind.reflectionEnabled,
            activeThumbColor: _cyan,
            onChanged: (v) => mind.setReflectionEnabled(v),
          ),
        ],
      ),
      const SizedBox(height: 4),
      _kv('PENSAMENTO', reflection, _accent),
      const SizedBox(height: 6),
      if (mind.reflecting)
        const Text(
          '► a pensar por dentro…',
          style: TextStyle(fontSize: 11, color: Color(0xFF00E5FF)),
        ),
      if (notes.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Sem notas internas ainda — o loop observa a cada '
            '${mind.observerIntervalS}s.',
            style: const TextStyle(fontSize: 10, color: Colors.white54),
          ),
        )
      else
        ...notes.map(
          (n) => Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 4, right: 6),
                  decoration: BoxDecoration(
                    color: _sevColor(n.severity),
                    shape: BoxShape.circle,
                  ),
                ),
                Expanded(
                  child: Text(
                    '[${n.when}] ${n.source}: ${n.text}',
                    style: TextStyle(
                      fontSize: 10,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
    ]);
  }

  Color _sevColor(String sev) {
    switch (sev) {
      case 'erro':
        return _err;
      case 'aviso':
        return Colors.amber;
      case 'ideia':
        return _accent;
      default:
        return _cyan;
    }
  }

  String _fmtClock(DateTime t) {
    final two = (int n) => n.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  String _ramLabel(SystemMetrics s) {
    if (s.ramTotalMb <= 1) return '${s.ramUsedMb.toStringAsFixed(0)} MB';
    return '${(s.ramUsedMb / 1024).toStringAsFixed(1)} / ${(s.ramTotalMb / 1024).toStringAsFixed(0)} GB';
  }

  Widget _panel(String title, Color color, List<Widget> children) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '> $title',
            style: style?.copyWith(
              fontFamily: 'monospace',
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
              color: color,
            ),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  Widget _bigValue(String text, Color color) {
    return Text(
      text,
      style: TextStyle(
        fontFamily: 'monospace',
        fontSize: 26,
        fontWeight: FontWeight.w800,
        color: color,
        shadows: [Shadow(color: color.withValues(alpha: 0.35), blurRadius: 8)],
      ),
    );
  }

  Widget _graph(List<double> data, Color color) {
    return SizedBox(
      height: 40,
      child: RealtimeGraph(values: data, color: color, height: 40),
    );
  }

  Widget _bar(double value, Color color) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: Container(
            height: 10,
            width: double.infinity,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: (value.clamp(0.0, 1.0)) * constraints.maxWidth,
                color: color,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _kv(String k, String v, Color c) {
    final mono = Theme.of(context).textTheme.bodySmall;
    return Column(
      children: [
        Text(
          k,
          style: mono?.copyWith(
            fontFamily: 'monospace',
            fontSize: 9,
            letterSpacing: 1,
            color: c.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          v,
          style: mono?.copyWith(
            fontFamily: 'monospace',
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: c,
          ),
        ),
      ],
    );
  }

  Widget _mini(String label, String a, String b) {
    return Expanded(
      child: _panel(label, _accent, [
        _bigValue(a, _accent),
        const SizedBox(height: 4),
        Text(
          b,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 11,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ]),
    );
  }

  String _fmtKb(double kbs) {
    if (kbs >= 1024) return '${(kbs / 1024).toStringAsFixed(1)}M';
    return kbs.toStringAsFixed(0);
  }

  String _fmtUptime(DateTime? start) {
    if (start == null) return '00:00';
    final d = DateTime.now().difference(start);
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final sec = d.inSeconds % 60;
    return '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }
}
