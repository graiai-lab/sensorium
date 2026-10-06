@Tags(['integration'])
library;

import 'dart:io';

import 'package:lens/lens.dart';
import 'package:test/test.dart';

/// End-to-end MDM NER integration test against the REAL ONNX model via
/// liblens_ort.so — the exact on-device inference path.
///
/// Regression for the tokenizer pre-tokenizer bug: a buggy ByteLevel regex
/// dropped newlines, shifting the token stream and collapsing MDM PROBLEM
/// entities to zero on markdown notes. With the fix, this note must yield
/// the same PROBLEM entities the model emits off-device (Hyperlipidemia,
/// Depression, Elevated Blood Pressure).
///
/// Run with:  flutter test --tags integration test/mdm_integration_test.dart
const _root = '/home/grey/dev/graiai/lens';
const _modelPath = '$_root/server/models/mdm-ner.onnx';
const _tokenizerPath = '$_root/server/models/tokenizer.json';
const _ortLibPath = '/usr/local/lib/libonnxruntime.so';

/// The exact note generated on-device for the 2026-06-09 demo encounter.
const _note = '''
## Chief Complaint (CC)
Follow-up for morning headaches, elevated blood pressure, and review of laboratory results.

## History of Present Illness (HPI)
The patient reports experiencing morning headaches a couple of times a week, but denies chest pain, dizziness, blurry vision, or shortness of breath with the headaches. He notes feeling run down some days. The patient's blood pressure was measured at 152/94 today, which is higher than desired. He admits to not taking Lisinopril every day, typically taking it four or five days a week, often forgetting it on weekends.

## Review of Systems (ROS)
Headaches: Reports morning headaches a couple of times a week.
Neurological: Denies dizziness or blurry vision.
Constitutional: Reports feeling run down some days.

## Past Medical History (PMH)
Not documented

## Medications
Lisinopril 20 mg once daily (patient reports inconsistent adherence); Hydrochlorothiazide 25 mg once daily; Rosuvastatin 10 mg at night; Levothyroxine 75 micrograms; Escitalopram 10 mg.

## Assessment
1. Elevated Blood Pressure: BP 152/94 today. Patient reports inconsistent adherence to Lisinopril.
2. Hyperlipidemia: LDL 142 mg/dL, which is still too high despite current Rosuvastatin therapy.
3. Thyroid Function: TSH 3.2, which is within the target range for current Levothyroxine dose.
4. Depression: Patient reports mood is "a lot better" on Escitalopram.

## Plan
1. Blood Pressure: Patient instructed to take Lisinopril every single day and set a phone reminder. Recheck BP in six weeks.
2. Hyperlipidemia: Rosuvastatin increased to 20 mg at night. Recheck lipid panel in six weeks.
3. Thyroid: Continue Levothyroxine 75 micrograms.
4. Depression: Continue Escitalopram 10 mg.
5. Follow-up: If BP remains elevated in six weeks despite adherence, a third agent will be added. Follow up in six weeks.''';

void main() {
  test(
    'MDM NER recovers PROBLEM entities on a markdown note (real ONNX)',
    () async {
      if (!File(_modelPath).existsSync()) {
        fail('model not found at $_modelPath');
      }
      final extractor = await LensEntityExtractor.create(
        modelPath: _modelPath,
        tokenizerPath: _tokenizerPath,
        ortLibPath: _ortLibPath,
      );
      addTearDown(extractor.dispose);

      final entities = extractor.extract(_note);
      final problems = entities.where((e) => e.type == 'PROBLEM').toList();

      // ignore: avoid_print, integration diagnostic
      print(
        'entities by type: '
        'PROBLEM=${entities.where((e) => e.type == 'PROBLEM').length} '
        'DATA=${entities.where((e) => e.type == 'DATA').length} '
        'RISK=${entities.where((e) => e.type == 'RISK').length}',
      );
      for (final p in problems) {
        // ignore: avoid_print, integration diagnostic
        print('  PROBLEM:${p.subtype} "${p.text}"');
      }

      expect(
        problems.length,
        greaterThanOrEqualTo(3),
        reason:
            'Hyperlipidemia, Depression, and Elevated Blood Pressure '
            'must be detected; 0 indicates the newline-dropping tokenizer bug',
      );
      final joined = problems.map((p) => p.text.toLowerCase()).join(' ');
      expect(joined, contains('hyperlipidemia'));
      expect(joined, contains('depression'));
    },
  );
}
