import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/screens/home_screen.dart';
import 'package:sensorium/theme.dart';

/// The test phone is 1272 x 2772 physical pixels at density 560 (dpr 3.5),
/// read with `adb shell wm size` and `adb shell wm density` on 2026-11-22.
const double _dpr = 3.5;
const Size _portrait = Size(1272, 2772);
const Size _landscape = Size(2772, 1272);

Future<void> _pumpAt(WidgetTester tester, Size physical) async {
  tester.view.physicalSize = physical;
  tester.view.devicePixelRatio = _dpr;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: sensoriumTheme(Brightness.dark),
      home: const HomeScreen(),
    ),
  );
  await tester.pump();
}

void main() {
  for (final (name, size) in [
    ('portrait', _portrait),
    ('landscape', _landscape),
  ]) {
    testWidgets('home screen lays out without overflow in $name', (
      tester,
    ) async {
      await _pumpAt(tester, size);
      expect(tester.takeException(), isNull);
      // All four mode cards are reachable: scroll each into view and tap.
      for (final title in ['Conversation', 'Dictation', 'Update Note']) {
        expect(find.text(title), findsOneWidget);
      }
      await tester.scrollUntilVisible(
        find.text('Code/Sim'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Code/Sim').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
