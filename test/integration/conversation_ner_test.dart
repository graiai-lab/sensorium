@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lens/lens.dart';

/// Integration tests for the conversation NER model.
///
/// These load the real ONNX model via FFI and run inference on fixture text.
/// Requires:
/// - liblens_ort.so built and accessible
/// - libonnxruntime.so installed (/usr/local/lib/)
/// - Conversation NER model files at lens/ner_v2_model/
void main() {
  const modelDir = '/home/grey/dev/graiai/lens/ner_v2_model';
  const modelPath = '$modelDir/model.onnx';
  const tokenizerPath = '$modelDir/tokenizer.json';
  const labelsPath = '$modelDir/id2label.json';
  const libPath = '/home/grey/dev/graiai/lens/dart/liblens_ort.so';

  // Skip if model files don't exist (e.g., CI without models)
  final modelsAvailable =
      File(modelPath).existsSync() &&
      File(tokenizerPath).existsSync() &&
      File(libPath).existsSync();

  group(
    'Conversation NER via lens/dart',
    skip: modelsAvailable ? null : 'Model files not found',
    () {
      late OrtBridge ort;
      late BpeTokenizer tokenizer;
      late BioDecoder decoder;
      late int sessionHandle;

      // Load label mapping for conversation NER (152 labels)
      late Map<int, String> idToLabel;
      late Map<String, (String, String)> labelToDisplay;

      // Known assertions — multi-word first
      const knownAssertions = [
        'ruled_out',
        'present',
        'absent',
        'possible',
        'historical',
        'hypothetical',
        'family',
        'working',
      ];

      (String, String)? splitTypeAssertion(String bioType) {
        for (final assertion in knownAssertions) {
          if (bioType.endsWith('_$assertion')) {
            final type = bioType.substring(
              0,
              bioType.length - assertion.length - 1,
            );
            if (type.isNotEmpty) return (type, assertion);
          }
        }
        return null;
      }

      setUpAll(() {
        // Load labels
        final labelsJson =
            jsonDecode(File(labelsPath).readAsStringSync())
                as Map<String, dynamic>;
        idToLabel = labelsJson.map(
          (k, v) => MapEntry(int.parse(k), v as String),
        );

        // Build display mapping: "SYMPTOM_present" → ("SYMPTOM", "present")
        labelToDisplay = {};
        for (final label in idToLabel.values) {
          if (label == 'O' || label.startsWith('I-')) continue;
          if (!label.startsWith('B-')) continue;
          final bioType = label.substring(2);
          final parsed = splitTypeAssertion(bioType);
          if (parsed != null) {
            labelToDisplay[bioType] = parsed;
          }
        }

        // Initialize ORT
        ort = OrtBridge(libPath: libPath)..init();

        // Create session
        sessionHandle = ort.createSession(modelPath, 2);

        // Load tokenizer
        tokenizer = BpeTokenizer.fromFile(tokenizerPath);

        // Create decoder
        decoder = BioDecoder(idToLabel: idToLabel, labelToMdm: labelToDisplay);
      });

      tearDownAll(() {
        ort
          ..releaseSession(sessionHandle)
          ..cleanup();
      });

      List<AnnotatedEntity> runNer(String text) {
        final encoded = tokenizer.encode(text, maxLength: 512);
        final logits = ort.run(
          sessionHandle,
          encoded.inputIds,
          encoded.attentionMask,
          numLabels: 152,
        );
        return decoder.decode(
          logits: logits,
          seqLen: encoded.inputIds.length,
          numLabels: 152,
          tokenOffsets: encoded.offsets,
          originalText: text,
        );
      }

      test('extracts entities from a clinical transcript', () {
        const transcript = '''
DOCTOR: Good morning! How are you feeling today?

PATIENT: I'm okay, I guess. Just really tired.

DOCTOR: I heard you had a couple of seizures overnight.

PATIENT: I did? I don't really remember them. I just know I woke up feeling exhausted and kind of anxious about it all.

DOCTOR: How are you feeling right now, aside from the fatigue? Any pain anywhere?

PATIENT: No, no pain. Just tired. And I've been feeling sleepy during the day too.

DOCTOR: We're still planning to get that sleep study done to check for sleep apnea. But right now, I'm more concerned about these seizures you had last night. The EEG is showing some activity that confirms you're having these complex partial seizures.

DOCTOR: I think we need to increase your medication back up. I'd like to go up to 300 milligrams twice a day instead of the 200 you're on now.''';

        final entities = runNer(transcript);

        // Should extract at least some entities
        expect(entities, isNotEmpty);

        // Get the entity types found
        final types = entities.map((e) => e.type).toSet();

        // Should find symptoms (tired, exhausted, anxious, etc.)
        expect(
          types,
          contains('SYMPTOM'),
          reason: 'Should extract symptom entities',
        );

        // Print for inspection
        for (final e in entities) {
          // ignore: avoid_print, integration test output for manual inspection
          print('  [${e.type}:${e.subtype}] "${e.text}"');
        }
      });

      test('returns empty list for empty text', () {
        final entities = runNer('');
        expect(entities, isEmpty);
      });

      test('extracts entities with correct offset spans', () {
        const text = 'The patient reports chest pain and shortness of breath.';
        final entities = runNer(text);

        for (final e in entities) {
          // Verify offsets point to the correct text
          expect(e.startChar, greaterThanOrEqualTo(0));
          expect(e.endChar, lessThanOrEqualTo(text.length));
          expect(e.startChar, lessThan(e.endChar));

          // The text should match the span from the original
          final span = text.substring(e.startChar, e.endChar).trim();
          expect(span, isNotEmpty);
        }
      });

      test('entity assertions are valid values', () {
        const transcript =
            'Patient denies chest pain. She reports fatigue and nausea. '
            'History of diabetes. Mother had hypertension.';

        final entities = runNer(transcript);

        const validAssertions = {
          'present',
          'absent',
          'possible',
          'historical',
          'hypothetical',
          'family',
          'ruled_out',
          'working',
        };

        for (final e in entities) {
          expect(
            validAssertions,
            contains(e.subtype),
            reason: 'Entity "${e.text}" has invalid assertion "${e.subtype}"',
          );
        }
      });

      test('entity types are valid conversation NER types', () {
        const transcript =
            'Started amoxicillin 500mg. Ordered CBC. Sleep apnea suspected. '
            'Plan to schedule polysomnography.';

        final entities = runNer(transcript);

        const validTypes = {
          'SYMPTOM',
          'MEDICATION',
          'CONDITION',
          'FINDING',
          'ALLERGY',
          'FAMILY_HISTORY',
          'PROCEDURE',
          'TEST',
          'PLAN_ITEM',
          'SOCIAL_HISTORY',
        };

        for (final e in entities) {
          expect(
            validTypes,
            contains(e.type),
            reason: 'Entity "${e.text}" has invalid type "${e.type}"',
          );
        }
      });
    },
  );
}
