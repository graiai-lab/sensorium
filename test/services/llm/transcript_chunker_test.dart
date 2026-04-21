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
    test('short transcripts use single-pass', () {
      expect(TranscriptChunker.needsMapReduce('hello'), isFalse);
      expect(TranscriptChunker.needsMapReduce('a' * 10000), isFalse);
    });

    test('transcripts over threshold need map-reduce', () {
      expect(
        TranscriptChunker.needsMapReduce(
          'a' * (TranscriptChunker.singlePassThresholdChars + 1),
        ),
        isTrue,
      );
    });
  });
}
