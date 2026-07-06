import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/sim_asr_service.dart';
import 'package:sensorium/widgets/sim_mode_panel.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    SimAsrStatus status = SimAsrStatus.idle,
    double progressFraction = 0,
    int segmentsDone = 0,
    String errorMessage = '',
    String transcript = '',
    String feedback = '',
    VoidCallback? onCancel,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SimModePanel(
            status: status,
            progressFraction: progressFraction,
            segmentsDone: segmentsDone,
            errorMessage: errorMessage,
            transcript: transcript,
            feedback: feedback,
            onCancel: onCancel ?? () {},
          ),
        ),
      ),
    );
  }

  group('SimModePanel', () {
    testWidgets('idle empty state shows record hint', (tester) async {
      await pump(tester);
      expect(
        find.text('Record a sim session, then stop to transcribe.'),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('transcribing shows percent, segments, progress, cancel', (
      tester,
    ) async {
      var cancelled = false;
      await pump(
        tester,
        status: SimAsrStatus.transcribing,
        progressFraction: 0.42,
        segmentsDone: 9,
        transcript: 'partial text so far',
        onCancel: () => cancelled = true,
      );

      expect(find.textContaining('42%'), findsOneWidget);
      expect(find.textContaining('9 segments'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, closeTo(0.42, 0.001));
      expect(find.text('partial text so far'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      expect(cancelled, isTrue);
    });

    testWidgets('loading state shows indeterminate progress', (tester) async {
      await pump(tester, status: SimAsrStatus.loadingModel);
      expect(find.text('Loading whisper model…'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull);
    });

    testWidgets('error state shows the message', (tester) async {
      await pump(
        tester,
        status: SimAsrStatus.error,
        errorMessage: 'No speech detected in the recording',
      );
      expect(
        find.text('No speech detected in the recording'),
        findsOneWidget,
      );
    });

    testWidgets('cancelled state labels the partial transcript', (
      tester,
    ) async {
      await pump(
        tester,
        status: SimAsrStatus.cancelled,
        transcript: 'partial',
      );
      expect(find.textContaining('cancelled'), findsOneWidget);
      expect(find.text('partial'), findsOneWidget);
    });

    testWidgets('done with feedback renders both panes', (tester) async {
      await pump(
        tester,
        status: SimAsrStatus.done,
        transcript: 'give atropine',
        feedback: '## 1. Case Summary & Timeline\nSTEMI.',
      );
      expect(find.text('give atropine'), findsOneWidget);
      expect(
        find.textContaining('Case Summary & Timeline'),
        findsOneWidget,
      );
    });
  });
}
