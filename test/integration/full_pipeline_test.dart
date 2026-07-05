@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lens/lens.dart';
import 'package:sensorium/models/clinical_entity.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/mdm_feedback.dart';
import 'package:sensorium/models/mdm_result.dart';

/// Full pipeline integration tests.
///
/// Tests the complete flow: transcript → conversation NER → entity formatting
/// → prompt construction → (Gemma generation) → MDM NER → billing feedback.
///
/// Gemma generation is tested separately (requires model on device).
/// These tests verify every other stage produces valid output for the next.
void main() {
  // ── Model paths ──
  const convModelDir = '/home/grey/dev/graiai/lens/ner_v2_model';
  const convModelPath = '$convModelDir/model.onnx';
  const convTokenizerPath = '$convModelDir/tokenizer.json';
  const convLabelsPath = '$convModelDir/id2label.json';

  const mdmModelDir = '/home/grey/dev/graiai/lens/server/models';
  const mdmModelPath = '$mdmModelDir/model.onnx';
  const mdmTokenizerPath = '$mdmModelDir/tokenizer.json';

  const libPath = '/home/grey/dev/graiai/lens/dart/liblens_ort.so';

  final modelsAvailable =
      File(convModelPath).existsSync() &&
      File(mdmModelPath).existsSync() &&
      File(libPath).existsSync();

  // ── Fixture data ──

  /// Day 2 rounding conversation (seizure patient, no new seizures)
  const day2Transcript = '''
DOCTOR: Good morning, Ms. Davison. How are you feeling today?

PATIENT: Oh, hello, Doctor. I'm doing alright, I think. A bit tired.

DOCTOR: Tired? Can you tell me more about that? Did you sleep okay last night?

PATIENT: Not really. That neck brace is really bothering me. It's stiff and uncomfortable, and I kept tossing and turning.

DOCTOR: I'm sorry to hear that. We can certainly look into adjusting that for you. Any other discomforts or pain?

PATIENT: No, not really. Just that.

DOCTOR: And have you had any more of those episodes, since we admitted you? Any seizures?

PATIENT: No, thank goodness. It's been quiet. Since I got here, nothing.

DOCTOR: That's good news. Your appetite? Eating okay?

PATIENT: It's alright. I had some breakfast. It was fine.

DOCTOR: Good. We've been reviewing your EEG data, and so far, we haven't seen any concerning seizure activity.

DOCTOR: Your sleep study is scheduled for tomorrow morning, so we'll see how that goes. We're looking into the possibility of sleep apnea.

DOCTOR: For now, just continue to rest as comfortably as you can, and we'll keep an eye on you.''';

  /// Day 3 rounding conversation (breakthrough seizures, medication change)
  const day3Transcript = '''
DOCTOR: Good morning! How are you feeling today?

PATIENT: I'm okay, I guess. Just really tired.

DOCTOR: I heard from the nurses that you had a rough night. You had a couple of seizures overnight.

PATIENT: I did? I don't really remember them. I just know I woke up feeling exhausted and kind of anxious about it all.

DOCTOR: The nurses documented two seizures, about fifteen minutes apart. They started with some focal activity and then spread a bit.

PATIENT: No pain. Just tired. And I've been feeling sleepy during the day too.

DOCTOR: We're still planning to get that sleep study done to check for sleep apnea. But right now, I'm more concerned about these seizures you had last night. The EEG is showing some activity that confirms you're having these complex partial seizures.

DOCTOR: I think we need to increase your medication back up. I'd like to go up to 300 milligrams twice a day instead of the 200 you're on now.

PATIENT: Will that help stop them?

DOCTOR: That's the goal. We'll keep monitoring you here in the EMU to see how you respond to the higher dose.''';

  /// Day 2 SOAP note (used as "previous note" for Day 3)
  const day2SoapNote = '''
SUBJECTIVE:
Patient reports feeling less stressed today. Reports no further seizures since admission. States she slept poorly last night due to discomfort from the neck collar. Appetite is fair. Bowel and bladder function normal.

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
1. Continue EMU monitoring per protocol. Continue Carbatrol 200mg BID.
2. Polysomnogram scheduled for tomorrow morning. Initiate CPAP titration if indicated.
3. Continue to manage hypertension with current medications.
Disposition: Continue inpatient stay.''';

  // ── Known assertions for validation ──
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

  group(
    'Full pipeline (NER → entities → prompt → MDM)',
    skip: modelsAvailable ? null : 'Model files not found',
    () {
      // Conversation NER
      late OrtBridge convOrt;
      late BpeTokenizer convTokenizer;
      late BioDecoder convDecoder;
      late int convSession;

      // MDM NER
      late OrtBridge mdmOrt;
      late BpeTokenizer mdmTokenizer;
      late BioDecoder mdmDecoder;
      late int mdmSession;

      setUpAll(() {
        // Load conversation NER
        convOrt = OrtBridge(libPath: libPath)..init();
        convSession = convOrt.createSession(convModelPath, 2);
        convTokenizer = BpeTokenizer.fromFile(convTokenizerPath);

        final labelsJson =
            jsonDecode(File(convLabelsPath).readAsStringSync())
                as Map<String, dynamic>;
        final idToLabel = labelsJson.map(
          (k, v) => MapEntry(int.parse(k), v as String),
        );
        final labelToDisplay = <String, (String, String)>{};
        for (final label in idToLabel.values) {
          if (label == 'O' ||
              label.startsWith('I-') ||
              !label.startsWith('B-')) {
            continue;
          }
          final bioType = label.substring(2);
          final parsed = splitTypeAssertion(bioType);
          if (parsed != null) labelToDisplay[bioType] = parsed;
        }
        convDecoder = BioDecoder(
          idToLabel: idToLabel,
          labelToMdm: labelToDisplay,
        );

        // Load MDM NER (separate ORT instance to avoid session conflicts)
        mdmOrt = OrtBridge(libPath: libPath)..init();
        mdmSession = mdmOrt.createSession(mdmModelPath, 2);
        mdmTokenizer = BpeTokenizer.fromFile(mdmTokenizerPath);
        mdmDecoder = BioDecoder.mdm();
      });

      tearDownAll(() {
        convOrt
          ..releaseSession(convSession)
          ..cleanup();
        mdmOrt
          ..releaseSession(mdmSession)
          ..cleanup();
      });

      List<ClinicalEntity> runConversationNer(String text) {
        final encoded = convTokenizer.encode(text, maxLength: 512);
        final logits = convOrt.run(
          convSession,
          encoded.inputIds,
          encoded.attentionMask,
          numLabels: 152,
        );
        final annotated = convDecoder.decode(
          logits: logits,
          seqLen: encoded.inputIds.length,
          numLabels: 152,
          tokenOffsets: encoded.offsets,
          originalText: text,
        );
        // Convert to ClinicalEntity
        return annotated.map((ae) {
          return ClinicalEntity(
            text: ae.text,
            type: ClinicalEntity.typeFromLabel(ae.type),
            assertion: ae.subtype,
            startOffset: ae.startChar,
            endOffset: ae.endChar,
          );
        }).toList();
      }

      MdmResult runMdmNer(String noteText) {
        // MDM model was exported at 4096 (onnx_metadata.json); match it. 512
        // is the conversation NER only — never use it on the MDM path.
        final encoded = mdmTokenizer.encode(noteText, maxLength: 4096);
        final logits = mdmOrt.run(
          mdmSession,
          encoded.inputIds,
          encoded.attentionMask,
          numLabels: 21,
        );
        final annotated = mdmDecoder.decode(
          logits: logits,
          seqLen: encoded.inputIds.length,
          numLabels: 21,
          tokenOffsets: encoded.offsets,
          originalText: noteText,
        );
        final mdmEntities = annotated
            .map(
              (ae) => MdmEntity(
                text: ae.text,
                type: MdmEntity.typeFromBioLabel('B-${ae.type}_${ae.subtype}'),
                startOffset: ae.startChar,
                endOffset: ae.endChar,
              ),
            )
            .toList();
        return MdmResult.fromEntities(mdmEntities);
      }

      test('Stage 1→2: conversation NER produces '
          'entities that format into SOAP buckets', () {
        // Stage 1: NER
        final entities = runConversationNer(day3Transcript);
        expect(
          entities,
          isNotEmpty,
          reason: 'Conversation NER should extract entities from transcript',
        );

        // Stage 2: Format into encounter
        final encounter = Encounter(mode: EncounterMode.conversation)
          ..entities = entities;
        final formatted = encounter.formattedEntities;

        expect(
          formatted,
          isNot(equals('No entities extracted.')),
          reason: 'Formatted entities should not be empty',
        );
        // Should have at least one section
        expect(
          formatted.contains('Patient Reports:') ||
              formatted.contains('Clinical Data:') ||
              formatted.contains('Conditions:') ||
              formatted.contains('Plans/Actions:'),
          isTrue,
          reason: 'Should produce at least one SOAP section',
        );

        // ignore: avoid_print, integration test output for manual inspection
        print('--- Stage 1→2: ${entities.length} entities → formatted ---');
        // ignore: avoid_print, integration test output for manual inspection
        print(formatted);
      });

      test('Stage 4→5: MDM NER on a SOAP note produces billing level', () {
        // Stage 4: MDM NER on the Day 2 note
        final result = runMdmNer(day2SoapNote);

        // Should find entities in all three categories
        expect(
          result.entities,
          isNotEmpty,
          reason: 'MDM NER should find entities in a SOAP note',
        );

        final categories = result.entities.map((e) => e.category).toSet();
        expect(
          categories,
          contains('PROBLEM'),
          reason: 'Should find PROBLEM entities (seizures, sleep apnea, HTN)',
        );

        // Stage 5: Billing level should be computed
        expect(result.overallLevel, isNotNull);

        // ignore: avoid_print, integration test output for manual inspection
        print('--- Stage 4→5: ${result.entities.length} MDM entities ---');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Problem: ${result.problemLevel.name}');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Data: ${result.dataLevel.name}');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Risk: ${result.riskLevel.name}');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Overall: ${result.levelName}');
      });

      test('Stage 5→6: MDM result produces actionable feedback', () {
        final result = runMdmNer(day2SoapNote);
        final feedback = MdmFeedback.fromResult(result);

        expect(feedback.overallLevel, isNotEmpty);
        expect(feedback.problemSummary, contains('entities'));
        expect(feedback.dataSummary, contains('entities'));
        expect(feedback.riskSummary, contains('entities'));

        // ignore: avoid_print, integration test output for manual inspection
        print('--- Stage 5→6: feedback ---');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Overall: ${feedback.overallLevel}');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Weak: ${feedback.weakestCategories}');
        for (final s in feedback.suggestions) {
          // ignore: avoid_print, integration test output for manual inspection
          print('  Suggestion: $s');
        }
      });

      test('Multi-day: Day 2 and Day 3 produce different NER results', () {
        final day2Entities = runConversationNer(day2Transcript);
        final day3Entities = runConversationNer(day3Transcript);

        // Both should produce entities
        expect(day2Entities, isNotEmpty);
        expect(day3Entities, isNotEmpty);

        // Day 3 transcript mentions seizures and medication change,
        // Day 2 does not — entity sets should differ
        final day2Texts = day2Entities.map((e) => e.text).toSet();
        final day3Texts = day3Entities.map((e) => e.text).toSet();
        expect(
          day2Texts,
          isNot(equals(day3Texts)),
          reason: 'Different days should produce different entities',
        );

        // ignore: avoid_print, integration test output for manual inspection
        print('--- Multi-day comparison ---');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Day 2: ${day2Entities.length} entities');
        // ignore: avoid_print, integration test output for manual inspection
        print('  Day 3: ${day3Entities.length} entities');
      });
    },
  );

  // ── Gemma generation tests (skip when model not available) ──
  // These will be run on-device when the model is downloaded.

  group(
    'Full pipeline with Gemma',
    skip: 'Requires Gemma model on device — run on phone/tablet',
    () {
      // TODO(grey): When running on device:
      // 1. Initialize FlutterGemma with the downloaded model
      // 2. Feed formatted entities + previous note to LlmService.generate()
      // 3. Verify output contains SUBJECTIVE, OBJECTIVE, ASSESSMENT, PLAN
      // 4. Run MDM NER on the generated note
      // 5. Verify billing level is computed
      // 6. Test multi-day carry-forward: Day 2 note → Day 3 generation

      test('generates SOAP note from entities and previous note', () {
        // Will be implemented when running on device
      });

      test('generated note passes MDM NER with valid billing level', () {
        // Will be implemented when running on device
      });

      test('multi-day: Day 3 note carries forward Day 2 problems', () {
        // Will be implemented when running on device
      });
    },
  );
}
