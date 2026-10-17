import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';

void main() {
  // What is left here is the prompts that are still REACHED. The six
  // per-type whole-note prompts, chunkNote, mergeChunks and
  // formatPartialNotesBlock went on 2026-10-06 with the single-call and
  // map-reduce paths, when every note type moved to multipass, and 12 test
  // groups went with them (723 lines to 195). Their subject matter did not
  // vanish: the section spine, the A&P structure and the grounding rules now
  // live in the per-turn asks in assets/note_types/*.json, which the
  // note-type parity test holds byte-identical to thalamus.

  group('ClinicalPrompts.mergeWithPrior', () {
    test('OUTPUT RULES ban placeholder fills in merged note', () {
      final prompt = ClinicalPrompts.mergeWithPrior(
        todayNote: 't',
        priorNotes: ['p'],
      );
      expect(prompt, contains('<output_rules>'));
    });

    test('labels prior notes with recency and includes all content', () {
      final prompt = ClinicalPrompts.mergeWithPrior(
        todayNote: '## Subjective\nToday.',
        priorNotes: ['## Plan\nYesterday.', '## Plan\nDay before.'],
      );

      expect(prompt, contains('Today.'));
      expect(prompt, contains('Yesterday.'));
      expect(prompt, contains('Day before.'));
      expect(prompt, contains('### Prior note 1 of 2 (most recent)'));
      expect(prompt, contains('### Prior note 2 of 2 (oldest)'));
      expect(prompt, contains('<today_note>'));
      expect(prompt, contains('<prior_notes>'));
    });

    test('single prior note labeled most recent', () {
      final prompt = ClinicalPrompts.mergeWithPrior(
        todayNote: 'today',
        priorNotes: ['yesterday'],
      );
      expect(prompt, contains('### Prior note 1 of 1 (most recent)'));
    });

    test('merge rules distinguish today-wins vs accumulate sections', () {
      final prompt = ClinicalPrompts.mergeWithPrior(
        todayNote: 'today',
        priorNotes: ['yesterday'],
      );
      // Today-wins sections (the v10 replacements for Subjective/Objective).
      expect(prompt, contains("Use TODAY'S entirely"));
      expect(prompt, contains("Use TODAY'S exam entirely"));
      expect(prompt, contains("Use TODAY'S values entirely"));
      // Accumulating sections.
      expect(prompt, contains('ACCUMULATE problems and plan items'));
      expect(prompt, contains('Medications: ACCUMULATE'));
      expect(prompt, contains('ACCUMULATE. These are historical'));
      // The restructure must survive a merge: a prior note with separate
      // Assessment/Plan headings must not drag today's note back apart.
      expect(
        prompt,
        contains('never split Assessment and Plan back into separate'),
      );
    });
  });

  // -----------------------------------------------------------------
  // Standalone edit.
  // -----------------------------------------------------------------

  group('ClinicalPrompts.spotWeld', () {
    // v4 verbatim port from thalamus/prompt_iteration/spot_weld.py.
    // See SPEC.md Stage 7. Tests assert structural shape only.

    test('embeds priorNote and dictation inside XML markers', () {
      const priorNote = '## Plan\n- Continue Miralax 17 g PO daily.';
      const dictation = 'increase miralax to twice a day.';

      final prompt = ClinicalPrompts.spotWeld(
        priorNote: priorNote,
        dictation: dictation,
      );

      expect(prompt, contains('<prior_note>\n$priorNote\n</prior_note>'));
      expect(prompt, contains('<dictation>\n$dictation\n</dictation>'));
    });

    test('includes all four v4 rule blocks', () {
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: 'x',
        dictation: 'y',
      );

      // Block-opening tags must all be present — v4 adds fact_updates
      // and problem_linkage on top of v3's medication_changes block.
      expect(prompt, contains('<medication_changes>'));
      expect(prompt, contains('<medication_swap_example>'));
      expect(prompt, contains('<fact_updates>'));
      expect(prompt, contains('<problem_linkage>'));
      expect(prompt, contains('<preservation>'));
    });

    test('includes the dose-silent swap one-shot (vancomycin/linezolid)', () {
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: 'x',
        dictation: 'y',
      );

      expect(prompt, contains('Continue vancomycin 1 g IV q12h'));
      expect(prompt, contains('Discontinue vancomycin.'));
      expect(prompt, contains('Start linezolid.'));
    });

    test('trims whitespace on inputs', () {
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: '   ## Plan   \n',
        dictation: '  do X.  \n',
      );

      expect(prompt, contains('<prior_note>\n## Plan\n</prior_note>'));
      expect(prompt, contains('<dictation>\ndo X.\n</dictation>'));
    });

    test('the everyFact arm is the base prompt plus one block', () {
      final base = ClinicalPrompts.spotWeld(priorNote: 'x', dictation: 'y');
      final arm = ClinicalPrompts.spotWeld(
        priorNote: 'x',
        dictation: 'y',
        variant: SpotWeldPrompt.everyFact,
      );

      expect(base, isNot(contains('<completeness>')));
      final block = RegExp(
        r'\n<completeness>\n[^<]*</completeness>\n',
      ).firstMatch(arm)!;
      expect(arm.replaceRange(block.start, block.end, ''), base);
      // A blank line before the block, as between the base's blocks.
      expect(block.start, arm.indexOf('</preservation>') + 16);
    });

    test('forbids output meta-commentary in the closing instruction', () {
      final prompt = ClinicalPrompts.spotWeld(
        priorNote: 'x',
        dictation: 'y',
      );

      expect(
        prompt,
        contains('Do NOT output a diff, change list, commentary, or summary'),
      );
    });
  });

  group('simDebrief', () {
    const transcript = '[00:05] give atropine one milligram\n[00:31] pacing';

    test('embeds the transcript between markers', () {
      final prompt = ClinicalPrompts.simDebrief(transcript);
      expect(prompt, contains('=== TRANSCRIPT ==='));
      expect(prompt, contains(transcript));
      expect(prompt, contains('=== END TRANSCRIPT ==='));
    });

    test('demands exactly the six calyx debrief sections', () {
      final prompt = ClinicalPrompts.simDebrief(transcript);
      expect(prompt, contains('CASE SUMMARY & TIMELINE'));
      expect(prompt, contains('TASKWORK'));
      expect(prompt, contains('TEAMWORK & COMMUNICATION'));
      expect(prompt, contains('STRENGTHS (2-4)'));
      expect(prompt, contains('GROWTH AREAS (2-4)'));
      expect(prompt, contains('KEY TEACHING POINTS (2-3)'));
      expect(prompt, contains('Output ONLY the six sections'));
    });

    test('carries the unattributed caveat and anti-fabrication rule', () {
      final prompt = ClinicalPrompts.simDebrief(transcript);
      expect(prompt, contains('UNATTRIBUTED'));
      expect(
        prompt,
        contains('DO NOT attribute actions to specific individuals'),
      );
      expect(
        prompt,
        contains('Never invent drugs, vitals, or events'),
      );
    });

    test('teamwork maps to TEAM framework, growth non-punitive', () {
      final prompt = ClinicalPrompts.simDebrief(transcript);
      // Team-level teamwork maps onto the validated TEAM instrument domains.
      expect(prompt, contains('TEAM resuscitation framework'));
      expect(prompt, contains('LEADERSHIP'));
      expect(prompt, contains('TASK MANAGEMENT'));
      // Growth areas use non-punitive advocacy-inquiry framing.
      expect(prompt, contains('non-punitively'));
    });
  });
}
