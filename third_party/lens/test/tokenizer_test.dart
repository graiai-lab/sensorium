import 'package:lens/src/tokenizer.dart';
import 'package:test/test.dart';

void main() {
  late BpeTokenizer tokenizer;

  setUpAll(() {
    tokenizer = BpeTokenizer.fromFile(
      '/home/grey/dev/graiai/lens/training_logs/'
      'phase2_best/tokenizer.json',
    );
  });

  test('encodes simple text', () {
    final result = tokenizer.encode('Patient presents with pneumonia');
    expect(result.inputIds.first, 50281); // [CLS]
    expect(result.inputIds.last, 50282); // [SEP]
    expect(result.inputIds.length, greaterThan(3));
    expect(result.attentionMask, everyElement(1));
    // ignore: avoid_print, test diagnostic output
    print('Token IDs: ${result.inputIds}');
    // ignore: avoid_print, test diagnostic output
    print('Offsets: ${result.offsets}');
  });

  test('handles empty text', () {
    final result = tokenizer.encode('');
    expect(result.inputIds, [50281, 50282]);
  });

  test('handles medical text with dosages', () {
    final result = tokenizer.encode(
      'Metformin 500mg BID for diabetes mellitus type 2',
    );
    expect(result.inputIds.first, 50281);
    expect(result.inputIds.last, 50282);
    expect(result.inputIds.length, greaterThan(5));
    // ignore: avoid_print, test diagnostic output
    print(
      'Medical text tokens: ${result.inputIds.length}',
    );
  });

  test('preserves newlines as byte tokens (regression: MDM problems=0)', () {
    // The ByteLevel pre-tokenizer must emit whitespace runs as their own
    // byte tokens (newline -> "Ċ"). A buggy pre-tokenizer regex that
    // dropped whitespace shifted the token stream and silently zeroed out
    // MDM PROBLEM entities on markdown notes. Lock that in.

    // Discover the newline token id without hardcoding it: encoding "\n"
    // yields [CLS, <newline>, SEP].
    final nl = tokenizer.encode('\n').inputIds;
    expect(nl.length, 3, reason: 'newline must produce exactly one token');
    final newlineId = nl[1];

    const note = '## Assessment\n1. Hyperlipidemia\n2. Depression';
    final ids = tokenizer.encode(note).inputIds;
    final newlineCount = ids.where((id) => id == newlineId).length;
    expect(
      newlineCount,
      2,
      reason: 'both newlines in the note must survive tokenization',
    );
  });

  test('offsets map back to original text', () {
    const text = 'Patient has pneumonia';
    final result = tokenizer.encode(text);

    for (var i = 0; i < result.offsets.length; i++) {
      final offset = result.offsets[i];
      if (offset != null) {
        final span = text.substring(offset.$1, offset.$2);
        // ignore: avoid_print, test diagnostic output
        print(
          'Token $i (id=${result.inputIds[i]}): '
          '"$span" [${offset.$1}:${offset.$2}]',
        );
      }
    }
  });
}
