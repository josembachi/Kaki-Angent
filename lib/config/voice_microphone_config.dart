import 'package:shared_preferences/shared_preferences.dart';

enum MicrophoneOwner {
  none,
  gemini,
  kali,
}

class VoiceMicrophoneConfig {
  VoiceMicrophoneConfig();

  static final VoiceMicrophoneConfig instance = VoiceMicrophoneConfig();

  static const String _enabledKey = 'voice_microphone_exclusive_mode';
  static const String _ownerKey = 'voice_microphone_owner';

  bool enabled = false;
  MicrophoneOwner owner = MicrophoneOwner.none;

  bool get geminiHasMicrophone => enabled && owner == MicrophoneOwner.gemini;
  bool get kaliHasMicrophone => enabled && owner == MicrophoneOwner.kali;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_enabledKey) ?? false;
      final savedOwner = prefs.getString(_ownerKey);

      owner = MicrophoneOwner.values.firstWhere(
        (candidate) => candidate.name == savedOwner,
        orElse: () => MicrophoneOwner.none,
      );
    } catch (_) {
      // fallback in-memory only when the platform plugin is unavailable
    }

    if (!enabled) {
      owner = MicrophoneOwner.none;
    }
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    if (!enabled) {
      owner = MicrophoneOwner.none;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, enabled);
      await prefs.setString(_ownerKey, owner.name);
    } catch (_) {
      // ignore platform storage bootstrap errors; state is still managed in memory
    }
  }

  Future<void> resolveOwner({
    required bool geminiSpeaking,
    required bool kaliSpeaking,
  }) async {
    if (!enabled) {
      owner = MicrophoneOwner.none;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_ownerKey, owner.name);
      } catch (_) {
        // ignore plugin bootstrap issues during tests or early startup
      }
      return;
    }

    if (geminiSpeaking && !kaliSpeaking) {
      owner = MicrophoneOwner.kali;
    } else if (kaliSpeaking && !geminiSpeaking) {
      owner = MicrophoneOwner.gemini;
    } else {
      owner = MicrophoneOwner.none;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_ownerKey, owner.name);
    } catch (_) {
      // ignore plugin bootstrap issues during tests or early startup
    }
  }

  Future<void> setOwner(MicrophoneOwner nextOwner) async {
    owner = enabled ? nextOwner : MicrophoneOwner.none;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_ownerKey, owner.name);
    } catch (_) {
      // ignore plugin bootstrap issues during tests or early startup
    }
  }

  String describeOwner() {
    if (!enabled) {
      return 'microfone compartilhado';
    }

    switch (owner) {
      case MicrophoneOwner.gemini:
        return 'Gemini com posse do microfone';
      case MicrophoneOwner.kali:
        return 'Kali Agent com posse do microfone';
      case MicrophoneOwner.none:
        return 'sem operador ativo';
    }
  }
}
