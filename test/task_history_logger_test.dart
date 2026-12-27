import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/task_history_logger.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('logs observations and errors to background files', () async {
    await TaskHistoryLogger.clearHistory();
    await TaskHistoryLogger.clearBackgroundLogs();

    await TaskHistoryLogger.logObservation(
      'goal-test',
      'step-1',
      'screen dump sample',
      'data:image/png;base64,abc123',
    );

    await TaskHistoryLogger.logError(
      'goal-test',
      'step-1',
      'Could not find button',
      'Exception: failed',
    );

    final observationFile = await TaskHistoryLogger.backgroundObservationsFile;
    final errorFile = await TaskHistoryLogger.backgroundErrorsFile;

    expect(await observationFile.exists(), isTrue);
    expect(await errorFile.exists(), isTrue);

    final observationContent = await observationFile.readAsString();
    final errorContent = await errorFile.readAsString();

    expect(observationContent, contains('goal-test'));
    expect(observationContent, contains('screen dump sample'));
    expect(observationContent, contains('data:image/png;base64,abc123'));

    expect(errorContent, contains('goal-test'));
    expect(errorContent, contains('Could not find button'));
    expect(errorContent, contains('Exception: failed'));
  });
}
