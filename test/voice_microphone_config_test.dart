import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/config/voice_microphone_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VoiceMicrophoneConfig', () {
    test('when Gemini is speaking, Kali owns the microphone', () {
      final config = VoiceMicrophoneConfig();
      config.enabled = true;

      config.resolveOwner(geminiSpeaking: true, kaliSpeaking: false);

      expect(config.owner, MicrophoneOwner.kali);
    });

    test('when Kali is speaking, Gemini owns the microphone', () {
      final config = VoiceMicrophoneConfig();
      config.enabled = true;

      config.resolveOwner(geminiSpeaking: false, kaliSpeaking: true);

      expect(config.owner, MicrophoneOwner.gemini);
    });

    test('when both are silent, no owner is active', () {
      final config = VoiceMicrophoneConfig();
      config.enabled = true;

      config.resolveOwner(geminiSpeaking: false, kaliSpeaking: false);

      expect(config.owner, MicrophoneOwner.none);
    });
  });
}
