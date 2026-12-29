import 'dart:async';
import 'package:flutter/material.dart';
import '../services/system_monitor_service.dart';
import 'realtime_graph.dart';

/// Cabeçalho "hacker" compacto para o ecrã de chat.
///
/// Mostra o logótipo do agente, o nome "KALI AGENT", métricas numéricas
/// em tempo real (CPU, RAM, rede, bateria) e duas sparklines.
class HackerHeader extends StatefulWidget {
  const HackerHeader({
    super.key,
    this.onTap,
    this.compact = false,
  });

  /// Ação ao tocar no cabeçalho (ex: abrir a tela de monitorização).
  final VoidCallback? onTap;
  final bool compact;

  @override
  State<HackerHeader> createState() => _HackerHeaderState();
}

class _HackerHeaderState extends State<HackerHeader>
    with SingleTickerProviderStateMixin {
  final SystemMonitorService _monitor = SystemMonitorService.instance;

  late final CircularBuffer _cpu = CircularBuffer(48);
  late final CircularBuffer _ram = CircularBuffer(48);

  late final AnimationController _scan;
  double _cpuPct = 0;
  double _ramUsedMb = 0;
  double _ramTotalMb = 1;
  double _rxKbs = 0;
  double _txKbs = 0;
  double? _battery;
  StreamSubscription<SystemMetrics>? _sub;

  @override
  void initState() {
    super.initState();
    _scan = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
    _sub = _monitor.stream.listen(_onMetrics);
    _monitor.start();
  }

  void _onMetrics(SystemMetrics m) {
    _cpu.add(m.cpuPercent);
    _ram.add(m.ramPercent * 100);
    setState(() {
      _cpuPct = m.cpuPercent;
      _ramUsedMb = m.ramUsedMb;
      _ramTotalMb = m.ramTotalMb;
      _rxKbs = m.netRxKbs;
      _txKbs = m.netTxKbs;
      _battery = m.batteryPercent;
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _scan.dispose();
    super.dispose();
  }

  Color get _accent => Theme.of(context).colorScheme.primary;
  Color get _cyan => Theme.of(context).colorScheme.secondary;
  Color get _dim => Theme.of(context).colorScheme.onSurface.withValues(
        alpha: 0.55,
      );

  @override
  Widget build(BuildContext context) {
    final mono =
        Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace');

    return InkWell(
      onTap: widget.onTap,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 600),
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 12 * (1 - t)),
            child: child,
          ),
        ),
        child: Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _accent.withValues(alpha: 0.45),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: _accent.withValues(alpha: 0.08),
                blurRadius: 12,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!widget.compact)
                Row(
                  children: [
                    _logo(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'KALI AGENT',
                              style: mono?.copyWith(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 2,
                                color: _accent,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _pill('● LIVE', _accent),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'neural interface v1.0',
                          style: mono?.copyWith(
                            fontSize: 9,
                            letterSpacing: 1,
                            color: _dim,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_battery != null)
                    _metric(
                      'BAT',
                      '${_battery!.round()}%',
                      _battery! < 20 ? Theme.of(context).colorScheme.error : _cyan,
                    ),
                  const SizedBox(width: 10),
                  AnimatedBuilder(
                    animation: _scan,
                    builder: (context, _) => Container(
                      width: 2,
                      height: 30,
                      alignment: Alignment(
                        0,
                        -(1 - 2 * (_scan.value - 0.5)),
                      ),
                      child: Container(
                        width: 2,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _accent,
                          borderRadius: BorderRadius.circular(2),
                          boxShadow: [
                            BoxShadow(
                              color: _accent.withValues(alpha: 0.7),
                              blurRadius: 6,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.compact) ...[
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('CPU ${_cpuPct.toStringAsFixed(1)}%', style: mono?.copyWith(fontSize: 9, color: _accent)),
                    Text('RAM ${_ramGb()}', style: mono?.copyWith(fontSize: 9, color: _cyan)),
                    Text('RX ${_fmtKb(_rxKbs)}  TX ${_fmtKb(_txKbs)}', style: mono?.copyWith(fontSize: 9, color: _dim)),
                    Text('${_monitor.coreCount}C', style: mono?.copyWith(fontSize: 9, color: _dim)),
                  ],
                ),
              ] else ...[
                const SizedBox(height: 10),
                _sparkRow(
                  'CPU',
                  '${_cpuPct.toStringAsFixed(3)}%',
                  _cpu.values,
                  _accent,
                ),
                const SizedBox(height: 6),
                _sparkRow(
                  'RAM',
                  _ramGb(),
                  _ram.values,
                  _cyan,
                  max: 100,
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '▽ RX ${_fmtKb(_rxKbs)}/s   △ TX ${_fmtKb(_txKbs)}/s',
                      style: mono?.copyWith(fontSize: 9, color: _dim),
                    ),
                    Text(
                      '${_monitor.coreCount} CORES',
                      style: mono?.copyWith(fontSize: 9, color: _dim),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _logo() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.asset(
        'assets/kali_ai_agent.png',
        width: 38,
        height: 38,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: 38,
          height: 38,
          color: _accent.withValues(alpha: 0.15),
          alignment: Alignment.center,
          child: Icon(Icons.two_k, color: _accent, size: 22),
        ),
      ),
    );
  }

  Widget _pill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 8,
          letterSpacing: 1,
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _metric(String label, String value, Color color) {
    final mono = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          label,
          style: mono?.copyWith(
            fontFamily: 'monospace',
            fontSize: 8,
            letterSpacing: 1,
            color: _dim,
          ),
        ),
        Text(
          value,
          style: mono?.copyWith(
            fontFamily: 'monospace',
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }

  String _ramGb() {
    if (_ramTotalMb <= 1) return '${_ramUsedMb.toStringAsFixed(0)}MB';
    return '${(_ramUsedMb / 1024).toStringAsFixed(1)}/${(_ramTotalMb / 1024).toStringAsFixed(0)}G';
  }

  String _fmtKb(double kbs) {
    if (kbs >= 1024) return '${(kbs / 1024).toStringAsFixed(1)}M';
    return kbs.toStringAsFixed(0);
  }

  Widget _sparkRow(String label, String value, List<double> data, Color color,
      {double max = 100}) {
    final mono = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        SizedBox(
          width: 32,
          child: Text(
            label,
            style: mono?.copyWith(
              fontFamily: 'monospace',
              fontSize: 9,
              letterSpacing: 1,
              color: _dim,
            ),
          ),
        ),
        Expanded(
          flex: 4,
          child: RealtimeGraph(
            values: data,
            color: color,
            height: 20,
            maxValue: max,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 52,
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: mono?.copyWith(
              fontFamily: 'monospace',
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}
