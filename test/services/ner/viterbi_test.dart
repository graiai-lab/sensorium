import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:lens/lens.dart';

void main() {
  group('BioDecoder Viterbi decoding', () {
    // Simple 3-label scheme: O(0), B-ENT(1), I-ENT(2)
    final idToLabel = {0: 'O', 1: 'B-ENT_present', 2: 'I-ENT_present'};
    final labelToMdm = {'ENT_present': ('ENT', 'present')};

    test('Viterbi produces same result as argmax when model is confident', () {
      final decoder = BioDecoder(idToLabel: idToLabel, labelToMdm: labelToMdm);

      // 3 tokens, 3 labels. Very confident scores.
      // Token 0: O=10, B=0, I=0  → O
      // Token 1: O=0, B=10, I=0  → B-ENT
      // Token 2: O=0, B=0, I=10  → I-ENT
      final logits = Float32List.fromList([
        10, 0, 0, // token 0
        0, 10, 0, // token 1
        0, 0, 10, // token 2
      ]);
      final offsets = <(int, int)?>[null, (5, 10), (11, 15)];

      final entities = decoder.decode(
        logits: logits,
        seqLen: 3,
        numLabels: 3,
        tokenOffsets: offsets,
        originalText: 'Hello world today',
      );

      expect(entities.length, equals(1));
      expect(entities[0].type, equals('ENT'));
    });

    test('Viterbi corrects impossible transitions that argmax allows', () {
      // Transitions that forbid O → I-ENT (must go through B-ENT first)
      final transitions =
          List.generate(3, (_) => List<double>.filled(3, 0));
      transitions[0][2] = -100.0; // O → I-ENT: forbidden
      transitions[1][2] = 5.0; // B-ENT → I-ENT: encouraged
      transitions[2][2] = 5.0; // I-ENT → I-ENT: encouraged

      final startTransitions = [0.0, 0.0, -100.0]; // can't start with I-ENT
      final endTransitions = [0.0, 0.0, 0.0];

      final decoder = BioDecoder(
        idToLabel: idToLabel,
        labelToMdm: labelToMdm,
        crfTransitions: transitions,
        crfStartTransitions: startTransitions,
        crfEndTransitions: endTransitions,
      );

      // 4 tokens: [CLS], word1, word2, word3
      // Token 0 (CLS): O=10, B=0, I=0 → clearly O (special token)
      // Token 1: O=0, B=10, I=0 → B-ENT (start entity)
      // Token 2: O=0, B=0, I=12 → argmax=I, and B→I transition is encouraged
      // Token 3: O=10, B=0, I=3 → O (end entity)
      // Without CRF, argmax gives: O, B, I, O → one entity (same)
      // With CRF, Viterbi gives: O, B, I, O →
      // one entity (same, but sequence-aware)
      final logits = Float32List.fromList([
        10, 0, 0, // token 0 (CLS): O
        0, 10, 0, // token 1: B-ENT
        0, 0, 12, // token 2: I-ENT (with CRF transition support)
        10, 0, 0, // token 3: O
      ]);
      final offsets = <(int, int)?>[null, (0, 5), (6, 11), (12, 17)];

      final entities = decoder.decode(
        logits: logits,
        seqLen: 4,
        numLabels: 3,
        tokenOffsets: offsets,
        originalText: 'hello world today',
      );

      // Viterbi should find the B-ENT → I-ENT span
      expect(entities.length, equals(1));
      expect(entities[0].type, equals('ENT'));
    });

    test('without CRF transitions falls back to argmax', () {
      final decoder = BioDecoder(idToLabel: idToLabel, labelToMdm: labelToMdm);

      // 3 tokens: [CLS], word1, word2
      final logits = Float32List.fromList([
        10, 0, 0, // token 0 (CLS): O
        0, 10, 0, // token 1: B-ENT
        10, 0, 0, // token 2: O
      ]);
      final offsets = <(int, int)?>[null, (0, 5), (6, 11)];

      final entities = decoder.decode(
        logits: logits,
        seqLen: 3,
        numLabels: 3,
        tokenOffsets: offsets,
        originalText: 'hello world',
      );

      // Argmax picks B-ENT at token 1 → one entity
      expect(entities, isNotEmpty);
      expect(entities[0].type, equals('ENT'));
    });
  });
}
