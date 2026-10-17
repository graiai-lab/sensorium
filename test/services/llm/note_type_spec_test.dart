import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/note_type_spec.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(NoteTypeSpec.debugClearCache);

  test('the two measured note types load from the bundle', () async {
    for (final type in [NoteType.outpatientFollowup, NoteType.admissionHp]) {
      final spec = await NoteTypeSpec.load(type);
      expect(spec.noteType, type.name);
      expect(spec.turns, hasLength(8));
      expect(spec.grouped, contains('Histories'));
      expect(spec.notMentioned, '[NOT MENTIONED]');
      for (final t in spec.turns) {
        expect(t.instruction, isNotEmpty, reason: t.section);
      }
    }
  });

  test('the admission turns are named for an admission', () async {
    final spec = await NoteTypeSpec.load(NoteType.admissionHp);
    expect(spec.turns.first.section, 'History of Present Illness');
    expect(spec.turns.first.instruction, contains('Do not open with an age'));
    expect(spec.turns.last.section, 'Reason for Admission');
  });

  test(
    'the HPI ask is scoped for the three types it was measured on',
    () async {
      // Adopted 2026-10-16 from the *_hpiscope arms: the HPI had carried
      // today's exam, results, plan and code status. Consult has its own HPI
      // ask and no data; follow-up and inpatient SOAP have no HPI turn.
      const scoped = 'Write only the story of the illness up to this visit';
      const measured = {
        NoteType.admissionHp,
        NoteType.erInitial,
        NoteType.outpatientInitial,
      };
      for (final type in NoteType.values) {
        final hpi = (await NoteTypeSpec.load(
          type,
        )).turns.where((t) => t.section == 'History of Present Illness');
        if (measured.contains(type)) {
          expect(hpi.single.instruction, contains(scoped), reason: type.name);
        } else {
          for (final t in hpi) {
            expect(t.instruction, isNot(contains(scoped)), reason: type.name);
          }
        }
      }
    },
  );

  test('a note type with no file is reported, not guessed at', () async {
    // consultSpecialty was the example until 2026-10-06, when it gained a
    // turn file and every note type moved to multipass. All six real types
    // have a file now, so the example has to be a name that is not one.
    expect(
      () => NoteTypeSpec.loadId('noSuchNoteType'),
      throwsA(isA<StateError>()),
    );
    expect(await NoteTypeSpec.exists(NoteType.consultSpecialty), isTrue);
    expect(await NoteTypeSpec.exists(NoteType.outpatientFollowup), isTrue);
  });

  test('an arm file is loadable although it is not a NoteType', () async {
    // admissionHp_examstrict is the admission H&P with the exam ask
    // reworded. It has no enum member, so only loadId can reach it; if it
    // cannot be loaded, the phone cannot run an arm the Linux harness ran.
    final arm = await NoteTypeSpec.loadId('admissionHp_examstrict');
    final base = await NoteTypeSpec.load(NoteType.admissionHp);
    expect(arm.turns.length, base.turns.length);
    final armExam = arm.turns.firstWhere((t) => t.section == 'Physical Exam');
    final baseExam = base.turns.firstWhere((t) => t.section == 'Physical Exam');
    expect(armExam.instruction, isNot(baseExam.instruction));
  });
}
