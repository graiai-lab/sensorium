import 'dart:typed_data';

import 'package:lens/src/bio_decoder.dart';
import 'package:test/test.dart';

void main() {
  late BioDecoder decoder;

  setUp(() {
    decoder = BioDecoder.mdm();
  });

  test('decodes simple entity', () {
    // Simulate logits for 5 tokens: [CLS] pneumonia is severe
    // [SEP]. We want "pneumonia" (token 1) to be
    // B-PROBLEM_HIGH (label 7).
    const seqLen = 5;
    const numLabels = 21;
    final logits = Float32List(seqLen * numLabels);

    // Set high scores: token 0=O, token 1=B-PROBLEM_HIGH,
    // token 2=O, token 3=O, token 4=O
    for (var t = 0; t < seqLen; t++) {
      logits[t * numLabels + 0] = 2.0; // O gets high score
    }
    // Override token 1 to be B-PROBLEM_HIGH (label 7)
    logits[1 * numLabels + 0] = -1.0; // Lower O score
    logits[1 * numLabels + 7] = 3.0; // High B-PROBLEM_HIGH

    const text = '[CLS]pneumonia is severe[SEP]';
    final offsets = <(int, int)?>[
      null, // [CLS]
      (5, 14), // pneumonia
      (15, 17), // is
      (18, 24), // severe
      null, // [SEP]
    ];

    final entities = decoder.decode(
      logits: logits,
      seqLen: seqLen,
      numLabels: numLabels,
      tokenOffsets: offsets,
      originalText: text,
    );

    expect(entities, hasLength(1));
    expect(entities[0].text, 'pneumonia');
    expect(entities[0].type, 'PROBLEM');
    expect(entities[0].subtype, 'HIGH');
  });

  test('merges multi-token entity', () {
    const seqLen = 6;
    const numLabels = 21;
    final logits = Float32List(seqLen * numLabels);

    // All tokens default to O
    for (var t = 0; t < seqLen; t++) {
      logits[t * numLabels + 0] = 2.0;
    }

    // Tokens 1-2: "diabetes mellitus" =
    //   B-PROBLEM_MODERATE + I-PROBLEM_MODERATE
    logits[1 * numLabels + 0] = -1.0;
    logits[1 * numLabels + 5] = 3.0; // B-PROBLEM_MODERATE
    logits[2 * numLabels + 0] = -1.0;
    logits[2 * numLabels + 6] = 3.0; // I-PROBLEM_MODERATE

    const text = 'Has diabetes mellitus type 2';
    final offsets = <(int, int)?>[
      null, // [CLS]
      (4, 12), // diabetes
      (13, 21), // mellitus
      (22, 26), // type
      (27, 28), // 2
      null, // [SEP]
    ];

    final entities = decoder.decode(
      logits: logits,
      seqLen: seqLen,
      numLabels: numLabels,
      tokenOffsets: offsets,
      originalText: text,
    );

    expect(entities, hasLength(1));
    expect(entities[0].text, 'diabetes mellitus');
    expect(entities[0].type, 'PROBLEM');
    expect(entities[0].subtype, 'MODERATE');
    expect(entities[0].startChar, 4);
    expect(entities[0].endChar, 21);
  });

  test('fixes orphan I- tags', () {
    const seqLen = 4;
    const numLabels = 21;
    final logits = Float32List(seqLen * numLabels);

    for (var t = 0; t < seqLen; t++) {
      logits[t * numLabels + 0] = 2.0;
    }

    // Token 1: I-RISK_HIGH (orphan, should become B-RISK_HIGH)
    logits[1 * numLabels + 0] = -1.0;
    logits[1 * numLabels + 16] = 3.0; // I-RISK_HIGH

    const text = 'needs intubation now';
    final offsets = <(int, int)?>[
      null,
      (6, 16), // intubation
      (17, 20), // now
      null,
    ];

    final entities = decoder.decode(
      logits: logits,
      seqLen: seqLen,
      numLabels: numLabels,
      tokenOffsets: offsets,
      originalText: text,
    );

    expect(entities, hasLength(1));
    expect(entities[0].type, 'RISK');
    expect(entities[0].subtype, 'HIGH');
  });
}
