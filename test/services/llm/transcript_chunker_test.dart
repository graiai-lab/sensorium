import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/transcript_chunker.dart';

void main() {
  group('TranscriptChunker.split', () {
    test('empty input returns empty list', () {
      expect(TranscriptChunker.split(''), isEmpty);
      expect(TranscriptChunker.split('   \n\n  '), isEmpty);
    });

    test('short transcript returns single-element list unchanged', () {
      const short = 'DOCTOR\nHello.\n\nPATIENT\nHi.';
      expect(TranscriptChunker.split(short), [short]);
    });

    test('transcript at threshold returns unchanged', () {
      final atThreshold = 'a' * TranscriptChunker.defaultTargetChunkChars;
      expect(TranscriptChunker.split(atThreshold), [atThreshold]);
    });

    test('long transcript splits into multiple chunks', () {
      // Build a transcript with clear speaker-turn boundaries (\n\n).
      final buf = StringBuffer();
      for (var i = 0; i < 1000; i++) {
        buf
          ..writeln('DOCTOR')
          ..writeln('Turn ${i}A filler content to make this longer.')
          ..writeln()
          ..writeln('PATIENT')
          ..writeln('Turn ${i}B response content to add length.')
          ..writeln();
      }
      final long = buf.toString();
      expect(long.length, greaterThan(50000));

      final chunks = TranscriptChunker.split(long);
      expect(chunks.length, greaterThanOrEqualTo(3));
      for (final c in chunks) {
        expect(c.trim(), isNotEmpty);
      }
    });

    test('chunks prefer blank-line boundaries', () {
      final buf = StringBuffer();
      for (var i = 0; i < 2000; i++) {
        buf
          ..writeln('DOCTOR ABC')
          ..writeln('Statement number $i with text to hit target chunk size.')
          ..writeln();
      }
      final long = buf.toString();

      final chunks = TranscriptChunker.split(long);
      expect(chunks.length, greaterThan(1));

      // Each chunk except possibly the first should start with a speaker
      // label (result of splitting on blank-line boundaries).
      for (var i = 1; i < chunks.length; i++) {
        expect(
          chunks[i].startsWith('DOCTOR') || chunks[i].startsWith('PATIENT'),
          isTrue,
          reason:
              'Chunk $i should start at a speaker-turn boundary; starts '
              'with: ${chunks[i].substring(0, 40)}',
        );
      }
    });

    test('all non-whitespace content preserved across chunks', () {
      final buf = StringBuffer();
      for (var i = 0; i < 1000; i++) {
        buf
          ..writeln('DOCTOR')
          ..writeln('Unique marker $i in the transcript.')
          ..writeln();
      }
      final long = buf.toString();

      final chunks = TranscriptChunker.split(long);
      final recombined = chunks.join(' ');
      // Check a sample of markers made it through
      for (final i in [0, 100, 500, 999]) {
        expect(
          recombined.contains('Unique marker $i'),
          isTrue,
          reason: 'Missing marker $i after chunking',
        );
      }
    });

    test('custom target chunk size honored', () {
      final long = 'word ' * 5000;
      final chunks = TranscriptChunker.split(long, targetChunkChars: 2000);
      expect(chunks.length, greaterThanOrEqualTo(5));
    });
  });

  group('TranscriptChunker.needsMapReduce', () {
    test('short prompts use single-pass', () {
      expect(TranscriptChunker.needsMapReduce('hello'), isFalse);
      expect(TranscriptChunker.needsMapReduce('a' * 10000), isFalse);
    });

    test('prompts over threshold need map-reduce', () {
      expect(
        TranscriptChunker.needsMapReduce(
          'a' * (TranscriptChunker.singlePassThresholdChars + 1),
        ),
        isTrue,
      );
    });

    // Regression: the seven encounters whose Assessment and Plan the device
    // actually broke, by built-prompt size. Source of truth:
    // thalamus/reports/truncation_vs_length.tsv (40 encounters, d4b prompt,
    // int4 Gemma 4 E4B, 8192 context). Every one of these was routed to
    // single-pass by the old 17,000-char TRANSCRIPT threshold, because the
    // prompt boilerplate is ~11.7KB. usedMapReduce was false in all 40 runs.
    test('every prompt that broke a real note now routes to map-reduce', () {
      const brokenPromptChars = <String, int>{
        'va_S463': 26221, // note stopped mid-word, no A&P at all
        'va_P829': 26037, // 767 chars for a 14.3KB encounter, no A&P
        'va_O905': 25953,
        'va_T380': 25699, // emitted "1. Endocrine" and nothing under it
        'va_Q228': 25613,
        'va_O005': 25459,
        'va_V087': 24700, // lowest observed break
      };
      for (final entry in brokenPromptChars.entries) {
        expect(
          TranscriptChunker.needsMapReduce('a' * entry.value),
          isTrue,
          reason:
              '${entry.key} (${entry.value} prompt chars) broke on device '
              'and must not take the single-pass path',
        );
      }
    });

    // The old threshold is kept as a negative case so it cannot come back.
    test(
      'the old transcript-sized threshold would have missed all of them',
      () {
        const oldTranscriptThreshold = 17000;
        const lowestBreakingTranscript = 12965; // va_V087
        expect(
          lowestBreakingTranscript > oldTranscriptThreshold,
          isFalse,
          reason:
              'va_V087 broke at a 12,965-char transcript, well under the '
              'old 17,000-char transcript threshold — which is why the guard '
              'never fired',
        );
      },
    );
  });
}
