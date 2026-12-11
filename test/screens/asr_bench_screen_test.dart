import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/screens/asr_bench_screen.dart';

void main() {
  test('reads this process resident memory and its peak', () {
    final mem = processMemoryKb();
    expect(mem['VmRSS'], greaterThan(0));
    expect(mem['VmHWM'], greaterThanOrEqualTo(mem['VmRSS']!));
  });
}
