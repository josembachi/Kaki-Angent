import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'dart:developer';
import 'config/feature_flags.dart';
import 'services/ai_service.dart';
import 'services/agent_task_database.dart';
import 'services/diagnostic_logger.dart';
import 'screens/home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'overlay_main.dart';

@pragma("vm:entry-point")
void overlayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        canvasColor: Colors.transparent,
        scaffoldBackgroundColor: Colors.transparent,
        cardColor: Colors.white,
        dialogBackgroundColor: Colors.transparent,
        primaryColor: const Color(0xFF4F46E5),
        useMaterial3: true,
        colorScheme: const ColorScheme.light(
          background: Colors.transparent,
          primary: Color(0xFF4F46E5),
          surface: Colors.white,
          onSurface: Color(0xFF1E293B),
          onPrimary: Colors.white,
        ),
      ),
      builder: (context, child) {
        return Container(color: Colors.transparent, child: child);
      },
      home: const OverlayApp(),
    ),
  );
}

enum AgentTheme {
  light,
  dark,
  future;

  static AgentTheme fromStored(String? s) {
    switch (s) {
      case 'light':
        return AgentTheme.light;
      case 'future':
        return AgentTheme.future;
      case 'dark':
        return AgentTheme.dark;
      default:
        return AgentTheme.dark;
    }
  }
}

final ValueNotifier<AgentTheme> themeNotifier = ValueNotifier(AgentTheme.dark);

bool isFutureMode() => themeNotifier.value == AgentTheme.future;

/// Paleta reutilizada nos ecrãs quando o modo Futurista ('future') está ativo.
abstract final class FutureColors {
  static const bg = Color(0xFF050A15);
  static const surface = Color(0xFF081120);
  static const border = Color(0xFF00E5FF);
  static const surfaceHigh = Color(0xFF0E1B2E);
  static const dim = Color(0xFF7FA6BF);
  static const accent = Color(0xFFFFB300);
}

void Function(String task)? onOverlayTask;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    unawaited(DiagnosticLogger.instance.log('FLUTTER_FRAMEWORK', 'UNCAUGHT_FLUTTER_ERROR',
      level: 'ERROR', status: 'FAILED', details: {
        'exception': details.exceptionAsString(),
        'library': details.library ?? 'unknown',
      }));
  };
  ui.PlatformDispatcher.instance.onError = (error, stack) {
    unawaited(DiagnosticLogger.instance.log('DART_RUNTIME', 'UNCAUGHT_ASYNC_ERROR',
      level: 'ERROR', status: 'FAILED', details: {'error': error.toString()}));
    return false;
  };
  unawaited(DiagnosticLogger.instance.log('APP', 'APP_STARTING'));

  if (FeatureFlags.floatingOverlayEnabled) {
    FlutterOverlayWindow.overlayListener.listen((event) {
      log("Main app received from overlay: $event");
      if (event is String && event.trim().isNotEmpty) {
        if (onOverlayTask != null) {
          onOverlayTask!(event.trim());
        } else {
          log("Warning: overlay task received but no handler registered yet");
        }
      }
    });
  }

  final prefs = await SharedPreferences.getInstance();
  await AgentTaskDatabase.instance.recoverInterruptedTasks();
  await AiService().ensureDefaultSettings();
  themeNotifier.value = AgentTheme.fromStored(prefs.getString('themeMode'));

  final onboardingCompleted = prefs.getBool('onboarding_completed') ?? false;

  runApp(PrivateAgentApp(onboardingCompleted: onboardingCompleted));
}

