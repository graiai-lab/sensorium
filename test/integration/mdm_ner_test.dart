@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lens/lens.dart';
import 'package:sensorium/models/mdm_feedback.dart';
import 'package:sensorium/models/mdm_result.dart';

/// Integration tests for the MDM NER model.
///
/// Loads the real ONNX model via FFI and runs inference on fixture SOAP notes.
/// Requires:
/// - liblens_ort.so built and accessible
/// - libonnxruntime.so installed (/usr/local/lib/)
/// - MDM NER model files at lens/server/models/
void main() {
  const modelDir = '/home/grey/dev/graiai/lens/server/models';
  const modelPath = '$modelDir/model.onnx';
  const tokenizerPath = '$modelDir/tokenizer.json';
  const libPath = '/home/grey/dev/graiai/lens/dart/liblens_ort.so';

  final modelsAvailable =
      File(modelPath).existsSync() &&
      File(tokenizerPath).existsSync() &&
      File(libPath).existsSync();

  group(
    'MDM NER via lens/dart',
    skip: modelsAvailable ? null : 'Model files not found',
    () {
      late OrtBridge ort;
      late BpeTokenizer tokenizer;
      late BioDecoder decoder;
      late int sessionHandle;

      setUpAll(() {
        ort = OrtBridge(libPath: libPath)..init();
        sessionHandle = ort.createSession(modelPath, 2);
        tokenizer = BpeTokenizer.fromFile(tokenizerPath);
        decoder = BioDecoder.mdm(); // standard 21-label mapping
      });

      tearDownAll(() {
        ort
          ..releaseSession(sessionHandle)
          ..cleanup();
      });

      List<AnnotatedEntity> runMdmNer(String text) {
        // MDM model was exported at 4096 (onnx_metadata.json); match it. 512
        // is the conversation NER only — never use it on the MDM path.
        final encoded = tokenizer.encode(text, maxLength: 4096);
        final logits = ort.run(
          sessionHandle,
          encoded.inputIds,
          encoded.attentionMask,
          numLabels: 21,
        );
        return decoder.decode(
          logits: logits,
          seqLen: encoded.inputIds.length,
          numLabels: 21,
          tokenOffsets: encoded.offsets,
          originalText: text,
        );
      }

      List<MdmEntity> toMdmEntities(List<AnnotatedEntity> annotated) {
        return annotated
            .map(
              (ae) => MdmEntity(
                text: ae.text,
                type: MdmEntity.typeFromBioLabel('B-${ae.type}_${ae.subtype}'),
                startOffset: ae.startChar,
                endOffset: ae.endChar,
              ),
            )
            .toList();
      }

      test('extracts MDM entities from a SOAP note', () {
        const soapNote = '''
SUBJECTIVE:
Patient reports feeling less stressed today. Reports no further seizures since admission. States she slept poorly last night due to discomfort from the neck collar. Appetite is fair.

OBJECTIVE:
Vitals: BP 128/82, HR 72, RR 18, Temp 98.6F.
Exam: Neurological exam unchanged from yesterday. Mild discomfort noted around neck secondary to cervical collar.
Labs: None new.
Meds: Carbatrol 200mg BID, Lisinopril 20mg daily.

ASSESSMENT:
1. Worsening Seizures - Seizure activity has ceased since admission. Further monitoring needed.
2. Obstructive Sleep Apnea - Polysomnogram pending.
3. Hypertension - Stable on current medication.

PLAN:
1. Continue EMU monitoring per protocol. Continue Carbatrol 200mg BID. Assess for any seizure activity.
2. Polysomnogram scheduled for tomorrow morning. Initiate CPAP titration if indicated.
3. Continue to manage hypertension and dyslipidemia with current medications.
Disposition: Continue inpatient stay for at least 24 hours.''';

        final annotated = runMdmNer(soapNote);

        expect(annotated, isNotEmpty, reason: 'Should extract MDM entities');

        // Check entity types are valid MDM categories
        final categories = annotated.map((e) => e.type).toSet();
        // Should find at least PROBLEM entities in this note
        expect(
          categories,
          contains('PROBLEM'),
          reason:
              'Should find PROBLEM entities in a note with seizures, '
              'sleep apnea, and hypertension',
        );

        for (final e in annotated) {
          // ignore: avoid_print, integration test output for manual inspection, integration test output for manual inspection
          print('  [${e.type}:${e.subtype}] "${e.text}"');
        }
      });

      test('produces valid MdmResult from annotated note', () {
        const soapNote = '''
ASSESSMENT:
1. Pneumonia requiring IV antibiotics and hospitalization.
2. Acute kidney injury - creatinine trending up.

PLAN:
1. Continue vancomycin. Obtain blood cultures. Monitor respiratory status.
2. IV fluids. Repeat BMP in AM. Nephrology consult if no improvement.''';

        final annotated = runMdmNer(soapNote);
        final mdmEntities = toMdmEntities(annotated);
        final result = MdmResult.fromEntities(mdmEntities);

        // Should compute a billing level
        expect(result.overallLevel, isNotNull);
        expect(
          result.overallLevel.index,
          greaterThanOrEqualTo(0),
          reason: 'Should produce a valid MDM level',
        );

        final problemCount = result.entities
            .where((e) => e.category == 'PROBLEM')
            .length;
        final dataCount = result.entities
            .where((e) => e.category == 'DATA')
            .length;
        final riskCount = result.entities
            .where((e) => e.category == 'RISK')
            .length;
        // ignore: avoid_print, integration test output for manual inspection
        print(
          '  Problem: ${result.problemLevel.name} '
          '($problemCount entities)',
        );
        // ignore: avoid_print, integration test output for manual inspection
        print(
          '  Data: ${result.dataLevel.name} '
          '($dataCount entities)',
        );
        // ignore: avoid_print, integration test output for manual inspection
        print(
          '  Risk: ${result.riskLevel.name} '
          '($riskCount entities)',
        );
        // ignore: avoid_print, integration test output for manual inspection
        print('  Overall: ${result.levelName}');
      });

      test('a real MDM run produces actionable billing feedback', () {
        // The last live assertion from full_pipeline_test.dart, which was
        // deleted on 2026-10-06 because the rest of it modelled the
        // conversation-NER pipeline rejected on 2026-03-26.
        // mdm_feedback_test.dart covers MdmFeedback.fromResult on
        // hand-built results; this is the only place it is fed a result
        // computed from the real model's output.
        const soapNote = '''
ASSESSMENT:
1. Pneumonia requiring IV antibiotics and hospitalization.
2. Acute kidney injury - creatinine trending up.

PLAN:
1. Continue vancomycin. Obtain blood cultures. Monitor respiratory status.
2. IV fluids. Repeat BMP in AM. Nephrology consult if no improvement.''';

        final result = MdmResult.fromEntities(
          toMdmEntities(runMdmNer(soapNote)),
        );
        final feedback = MdmFeedback.fromResult(result);

        expect(feedback.overallLevel, isNotEmpty);
        expect(feedback.problemSummary, contains('entities'));
        expect(feedback.dataSummary, contains('entities'));
        expect(feedback.riskSummary, contains('entities'));
        // ignore: avoid_print, integration test output for manual inspection
        print(
          '  feedback: ${feedback.overallLevel}, '
          'weakest ${feedback.weakestCategories}',
        );
      });

      test('returns empty entities for empty text', () {
        final annotated = runMdmNer('');
        expect(annotated, isEmpty);
      });

      test('entity offsets are valid', () {
        const note =
            'Patient has diabetes mellitus type 2, '
            'well controlled on metformin.';
        final annotated = runMdmNer(note);

        for (final e in annotated) {
          expect(e.startChar, greaterThanOrEqualTo(0));
          expect(e.endChar, lessThanOrEqualTo(note.length));
          expect(e.startChar, lessThan(e.endChar));
        }
      });

      test('entity types are valid MDM categories', () {
        const note = '''
ASSESSMENT:
1. CHF exacerbation - volume overloaded.
2. Atrial fibrillation - rate controlled.

PLAN:
1. IV furosemide 40mg BID. Daily weights. Strict I&Os.
2. Continue metoprolol. INR check in AM.''';

        final annotated = runMdmNer(note);

        const validTypes = {'PROBLEM', 'DATA', 'RISK'};
        for (final e in annotated) {
          expect(
            validTypes,
            contains(e.type),
            reason:
                'Entity "${e.text}" has type "${e.type}" '
                'which is not a valid MDM category',
          );
        }
      });

      test('entity subtypes match model label scheme', () {
        const note =
            'Chest pain, rule out ACS. '
            'Troponins ordered. Admit to telemetry.';
        final annotated = runMdmNer(note);

        const validSubtypes = {
          'MINIMAL', 'LOW', 'MODERATE', 'HIGH', // PROBLEM
          'CAT1', 'CAT2', 'CAT3', // DATA
        };

        for (final e in annotated) {
          expect(
            validSubtypes,
            contains(e.subtype),
            reason:
                'Entity "${e.text}" has subtype "${e.subtype}" '
                'which is not in the model label scheme',
          );
        }
      });
    },
  );
}
