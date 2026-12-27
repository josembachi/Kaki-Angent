import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode, kProfileMode;
import 'package:shared_preferences/shared_preferences.dart';

import 'action_handler.dart';
import 'ai_service.dart';
import 'command_memory_service.dart';
import 'error_memory_service.dart';
import 'kali_bridge_service.dart';
import 'location_agent_service.dart';
import 'screen_automation_service.dart';
import 'shizuku_service.dart';
import 'system_monitor_service.dart';
import 'telegram_service.dart';
import 'terminal_service.dart';
import 'termux_bridge_service.dart';
import 'unified_memory_service.dart';

/// "Ver e sentir-se" — a IA sabe o estado de si mesma e do sistema onde roda.
///
/// Recolhe um snapshot em tempo real de: kernel, saúde de cada serviço,
/// executors ativos, logs do terminal, memórias, sistema (CPU/RAM/rede/bateria)
/// e — em modo full — acessibilidade, Termux/Kali e process count.
class RuntimeIntrospectionService {
  RuntimeIntrospectionService._();
  static final RuntimeIntrospectionService instance =
      RuntimeIntrospectionService._();

  AiService? _ai;
  ShizukuService? _shizuku;
  ScreenAutomationService? _screen;
  TermuxBridgeService? _termux;
  KaliBridgeService? _kali;
  TelegramService? _telegram;
  ActionHandler? _handler;

  bool _enabled = true;
  final DateTime _started = DateTime.now();

  bool get enabled => _enabled;

