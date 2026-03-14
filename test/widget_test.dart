import 'package:flutter_test/flutter_test.dart';

import 'package:sensorium/main.dart';

void main() {
  testWidgets('App launches smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const SensoriumApp());

    expect(find.text('Sensorium'), findsOneWidget);
    expect(find.text('Conversation'), findsOneWidget);
    expect(find.text('Dictation'), findsOneWidget);
  });
}
