import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'kali_bridge_service.dart';

/// Tipo de payload que chega da GUI do PC.
class SyncIncoming {
  final int id;
  final String kind; // 'chat' | 'action'
  final String? text;
  final String? action;
  final Map<String, dynamic>? params;

  const SyncIncoming({
    required this.id,
    required this.kind,
    this.text,
    this.action,
    this.params,
  });
}

/// Sincroniza o telemóvel com o hub no PC (e, através dele, com a GUI web).
///
/// O telemóvel é quem inicia a conversa: a cada [_intervalS] empurra o seu
/// estado para `POST /api/push` e recebe de volta a outbox com o que a GUI
/// quer que ele faça. Tudo o que consome é confirmado com
/// `POST /api/outbox/ack`.
class SyncService extends ChangeNotifier {
  SyncService._();
  static final SyncService instance = SyncService._();

  static const int defaultIntervalS = 5;
  static const Duration _timeout = Duration(seconds: 20);

  bool _enabled = false;
  bool _syncing = false;
  int _intervalS = defaultIntervalS;
  DateTime? _lastSyncAt;
  String? _lastError;
  bool _guiOnline = false;

  Timer? _timer;

  /// Devolve uma fotografia do estado a enviar ao hub.
  Future<Map<String, dynamic>> Function()? collectState;

  /// Chamado por cada mensagem vinda da GUI.
  Future<void> Function(String text)? onIncomingChat;

  /// Chamado por cada ação vinda da GUI.
  Future<void> Function(String action, Map<String, dynamic> params)?
  onIncomingAction;

  final KaliBridgeService _kali = KaliBridgeService();

  bool get enabled => _enabled;
  bool get syncing => _syncing;
  int get intervalS => _intervalS;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  bool get guiOnline => _guiOnline;

  // ── Configuração ──────────────────────────────────────────────────────

  Future<void> load() async {
    await _kali.loadConfig();
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool('sync_enabled') ?? false;
    _intervalS = prefs.getInt('sync_interval_s') ?? defaultIntervalS;
    if (_intervalS < 2) _intervalS = 2;
    if (_intervalS > 120) _intervalS = 120;
    if (_enabled) start();
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('sync_enabled', value);
    if (value) {
      start();
    } else {
      stop();
    }
    notifyListeners();
  }

  Future<void> setInterval(int seconds) async {
    _intervalS = seconds.clamp(2, 120);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('sync_interval_s', _intervalS);
    if (_enabled) start();
    notifyListeners();
  }

  void bind({
    required Future<Map<String, dynamic>> Function() collectState,
    required Future<void> Function(String text) onIncomingChat,
    required Future<void> Function(String action, Map<String, dynamic> params)
    onIncomingAction,
  }) {
    this.collectState = collectState;
    this.onIncomingChat = onIncomingChat;
    this.onIncomingAction = onIncomingAction;
    if (_enabled) start();
  }

  // ── Ciclo ─────────────────────────────────────────────────────────────

  void start() {
    stop();
    if (!_enabled) return;
    _timer = Timer.periodic(Duration(seconds: _intervalS), (_) => syncNow());
    // Primeira sincronização imediata.
    syncNow();
    developer.log(
      'Sync ligada: cada ${_intervalS}s para ${_kali.baseUrl}',
      name: 'Sync',
    );
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> syncNow() async {
    if (!_enabled || _syncing) return;
    if (collectState == null) return;
    _syncing = true;
    try {
      final payload = await collectState!();
      final res = await http
          .post(
            Uri.parse('${_kali.baseUrl}/api/push'),
            headers: {
              'Content-Type': 'application/json',
              'X-Auth-Token': _kali.token,
            },
            body: jsonEncode(payload),
          )
          .timeout(_timeout);

      if (res.statusCode != 200) {
        _lastError = 'HTTP ${res.statusCode}';
        _guiOnline = false;
        notifyListeners();
        return;
      }

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      _lastSyncAt = DateTime.now();
      _lastError = null;
      _guiOnline = true;
      notifyListeners();

      await _consumeOutbox((data['outbox'] as List?) ?? []);
    } catch (e) {
      _lastError = e.toString();
      _guiOnline = false;
      notifyListeners();
    } finally {
      _syncing = false;
    }
  }

  Future<void> _consumeOutbox(List rawItems) async {
    if (rawItems.isEmpty) return;
    final consumed = <int>[];
    for (final raw in rawItems) {
      if (raw is! Map) continue;
      final id = (raw['id'] as num?)?.toInt();
      final kind = (raw['kind'] ?? '').toString();
      final payload = (raw['payload'] as Map?) ?? const {};
      if (id == null) continue;
      try {
        if (kind == 'chat') {
          final text = (payload['text'] ?? '').toString().trim();
          if (text.isNotEmpty) await onIncomingChat?.call(text);
        } else if (kind == 'action') {
          final action = (payload['action'] ?? '').toString().trim();
          final params =
              (payload['params'] as Map?)?.cast<String, dynamic>() ??
              <String, dynamic>{};
          if (action.isNotEmpty) await onIncomingAction?.call(action, params);
        }
        consumed.add(id);
      } catch (e) {
        developer.log('Sync: item $id falhou: $e', name: 'Sync');
      }
    }
    if (consumed.isNotEmpty) {
      unawaited(_ack(consumed));
    }
  }

  Future<void> _ack(List<int> ids) async {
    try {
      await http
          .post(
            Uri.parse('${_kali.baseUrl}/api/outbox/ack'),
            headers: {
              'Content-Type': 'application/json',
              'X-Auth-Token': _kali.token,
            },
            body: jsonEncode({'ids': ids}),
          )
          .timeout(_timeout);
    } catch (e) {
      developer.log('Sync: ack falhou: $e', name: 'Sync');
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
