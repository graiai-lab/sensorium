import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/widgets/mdm_panel.dart';

void main() {
  Widget wrapInApp(Widget child) {
    return MaterialApp(home: Scaffold(body: child));
  }

  group('MdmPanel', () {
    testWidgets('shows spinner when analyzing', (tester) async {
      await tester.pumpWidget(
        wrapInApp(
          const MdmPanel(isAnalyzing: true),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Analyzing note for MDM level...'), findsOneWidget);
    });

    testWidgets('shows placeholder when no result', (tester) async {
      await tester.pumpWidget(
        wrapInApp(
          const MdmPanel(),
        ),
      );

      expect(find.textContaining('Analyze MDM'), findsOneWidget);
    });

    testWidgets('shows overall level and component breakdown', (tester) async {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        const MdmEntity(
          text: 'CBC ordered',
          type: MdmEntityType.dataCat1,
          startOffset: 10,
          endOffset: 21,
        ),
        const MdmEntity(
          text: 'IV antibiotics',
          type: MdmEntityType.riskModerate,
          startOffset: 22,
          endOffset: 36,
        ),
      ]);

      await tester.pumpWidget(
        wrapInApp(
          MdmPanel(result: result),
        ),
      );

      // Overall level
      expect(find.text('Moderate MDM'), findsOneWidget);

      // Component labels
      expect(find.text('Problems'), findsOneWidget);
      expect(find.text('Data'), findsOneWidget);
      expect(find.text('Risk'), findsOneWidget);
    });

    testWidgets('shows feedback suggestions when categories are weak', (
      tester,
    ) async {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'pneumonia',
          type: MdmEntityType.problemHigh,
          startOffset: 0,
          endOffset: 9,
        ),
        // No DATA, no RISK — both should get suggestions
      ]);

      await tester.pumpWidget(
        wrapInApp(
          MdmPanel(result: result),
        ),
      );

      // Should show feedback suggestions about weak areas
      expect(
        find.textContaining('tests ordered'),
        findsOneWidget,
        reason: 'Should show DATA improvement suggestion',
      );
      expect(
        find.textContaining('management decisions'),
        findsOneWidget,
        reason: 'Should show RISK improvement suggestion',
      );
    });

    testWidgets('shows no suggestions when all categories are strong', (
      tester,
    ) async {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'CHF exacerbation',
          type: MdmEntityType.problemModerate,
          startOffset: 0,
          endOffset: 16,
        ),
        const MdmEntity(
          text: 'echo reviewed',
          type: MdmEntityType.dataCat2,
          startOffset: 17,
          endOffset: 30,
        ),
        const MdmEntity(
          text: 'IV furosemide',
          type: MdmEntityType.riskModerate,
          startOffset: 31,
          endOffset: 44,
        ),
      ]);

      await tester.pumpWidget(
        wrapInApp(
          MdmPanel(result: result),
        ),
      );

      // No suggestions needed
      expect(find.textContaining('tests ordered'), findsNothing);
      expect(find.textContaining('management decisions'), findsNothing);
    });

    testWidgets('shows educational disclaimer', (tester) async {
      final result = MdmResult.fromEntities([
        const MdmEntity(
          text: 'headache',
          type: MdmEntityType.problemMinimal,
          startOffset: 0,
          endOffset: 8,
        ),
      ]);

      await tester.pumpWidget(
        wrapInApp(
          MdmPanel(result: result),
        ),
      );

      expect(find.textContaining('Educational feedback only'), findsOneWidget);
    });
  });
}
