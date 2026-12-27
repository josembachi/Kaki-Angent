import 'dart:async';
import 'dart:io';
import 'dart:developer' as developer;
import 'package:flutter/services.dart';

/// Uma amostra de monitorização do sistema em tempo real.
class SystemMetrics {
  final double cpuPercent; // 0-100 (média de núcleos)
  final double ramUsedMb;
  final double ramTotalMb;
  final double? batteryPercent; // null se indisponível
  final double netRxKbs; // taxa de receção (KB/s)
  final double netTxKbs; // taxa de transmissão (KB/s)
  final int cores; // número de núcleos

  SystemMetrics({
    required this.cpuPercent,
    required this.ramUsedMb,
    required this.ramTotalMb,
    this.batteryPercent,
    this.netRxKbs = 0,
    this.netTxKbs = 0,
    required this.cores,
  });

  double get ramPercent =>
      ramTotalMb <= 0 ? 0 : (ramUsedMb / ramTotalMb).clamp(0.0, 1.0);

  SystemMetrics.empty()
      : cpuPercent = 0,
        ramUsedMb = 0,
        ramTotalMb = 1,
        batteryPercent = null,
        netRxKbs = 0,
        netTxKbs = 0,
        cores = 1;
}

/// Recolhe métricas do dispositivo em tempo real.
///
/// Fonte primária: **MethodChannel nativo** (`com.privateagent/system_info`)
/// que lê `/proc/stat`, `/proc/meminfo`, `/proc/net/dev` e a bateria
/// diretamente no lado Android. Estes ficheiros são legíveis por qualquer
/// app, pelo que funciona sempre sem permissões nem servidor externo.
class SystemMonitorService {
  SystemMonitorService._();
  static final SystemMonitorService instance = SystemMonitorService._();

  static const _channel = MethodChannel('com.privateagent/system_info');

  final StreamController<SystemMetrics> _controller =
      StreamController<SystemMetrics>.broadcast();

  Timer? _timer;

  Stream<SystemMetrics> get stream => _controller.stream;
  bool get isRunning => _timer != null;

  int get coreCount {
    try {
      return Platform.numberOfProcessors > 0 ? Platform.numberOfProcessors : 1;
    } catch (_) {
      return 1;
    }
  }

  /// Inicia a recolha periódica.
  void start({Duration interval = const Duration(milliseconds: 1200)}) {
    if (_timer != null) return;
    _timer = Timer.periodic(interval, (_) => _collect());
    _collect();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _collect() async {
    _emit(await _nativeCollect());
  }

  /// Amostra única on-demand (usada pela introspeção da IA / self-awareness).
  Future<SystemMetrics> snapshot() async {
    try {
      return await _nativeCollect();
    } catch (_) {
      return SystemMetrics.empty();
    }
  }

  void _emit(SystemMetrics m) {
    if (!_controller.isClosed) _controller.add(m);
  }

  /// Recolhe do lado nativo (Kotlin MethodChannel).
  Future<SystemMetrics> _nativeCollect() async {
    try {
      final info = await _channel.invokeMapMethod('getSystemInfo') ?? {};
      final totalKb = (info['ram_total_kb'] as num?)?.toDouble() ?? 0;
      final usedKb = (info['ram_used_kb'] as num?)?.toDouble() ?? 0;
      return SystemMetrics(
        cpuPercent: (info['cpu'] as num?)?.toDouble() ?? 0,
        ramUsedMb: usedKb / 1024,
        ramTotalMb: totalKb / 1024,
        batteryPercent: (info['battery'] as num?)?.toDouble(),
        netRxKbs: ((info['net_rx_bps'] as num?)?.toDouble() ?? 0) / 1024,
        netTxKbs: ((info['net_tx_bps'] as num?)?.toDouble() ?? 0) / 1024,
        cores: (info['cores'] as num?)?.toInt() ?? coreCount,
      );
    } catch (e) {
      developer.log('SysMonDart: native collect failed: $e');
      // Fallback: memória do processo + dados mínimos (nunca ecrã vazio).
      final processMb = _processMemoryMb();
      return SystemMetrics(
        cpuPercent: 0,
        ramUsedMb: processMb,
        ramTotalMb: processMb > 0 ? processMb * 4 : 1,
        batteryPercent: null,
        netRxKbs: 0,
        netTxKbs: 0,
        cores: coreCount,
      );
    }
  }

  double _processMemoryMb() {
    try {
      final mem = ProcessInfo.currentRss;
      if (mem > 0) return mem / (1024 * 1024);
    } catch (_) {}
    return 0;
  }
}
