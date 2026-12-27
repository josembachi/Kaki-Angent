import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/io.dart';

/// Reconnecting transport for live agent events. Persisted task events remain
/// authoritative and should be fetched after every reconnect.
class AgentRealtimeChannel {
  AgentRealtimeChannel({required this.uri, this.protocols, this.headers = const {}, this.maxReconnectDelay = const Duration(seconds: 30)});
  final Uri uri;
  final Iterable<String>? protocols;
  final Map<String, dynamic> headers;
  final Duration maxReconnectDelay;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _retry;
  bool _disposed = false, _connected = false;
  int _attempt = 0;
  Stream<Map<String, dynamic>> get events => _events.stream;
  bool get isConnected => _connected;

  Future<void> connect() async {
    if (_disposed || _connected) return;
    _retry?.cancel();
    try {
      final channel = IOWebSocketChannel.connect(uri, protocols: protocols, headers: headers);
      _channel = channel;
      await channel.ready;
      if (_disposed) { await channel.sink.close(); return; }
      _connected = true;
      _attempt = 0;
      _events.add({'type': 'connected'});
      _subscription = channel.stream.listen((data) {
        try {
          final value = jsonDecode(data.toString());
          if (value is Map<String, dynamic>) _events.add(value);
        } catch (error) {
          _events.add({'type': 'protocol_error', 'message': error.toString()});
        }
      }, onError: (Object error) => _disconnected(error),
        onDone: () => _disconnected('Servidor fechou o WebSocket.'), cancelOnError: true);
    } catch (error) { _disconnected(error); }
  }

  void _disconnected(Object error) {
    _connected = false;
    _events.add({'type': 'disconnected', 'message': error.toString()});
    _subscription = null;
    _channel = null;
    if (_disposed) return;
    _attempt++;
    final seconds = 1 << (_attempt.clamp(1, 5).toInt() - 1);
    final delay = Duration(seconds: seconds);
    _retry?.cancel();
    _retry = Timer(delay > maxReconnectDelay ? maxReconnectDelay : delay, () => unawaited(connect()));
  }

  void send(Map<String, dynamic> message) {
    if (!_connected || _channel == null) throw StateError('WebSocket não está ligado.');
    _channel!.sink.add(jsonEncode(message));
  }

  Future<void> dispose() async {
    _disposed = true;
    _retry?.cancel();
    await _subscription?.cancel();
    await _channel?.sink.close();
    _connected = false;
    await _events.close();
  }
}