class PrivateAgentApp extends StatelessWidget {
  final bool onboardingCompleted;
  const PrivateAgentApp({super.key, required this.onboardingCompleted});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AgentTheme>(
      valueListenable: themeNotifier,
      builder: (context, AgentTheme mode, child) {
        final future = mode == AgentTheme.future;
        final themeMode = (mode == AgentTheme.dark || future)
            ? ThemeMode.dark
            : ThemeMode.light;
        final theme = future ? _futureTheme() : _lightTheme();
        final darkTheme = future ? _futureTheme() : _darkTheme();
        return MaterialApp(
          title: 'Kali Agent',
          debugShowCheckedModeBanner: false,
          themeMode: themeMode,
          theme: theme,
          darkTheme: darkTheme,
          home: onboardingCompleted
              ? const HomeScreen()
              : const OnboardingScreen(),
        );
      },
    );
  }
}

ThemeData _lightTheme() {
  return ThemeData(
    brightness: Brightness.light,
    fontFamily: 'monospace',
    primaryColor: const Color(0xFF00B96E), // neon verde hacker
    scaffoldBackgroundColor: const Color(
      0xFF14171E,
    ), // carbono escuro (claro reduzido)
    colorScheme: const ColorScheme.light(
      primary: Color(0xFF00B96E), // neon verde
      secondary: Color(0xFF00D9C0), // ciano
      surface: Color(0xFF1A1E27), // card carbono
      onSurface: Color(0xFFD7DEE8), // texto claro-acinzentado
      surfaceContainerHighest: Color(0xFF222732),
      error: Color(0xFFFF4D6D),
    ),
    useMaterial3: true,
    appBarTheme: const AppBarTheme(
      centerTitle: true,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      foregroundColor: Color(0xFFD7DEE8),
      iconTheme: IconThemeData(color: Color(0xFFD7DEE8)),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: const Color(0xFF1A1E27),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFF2A2F3A), width: 1),
      ),
    ),
  );
}

ThemeData _darkTheme() {
  return ThemeData(
    brightness: Brightness.dark,
    fontFamily: 'monospace',
    primaryColor: const Color(0xFF00FF9C), // neon verde puro
    scaffoldBackgroundColor: const Color(0xFF050A0F), // preto deep
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFF00FF9C), // neon verde
      secondary: Color(0xFF00E5FF), // neon ciano
      surface: Color(0xFF0B1218), // card deep black
      onSurface: Color(0xFFE6F1EA), // texto claro
      surfaceContainerHighest: Color(0xFF111A22), // slate-900
      error: Color(0xFFFF2E63),
    ),
    useMaterial3: true,
    appBarTheme: const AppBarTheme(
      centerTitle: true,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      foregroundColor: Color(0xFFE6F1EA),
      iconTheme: IconThemeData(color: Color(0xFFE6F1EA)),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: const Color(0xFF0B1218),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: const Color(0xFF1B2A22).withOpacity(0.7),
          width: 1,
        ),
      ),
    ),
  );
}

/// Tema futurista azulado — primary/secondary no tom da caixa MEMORY
/// e todas as bordas no mesmo azul (`#00E5FF`).
ThemeData _futureTheme() {
  return ThemeData(
    brightness: Brightness.dark,
    fontFamily: 'monospace',
    primaryColor: const Color(0xFF00E5FF),
    scaffoldBackgroundColor: const Color(0xFF050A15), // navy deep
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFF00E5FF), // ciano MEMORY
      secondary: Color(0xFF00E5FF), // ciano MEMORY
      surface: Color(0xFF081120), // card navy
      onSurface: Color(0xFFDFF3FF), // texto azulado claro
      surfaceContainerHighest: Color(0xFF0E1B2E), // navy slate
      error: Color(0xFFFF4D6D),
    ),
    useMaterial3: true,
    appBarTheme: const AppBarTheme(
      centerTitle: true,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      foregroundColor: Color(0xFFDFF3FF),
      iconTheme: IconThemeData(color: Color(0xFF00E5FF)),
      actionsIconTheme: IconThemeData(color: Color(0xFF00E5FF)),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: const Color(0xFF00E5FF).withOpacity(0.3),
      thickness: 0.5,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: const Color(0xFF081120),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: const Color(0xFF00E5FF).withOpacity(0.4),
          width: 1.2,
        ),
      ),
    ),
  );
}
