import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/screens/asr_bench_screen.dart';

void main() {
  test('reads this process resident memory and its peak', () {
    final mem = processMemoryKb();
    expect(mem['VmRSS'], greaterThan(0));
    expect(mem['VmHWM'], greaterThanOrEqualTo(mem['VmRSS']!));
  });

  group('fusedTexts', () {
    late Directory dir;
    late File file;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('asr_bench_test_');
      file = File('${dir.path}/asr_note_free_x.jsonl');
    });

    tearDown(() => dir.deleteSync(recursive: true));

    void write(List<Map<String, dynamic>> rows) => file.writeAsStringSync(
      rows.map((r) => '${jsonEncode(r)}\n').join(),
    );

    test('a resumed file gives every piece, in manifest order', () {
      // Pieces 0 and 2 were decoded before the stop, piece 1 after the
      // resume, so the file holds them out of order around other rows.
      write([
        {'id': 'init@1', 'kind': 'init'},
        {'id': 'f/0', 'kind': 'piece', 'fused': 'chest pain'},
        {'id': 'f/2', 'kind': 'piece', 'fused': 'no fever'},
        {'id': 'init@2', 'kind': 'init'},
        {'id': 'f/1', 'kind': 'piece', 'fused': 'since Tuesday'},
        {'id': 'f/0#after-note', 'kind': 'piece', 'fused': 'other pass'},
      ]);
      expect(fusedTexts(file, ['f/0', 'f/1', 'f/2']), [
        'chest pain',
        'since Tuesday',
        'no fever',
      ]);
    });

    test('a piece with no row gives null, not a shorter transcript', () {
      write([
        {'id': 'f/0', 'kind': 'piece', 'fused': 'chest pain'},
        {'id': 'f/2', 'kind': 'piece', 'fused': 'no fever'},
      ]);
      expect(fusedTexts(file, ['f/0', 'f/1', 'f/2']), isNull);
    });
  });
}
