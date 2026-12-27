import 'dart:async';
import 'package:flutter/services.dart';
import 'diagnostic_logger.dart';

import '../config/voice_microphone_config.dart';

class LiveVoiceService {
  static const MethodChannel _channel = MethodChannel('com.privateagent/live_service');
  static const EventChannel _eventChannel = EventChannel('com.privateagent/live_events');

  Stream<Map<String, dynamic>>? _eventStream;

  Stream<Map<String, dynamic>> get events {
    _eventStream ??= _eventChannel.receiveBroadcastStream().map((event) {
      if (event is Map) {
        final mapped = Map<String, dynamic>.from(event);
        final eventName = (mapped['event'] ?? 'unknown').toString();
        unawaited(DiagnosticLogger.instance.log('LIVE_VOICE', eventName,
          level: eventName.contains('error') ? 'ERROR' : 'INFO',
          status: eventName.toUpperCase()));
        return mapped;
      }
      return <String, dynamic>{'event': 'unknown', 'payload': event};
    });
    return _eventStream!;
  }

  /// Stream só com partials de fala (texto ao vivo durante chamada).
  Stream<String> get partials => events
      .where((e) => e['event'] == 'speech_partial')
      .map((e) => (e['text'] ?? '').toString())
      .where((t) => t.isNotEmpty);

  Future<bool> startLiveSession() async {
    return _invoke('startLiveSession');
  }

  Future<bool> stopLiveSession() async {
    return _invoke('stopLiveSession');
  }

  Future<bool> toggleMute() async {
    return _invoke('toggleMute');
  }

  Future<bool> interruptResponse() async {
    return _invoke('interruptResponse');
  }

  Future<bool> setOutputMuted(bool muted) async {
    return _invoke('setOutputMuted', {'muted': muted});
  }

  Future<bool> speakText(String text) async {
    await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.kali);
    final result = await _invoke('speakText', {'text': text});
    await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.none);
    return result;
  }

  Future<bool> isServiceRunning() async {
    return _invoke('isServiceRunning');
  }

  Future<bool> isMuted() async {
    return _invoke('isMuted');
  }

  Future<bool> startSingleListen() async {
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.gemini);
    }
    return _invoke('startSingleListen');
  }

  Future<bool> stopSingleListen() async {
    final result = await _invoke('stopSingleListen');
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.none);
    }
    return result;
  }

  Future<bool> startCallkitListen() async {
    return _invoke('startCallkitListen');
  }

  Future<bool> _invoke(String method, [Map<String, Object?>? arguments]) async {
    final started = DateTime.now();
    unawaited(DiagnosticLogger.instance.log('VOICE_CONTROL', 'METHOD_REQUESTED', details: {'method': method}));
    try {
      final result = await _channel.invokeMethod<bool>(method, arguments);
      final success = result ?? false;
      unawaited(DiagnosticLogger.instance.log('VOICE_CONTROL', 'METHOD_FINISHED',
        status: success ? 'SUCCESS' : 'REJECTED', durationMs: DateTime.now().difference(started).inMilliseconds,
        details: {'method': method}));
      return success;
    } on PlatformException catch (error) {
      unawaited(DiagnosticLogger.instance.log('VOICE_CONTROL', 'METHOD_FAILED', level: 'ERROR', status: 'FAILED',
        durationMs: DateTime.now().difference(started).inMilliseconds,
        details: {'method': method, 'error': error.message ?? error.code}));
      return false;
    }
  }
}
