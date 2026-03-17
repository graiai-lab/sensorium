import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/data/demo_fixtures.dart';

void main() {
  group('DemoFixtures', () {
    test('conversationTranscript is not empty and has expected speakers', () {
      expect(DemoFixtures.conversationTranscript, isNotEmpty);
      expect(DemoFixtures.conversationTranscript, contains('DOCTOR:'));
      expect(DemoFixtures.conversationTranscript, contains('PATIENT:'));
    });

    test('dictationNote is not empty and has expected sections', () {
      expect(DemoFixtures.dictationNote, isNotEmpty);
      expect(DemoFixtures.dictationNote, contains('SUBJECTIVE:'));
      expect(DemoFixtures.dictationNote, contains('PLAN:'));
    });
  });
}
