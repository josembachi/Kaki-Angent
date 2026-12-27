import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../config/voice_microphone_config.dart';

class VoiceService {
  final stt.SpeechToText _speech = stt.SpeechToText();
  final FlutterTts _tts = FlutterTts();
  bool _isInitialized = false;
  bool _isListening = false;

  bool get isListening => _isListening;

  Future<void> init() async {
    if (_isInitialized) return;

    _isInitialized = await _speech.initialize(
      onError: (error) {
        _isListening = false;
      },
    );

    // Configure TTS
    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);
  }

  /// Start listening for speech. Returns transcribed text via callback.
  Future<void> startListening({
    required Function(String) onResult,
    Function(String)? onPartialResult,
    required Function() onDone,
  }) async {
    if (!_isInitialized) await init();
    if (!_isInitialized) return;

    _isListening = true;
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.gemini);
    }

    await _speech.listen(
      onResult: (SpeechRecognitionResult result) {
        if (!result.finalResult && onPartialResult != null) {
          onPartialResult(result.recognizedWords);
        }
        if (result.finalResult) {
          _isListening = false;
          onResult(result.recognizedWords);
          onDone();
        }
      },
      listenOptions: stt.SpeechListenOptions(
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
      ),
    );
  }

  /// Stop listening
  Future<void> stopListening() async {
    _isListening = false;
    await _speech.stop();
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.none);
    }
  }

  /// Speak text aloud
  Future<void> speak(String text) async {
    if (text.isEmpty) return;
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.kali);
    }
    await _tts.speak(text);
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.none);
    }
  }

  /// Stop speaking
  Future<void> stopSpeaking() async {
    await _tts.stop();
    if (VoiceMicrophoneConfig.instance.enabled) {
      await VoiceMicrophoneConfig.instance.setOwner(MicrophoneOwner.none);
    }
  }

  void dispose() {
    _speech.stop();
    _tts.stop();
  }
}
