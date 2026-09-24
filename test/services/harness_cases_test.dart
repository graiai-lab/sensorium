import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/harness_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every bundled case is listed, sorted', () async {
    final ids = await HarnessCases.ids();
    expect(ids, isNotEmpty);
    expect(ids, orderedEquals([...ids]..sort()));
    expect(ids.where((id) => id.startsWith('va_')), isNotEmpty);
    expect(ids.where((id) => id.startsWith('adm_')), isNotEmpty);
  });

  test('a prefix selects one set', () async {
    final adm = await HarnessCases.ids(prefix: 'adm_');
    expect(adm, hasLength(40));
    expect(adm.every((id) => id.startsWith('adm_')), isTrue);
  });

  test('a limit takes the first n', () async {
    final some = await HarnessCases.ids(prefix: 'va_', limit: 3);
    expect(some, hasLength(3));
    final all = await HarnessCases.ids(prefix: 'va_');
    expect(some, all.take(3));
  });

  test('nothing matching is empty, and require() stops the caller', () async {
    expect(await HarnessCases.ids(prefix: 'nosuchprefix_'), isEmpty);
    expect(
      () => HarnessCases.require(const [], prefix: 'nosuchprefix_'),
      throwsA(isA<NoHarnessCases>()),
    );
    expect(HarnessCases.require(const ['va_C737']), ['va_C737']);
  });
}