  AiService? get ai => _ai;
  ShizukuService? get shizuku => _shizuku;
  ScreenAutomationService? get screen => _screen;
  TermuxBridgeService? get termux => _termux;
  KaliBridgeService? get kali => _kali;
  TelegramService? get telegram => _telegram;
  ActionHandler? get handler => _handler;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool('self_introspection_enabled') ?? true;
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('self_introspection_enabled', value);
  }

  void configure({
    AiService? aiService,
    ShizukuService? shizuku,
    ScreenAutomationService? screen,
    TermuxBridgeService? termux,
    KaliBridgeService? kali,
    TelegramService? telegram,
    ActionHandler? handler,
  }) {
    _ai = aiService ?? _ai;
    _shizuku = shizuku ?? _shizuku;
    _screen = screen ?? _screen;
    _termux = termux ?? _termux;
    _kali = kali ?? _kali;
    _telegram = telegram ?? _telegram;
    _handler = handler ?? _handler;
  }

  String get _buildMode {
    if (kReleaseMode) return 'RELEASE';
    if (kProfileMode) return 'PROFILE';
    return 'DEBUG';
  }

  /// Recolhe o snapshot e devolve texto estruturado para a IA ler.
  Future<String> inspect({bool full = false}) async {
    if (!_enabled) {
      return 'Introspeção de runtime está desativada nas definições.';
    }
    final sb = StringBuffer();
    sb.writeln('SELF//RUNTIME (${DateTime.now().toIso8601String()})');
    try {
      sb.writeln('processo: ${Platform.operatingSystem} '
          '${Platform.operatingSystemVersion} | build=$_buildMode | '
          'up=${_uptime()}');
    } catch (_) {}

    _aiFacts(sb);
    _shizukuFacts(sb);
    _locationFacts(sb);
    _executorFacts(sb);

    if (full) {
      _accessibilityFacts(sb);
      _bridgesFacts(sb);
      _telegramFacts(sb);
      _memoryFacts(sb);
      _terminalFacts(sb);
    }

    await _systemFacts(sb);
    return sb.toString();
  }

  static String _onoff(bool v) => v ? 'ON' : 'OFF';

  String _uptime() {
    final d = DateTime.now().difference(_started);
    final mins = d.inMinutes;
    return '${mins ~/ 60}h${(mins % 60).toString().padLeft(2, '0')}m';
  }

  void _aiFacts(StringBuffer sb) {
    final a = _ai;
    if (a == null) {
      sb.writeln('ai: (sem referência)');
      return;
    }
    final host = Uri.tryParse(a.baseUrl)?.host ?? a.baseUrl;
    sb.writeln('ai: configurada=${a.isConfigured} modelo=${a.model} '
        'host=$host temp=${a.temperature} max_tokens=${a.maxTokens}');
  }

  void _shizukuFacts(StringBuffer sb) {
    final s = _shizuku;
    if (s != null) {
      sb.writeln('shizuku: disponível=${s.isAvailable} permissão=${s.hasPermission}');
    }
  }

  Future<void> _accessibilityFacts(StringBuffer sb) async {
    final sc = _screen;
    if (sc != null) {
      try {
        final running = await sc.isServiceRunning();
        sb.writeln('acessibilidade: ${_onoff(running)} '
            '(posso ver/clicar o ecrã)');
      } catch (e) {
        sb.writeln('acessibilidade: erro ($e)');
      }
    }
  }

  Future<void> _bridgesFacts(StringBuffer sb) async {
    if (_termux != null) {
      try {
        final up = await _termux!.isServerRunning();
        sb.writeln('termux: servidor ${_onoff(up)} (127.0.0.1:8765)');
      } catch (_) {
        sb.writeln('termux: servidor OFF (nao responde)');
      }
    }
    if (_kali != null) {
      try {
        final up = await _kali!.isServerRunning();
        final host = _kali!.host.isNotEmpty ? _kali!.host : 'sem host';
        sb.writeln('kali: servidor ${_onoff(up)} (host=$host)');
      } catch (_) {
        sb.writeln('kali: servidor OFF');
      }
    }
  }

  void _telegramFacts(StringBuffer sb) {
    final t = _telegram;
    if (t != null) {
      sb.writeln('telegram: ativo=${t.isEnabled} '
          'token=${t.botToken.isNotEmpty ? 'definido' : 'vazio'}');
    }
  }

  Future<void> _locationFacts(StringBuffer sb) async {
    final loc = LocationAgentService.instance;
    final perm = await loc.hasLocationPermission();
    final km = await loc.dailyDistanceKm();
    sb.writeln('localização: permissão=$perm gps_ativo=$perm '
        'tracking=${_onoff(loc.isTracking)} km_hoje=${km.toStringAsFixed(2)}');
  }

  void _executorFacts(StringBuffer sb) {
    final h = _handler;
    if (h != null) {
      if (h.isTaskRunning) {
        sb.writeln('executor: TAREFA EM EXECUÇÃO agora');
      } else {
        sb.writeln('executor: idle (sem tarefa a correr)');
      }
    }
  }

  Future<void> _memoryFacts(StringBuffer sb) async {
    try {
      final allM = await UnifiedMemoryService.loadAllMessages();
      sb.writeln('memória_unificada: ${allM.length} mensagens');
    } catch (_) {}
    try {
      final cmdSteps = CommandMemoryService.instance.length;
      sb.writeln('memória_comandos: ${cmdSteps} passos');
    } catch (_) {}
    try {
      final errors = await ErrorMemoryService.getEntries();
      sb.writeln('memória_erros: ${errors.length} lições');
    } catch (_) {}
  }

  Future<void> _terminalFacts(StringBuffer sb) async {
    final entries = TerminalService.instance.entries;
    if (entries.isEmpty) {
      sb.writeln('terminal: vazio (nada executado em memória)');
      return;
    }
    final errors = entries
        .where((e) =>
            e.type == TerminalEntryType.error ||
            (e.status != null && e.status!.toUpperCase().contains('ERROR')))
        .length;
    sb.writeln('terminal: ${entries.length} linhas p/ (${errors} erros)');
    final tail = entries.length > 8
        ? entries.sublist(entries.length - 8)
        : entries;
    for (final e in tail) {
      final t = e.targetLabel;
      sb.writeln(
          '  ${TerminalService.getTimestamp(e)} ${t.isNotEmpty ? "[$t] " : ''}'
          '${e.type.name}: ${e.text.replaceAll('\n', ' ').trim()}');
    }
  }

  Future<void> _systemFacts(StringBuffer sb) async {
    final m = await SystemMonitorService.instance.snapshot();
    sb.writeln('sistema: cpu=${m.cpuPercent.toStringAsFixed(1)}% '
        'ram=${m.ramUsedMb.toStringAsFixed(0)}/${m.ramTotalMb.toStringAsFixed(0)}MB '
        'battery=${m.batteryPercent != null ? '${m.batteryPercent!.round()}%' : 'n/a'} '
        'rx=${m.netRxKbs.toStringAsFixed(0)}KB/s tx=${m.netTxKbs.toStringAsFixed(0)}KB/s '
        'cores=${m.cores}');
  }
}