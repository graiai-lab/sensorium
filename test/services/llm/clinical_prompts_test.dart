import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';

void main() {
  // -----------------------------------------------------------------
  // v10 note-type prompts. v9 (ported from thalamus/prompt_iteration) added
  // OUTPUT RULES banning "Not documented" placeholders plus a one-shot
  // example of a correctly-short note; v10 replaced the SOAP-derived section
  // taxonomy and unified every encounter type onto one shared spine.
  // -----------------------------------------------------------------

  group('ClinicalPrompts.outpatientFollowup', () {
    test('includes transcript and v9 grounding + thoroughness rules', () {
      const transcript = 'DOCTOR: How are you?\nPATIENT: Better.';
      final prompt = ClinicalPrompts.outpatientFollowup(transcript);

      expect(prompt, contains(transcript));
      expect(prompt, contains('GROUNDING RULES'));
      expect(prompt, contains('THOROUGHNESS RULES'));
      expect(prompt, contains('synthesize a 1-2 sentence reason'));
      expect(prompt, contains('Past Medical History must reflect conditions'));
      expect(prompt, contains('Reason for Visit'));
      expect(prompt, contains('Assessment and Plan'));
    });

    test('carries the full shared spine, not a reduced follow-up palette', () {
      final prompt = ClinicalPrompts.outpatientFollowup('x');
      for (final section in [
        '## Reason for Visit',
        '## Interval History',
        '## Past Medical History (PMH)',
        '## Past Surgical History (PSH)',
        '## Medications',
        '## Allergies',
        '## Social History (SH)',
        '## Family History (FH)',
        '## Review of Systems (ROS)',
        '## Physical Exam',
        '## Data',
        '## Assessment and Plan',
      ]) {
        expect(prompt, contains(section));
      }
    });

    test('retires the SOAP-derived headings entirely', () {
      final prompt = ClinicalPrompts.outpatientFollowup('x');
      expect(prompt, isNot(contains('Chief Complaint')));
      expect(prompt, isNot(contains('## Subjective')));
      expect(prompt, isNot(contains('## Objective')));
      // The combined section is the whole point: no bare Assessment or Plan
      // heading may survive anywhere in the prompt, including the exemplar.
      expect(prompt, isNot(contains('## Assessment\n')));
      expect(prompt, isNot(contains('## Plan\n')));
    });

    // The placeholder bans USED to live here. They were deleted 2026-08-28:
    // measured on the dev 40, removing all seven negative-space rules cost
    // ONE critical fact (575 -> 574, inside the +/-1 noise floor) while
    // freeing 11% of the prompt. The model obeyed them 40-60% of the time;
    // renderNote() now enforces the same thing at 100%, deterministically.
    // The guarantee is asserted in note_renderer_test.dart, not here.
    test('OUTPUT RULES section still frames the output contract', () {
      final prompt = ClinicalPrompts.outpatientFollowup('x');
      expect(prompt, contains('OUTPUT RULES'));
    });

    // The example is the single strongest lever measured on this model: two
    // disjoint rich examples each bought ~15 critical facts over the thin
    // one, and the effect held on held-out cases (+42 over the previously
    // shipped prompt). It does NOT control section order -- that was tested
    // directly and failed at 0%, which is why renderNote() exists.
    // ⚠️ The rich exemplar is NOT shipped. It scored +42 critical facts on
    // held-out cases ON THE POD, and then lost four Assessment and Plan
    // sections when run on device (va_K791, va_L144, va_O905, va_T380), so
    // the prompt was reverted to d4b. This test asserts the reverted state
    // deliberately: it is a tripwire, not an endorsement. If the exemplar is
    // ever re-landed, it must be re-measured ON DEVICE first, and then this
    // test flipped in the same commit.
    // See thalamus/MEMORY.md and reports/device_note_patterns.md.
    test(
      'ships without the rich one-shot example, pending a device re-run',
      () {
        final prompt = ClinicalPrompts.outpatientFollowup('x');
        expect(
          prompt,
          isNot(contains('EXAMPLE of a note from a longer encounter')),
        );
        expect(prompt, isNot(contains('DECLINED on both occasions')));
      },
    );
  });

  group('ClinicalPrompts.outpatientInitial', () {
    test('includes PSH and Allergies sections for initial visit', () {
      final prompt = ClinicalPrompts.outpatientInitial('transcript text');
      expect(prompt, contains('Past Surgical History (PSH)'));
      expect(prompt, contains('Allergies'));
      expect(prompt, contains('comprehensive initial visit note'));
      expect(prompt, contains('transcript text'));
    });
  });

  group('ClinicalPrompts.erInitial', () {
    test('includes ED-specific sections', () {
      final prompt = ClinicalPrompts.erInitial('ED transcript');
      expect(prompt, contains('ED Course'));
      expect(prompt, contains('Medical Decision Making (MDM)'));
      expect(prompt, contains('Disposition'));
    });
  });

  group('ClinicalPrompts.admissionHp', () {
    test('includes H&P-specific sections', () {
      final prompt = ClinicalPrompts.admissionHp('admission transcript');
      expect(prompt, contains('Past Surgical History (PSH)'));
      expect(prompt, contains('## Data'));
      expect(prompt, contains('Review of Systems (ROS)'));
      expect(prompt, contains('comprehensive H&P note'));
    });

    // Regression guard for take 7 (2026-08-03): the ASR transcribed
    // "blood pressure is 162 over 88" twice and the note dropped it, because
    // no section in the H&P palette could hold a vital sign.
    test('vitals lead the Physical Exam and are never droppable', () {
      final prompt = ClinicalPrompts.admissionHp('x');
      expect(prompt, contains('Vitals belong here, never under Data'));
      // The generic placeholder bans were deleted 2026-08-28 (see above);
      // the VITALS-specific ban is deliberately kept -- it is narrow, has a
      // single unambiguous trigger, and is the one negative rule the model
      // obeys 98-100% of the time.
      expect(prompt, contains('NEVER write a placeholder of any kind'));
      // ...but an emphatic never-drop rule made Gemma write
      // "**Vitals:** Not documented" 20 times on the 2026-08-03 pod run, so
      // the absent case must be spelled out rather than left to the ban.
      // The vital set, its order and its formats are SPECIFIED, not left to
      // the model — and an unmeasured vital is omitted from the line, not
      // blanked (user, 2026-08-05).
      expect(
        prompt,
        contains(
          'the only vital signs are temperature, blood '
          'pressure, heart rate, respiratory rate, oxygen saturation, and '
          'weight',
        ),
      );
      expect(prompt, contains('ALWAYS in that order'));
      // Format slots are SYMBOLIC. Literal example numbers in the rule were
      // copied verbatim into notes as the patient's vitals on 2026-08-05
      // (va_A631 got HR 92 / RR 16 / SpO2 98% / Wt 82 kg — none in the
      // transcript). Gemma copies examples; do not hand it plausible data.
      // NO template of any kind. Example numbers were copied in as the
      // patient's vitals (2026-08-05, va_A631); replacing them with symbolic
      // slots made the model emit the SLOTS verbatim instead
      // ("BP <systolic>/<diastolic>", "BP 157/??"). Whatever shape the spec
      // shows, this model reproduces — so the spec now shows no shape.
      expect(prompt, isNot(contains('<systolic>')));
      // The RULE carries no worked numbers. The one-shot EXEMPLAR still does,
      // legitimately — an example note has to look like a note — and the
      // va_A631 leak was traced to the rule, not the exemplar. Whether the
      // exemplar alone can still leak is UNTESTED.
      final ruleBlock = prompt.substring(
        prompt.indexOf('SECTION-SPECIFIC RULES'),
        prompt.indexOf('Available sections'),
      );
      expect(ruleBlock, isNot(contains('37.8')));
      expect(ruleBlock, isNot(contains('128/76')));
      expect(prompt, contains('NEVER write a placeholder of any kind'));
      expect(prompt, contains('no question marks'));
      expect(prompt, contains('left out of the line entirely'));
      expect(prompt, contains('there is no `**Vitals:**` line at all'));
      // impressions are not measurements
      expect(prompt, contains('are clinician impressions'));
      // 2026-08-05: an unconditional "open with a **Vitals:** line" produced
      // 14-17 EMPTY '**Vitals:**' labels per arm. The generic "a label is
      // only ever written with its value" rule was the response, and it was
      // deleted 2026-08-28 with the other negative-space rules — the model
      // obeyed it 40-60% of the time and empty labels persisted at 33-40%
      // across every arm regardless. renderNote() removes them all,
      // deterministically; see note_renderer_test.dart.
      // And the nine-system list was being read as a checklist to fill:
      // 105 of 139 placeholder lines were "General: Not documented" etc.
      expect(prompt, isNot(contains('General, HEENT, Neck, Cardiovascular')));
      expect(
        prompt,
        contains(
          'Include a system ONLY when a finding for it '
          'was stated',
        ),
      );
      // The exemplar must model it, not just instruct it — Gemma treats the
      // exemplar as a template (the v9 lesson).
      final peIdx = prompt.indexOf('## Physical Exam\n**Vitals:**');
      expect(peIdx, greaterThan(-1), reason: 'exemplar must lead PE w/ vitals');
      expect(prompt, isNot(contains('## Data\n**Vitals:**')));
    });
  });

  group('ClinicalPrompts.inpatientSoap', () {
    test('uses the v10 progress-note structure, change-focused', () {
      final prompt = ClinicalPrompts.inpatientSoap('daily transcript');
      expect(prompt, contains('## Interval History'));
      expect(prompt, contains('## Physical Exam'));
      expect(prompt, contains('## Data'));
      expect(prompt, contains('## Assessment and Plan'));
      expect(prompt, contains('CHANGE-FOCUSED'));
      expect(prompt, contains('Do NOT re-document static history'));
      expect(prompt, isNot(contains('Subjective')));
      expect(prompt, isNot(contains('Objective')));
    });
  });

  group('ClinicalPrompts.consultSpecialty', () {
    test('includes consult-specific sections with SH/FH fix', () {
      final prompt = ClinicalPrompts.consultSpecialty('consult transcript');
      expect(prompt, contains('Reason for Consult'));
      expect(prompt, contains('## Past Medical History (PMH)'));
      expect(prompt, contains('## Social History (SH)'));
      expect(prompt, contains('## Family History (FH)'));
      expect(prompt, contains('## Assessment and Plan'));
      expect(prompt, contains('CONSULT VARIANT'));
      // The SH/FH fix itself: those belong in their own sections, not PMH.
      expect(prompt, contains('in Social History, not PMH'));
      expect(prompt, contains('in Family History, not PMH'));
    });
  });

  group('ClinicalPrompts shared section spine', () {
    /// Pull the palette out of a prompt: the run of `## ` lines that follows
    /// the "Available sections" marker.
    List<String> paletteOf(String prompt) {
      final marker = prompt.indexOf('Available sections');
      expect(marker, greaterThan(-1), reason: 'prompt has no palette');
      final lines = prompt.substring(marker).split('\n');
      final sections = <String>[];
      var started = false;
      for (final line in lines) {
        if (line.startsWith('## ')) {
          started = true;
          sections.add(line.trim());
        } else if (started && line.trim().isNotEmpty) {
          break;
        }
      }
      return sections;
    }

    // User decision 2026-08-03: an ED note, an H&P, a consult and a clinic
    // visit all carry the SAME sections in the SAME order. A follow-up is not
    // a smaller note -- its sections carry forward from the prior note rather
    // than being re-elicited. Only the daily progress note is reduced.
    const spine = [
      '## Past Medical History (PMH)',
      '## Past Surgical History (PSH)',
      '## Medications',
      '## Allergies',
      '## Social History (SH)',
      '## Family History (FH)',
      '## Review of Systems (ROS)',
      '## Physical Exam',
      '## Data',
    ];

    test('every encounter note type shares the identical middle spine', () {
      final prompts = <String, String>{
        'outpatientFollowup': ClinicalPrompts.outpatientFollowup('x'),
        'outpatientInitial': ClinicalPrompts.outpatientInitial('x'),
        'erInitial': ClinicalPrompts.erInitial('x'),
        'admissionHp': ClinicalPrompts.admissionHp('x'),
        'consultSpecialty': ClinicalPrompts.consultSpecialty('x'),
      };
      for (final entry in prompts.entries) {
        final palette = paletteOf(entry.value);
        // Drop the leading reason/history pair and everything from A&P on;
        // what remains must be the spine, in order, with nothing missing.
        // APSO: reason, A&P, [Disposition], history, ...spine..., Data
        final start =
            palette.indexOf(
              palette.firstWhere((x) => x.contains('History')),
            ) +
            1;
        final middle = palette.sublist(start, palette.indexOf('## Data') + 1);
        expect(
          middle,
          equals(spine),
          reason: '${entry.key} diverges from the shared section spine',
        );
      }
    });

    test('only ED adds sections, and only around the A&P', () {
      final ed = paletteOf(ClinicalPrompts.erInitial('x'));
      final hp = paletteOf(ClinicalPrompts.admissionHp('x'));
      expect(
        ed.where((s) => !hp.contains(s)).toList(),
        equals([
          // Disposition rides with the A&P under APSO; Course and MDM sit
          // with the supporting narrative at the end.
          '## Disposition',
          '## ED Course',
          '## Medical Decision Making (MDM)',
        ]),
      );
      // ED Course and MDM sit with the supporting narrative, after Data.
      expect(ed.indexOf('## ED Course'), greaterThan(ed.indexOf('## Data')));
      // Disposition stays adjacent to the A&P — the punchline of an ED note.
      expect(
        ed.indexOf('## Disposition'),
        equals(ed.indexOf('## Assessment and Plan') + 1),
      );
      // APSO: the A&P leads, before any history section.
      expect(
        ed.indexOf('## Assessment and Plan'),
        lessThan(ed.indexOf('## History of Present Illness (HPI)')),
      );
    });

    test('the daily progress note is the only reduced set', () {
      expect(
        paletteOf(ClinicalPrompts.inpatientSoap('x')),
        equals([
          '## Interval History',
          '## Physical Exam',
          '## Data',
          '## Assessment and Plan',
        ]),
      );
    });

    test('the consult uses the standard headings, not Relevant variants', () {
      final prompt = ClinicalPrompts.consultSpecialty('x');
      expect(prompt, isNot(contains('Relevant Past Medical History')));
      expect(prompt, isNot(contains('Focused Physical Exam')));
      // It recommends drugs, so it must be able to record an allergy.
      expect(paletteOf(prompt), contains('## Allergies'));
    });
  });

  group('ClinicalPrompts A&P structure (shared by every note type)', () {
    test('every note type carries the combined A&P contract', () {
      final prompts = <String, String>{
        'outpatientFollowup': ClinicalPrompts.outpatientFollowup('x'),
        'outpatientInitial': ClinicalPrompts.outpatientInitial('x'),
        'erInitial': ClinicalPrompts.erInitial('x'),
        'admissionHp': ClinicalPrompts.admissionHp('x'),
        'inpatientSoap': ClinicalPrompts.inpatientSoap('x'),
        'consultSpecialty': ClinicalPrompts.consultSpecialty('x'),
      };
      for (final entry in prompts.entries) {
        expect(
          entry.value,
          contains('ASSESSMENT AND PLAN STRUCTURE'),
          reason: '${entry.key} lost the combined A&P contract',
        );
        expect(
          entry.value,
          contains('SUMMARY PARAGRAPH'),
          reason: '${entry.key} lost the narrative summary requirement',
        );
        expect(
          entry.value,
          contains('EVERY plan item must sit under the system'),
          reason: '${entry.key} lost the plan-to-problem binding rule',
        );
      }
    });
  });

  // -----------------------------------------------------------------
  // Map-reduce prompts (chunk + merge).
  // -----------------------------------------------------------------

  group('ClinicalPrompts.chunkNote', () {
    test('includes chunk index, total, and content', () {
      final prompt = ClinicalPrompts.chunkNote(
        chunkIdx: 2,
        totalChunks: 4,
        chunk: 'PATIENT: Symptom update.',
      );

      expect(prompt, contains('chunk 2 of 4'));
      expect(prompt, contains('PATIENT: Symptom update.'));
      expect(prompt, contains('Omit it.'));
      expect(prompt, contains('GROUNDING RULES'));
    });

    test('OUTPUT RULES ban placeholder fills in partials', () {
      final prompt = ClinicalPrompts.chunkNote(
        chunkIdx: 1,
        totalChunks: 2,
        chunk: 'c',
      );
      expect(prompt, contains('OUTPUT RULES'));
      expect(prompt, contains('OMIT the encounter-reason section entirely'));
    });
  });

  group('ClinicalPrompts.formatPartialNotesBlock', () {
    test('labels partials with chronological order markers', () {
      final block = ClinicalPrompts.formatPartialNotesBlock([
        '## HPI\nFirst content.',
        '## HPI\nMiddle content.',
        '## Plan\nLast content.',
      ]);

      expect(block, contains('### Partial 1 of 3 (first)'));
      expect(block, contains('### Partial 2 of 3 (chunk 2 of 3)'));
      expect(block, contains('### Partial 3 of 3 (last)'));
      expect(block, contains('First content.'));
      expect(block, contains('Middle content.'));
      expect(block, contains('Last content.'));
    });
  });

  group('map-reduce keeps the note type (regression, 2026-08-03)', () {
    // Both map-reduce stages used one fixed palette, so a transcript over the
    // ~17KB single-pass threshold came out follow-up-shaped no matter which
    // type the clinician picked. A 15-minute visit is ~12.5K chars, so a
    // 20-minute admission crosses it.
    String merge(NoteType t) => ClinicalPrompts.mergeChunks(
      totalChunks: 2,
      partialNotesBlock: 'p',
      noteType: t,
    );
    String chunk(NoteType t) => ClinicalPrompts.chunkNote(
      chunkIdx: 1,
      totalChunks: 2,
      chunk: 'c',
      noteType: t,
    );

    test('ED keeps ED Course, MDM and Disposition through the merge', () {
      final prompt = merge(NoteType.erInitial);
      expect(prompt, contains('## ED Course'));
      expect(prompt, contains('## Medical Decision Making (MDM)'));
      expect(prompt, contains('## Disposition'));
      expect(prompt, contains('This is an ED note'));
    });

    test('other types do not acquire ED sections', () {
      for (final t in [
        NoteType.admissionHp,
        NoteType.outpatientFollowup,
        NoteType.consultSpecialty,
        NoteType.inpatientSoap,
      ]) {
        expect(merge(t), isNot(contains('## ED Course')), reason: '$t');
        expect(merge(t), isNot(contains('## Disposition')), reason: '$t');
      }
    });

    test('progress note stays reduced instead of growing history', () {
      final prompt = merge(NoteType.inpatientSoap);
      expect(prompt, contains('## Interval History'));
      expect(prompt, isNot(contains('## Past Medical History (PMH)')));
      expect(prompt, isNot(contains('## Past Surgical History (PSH)')));
      expect(prompt, contains('CHANGE-FOCUSED'));
    });

    test('consult asks for a consult reason, not a visit reason', () {
      final prompt = merge(NoteType.consultSpecialty);
      expect(prompt, contains('## Reason for Consult'));
      expect(prompt, isNot(contains('## Reason for Visit')));
    });

    test('follow-up merges into Interval History, admission into HPI', () {
      expect(
        merge(NoteType.outpatientFollowup),
        contains('## Interval History'),
      );
      expect(
        merge(NoteType.admissionHp),
        contains('## History of Present Illness (HPI)'),
      );
    });

    // Pod run 2026-08-03 (v10_mr arm): the progress note collapsed to two
    // bare headings, 42 chars, on a case that produced 1163 chars via
    // single-pass and 1130 via v9 map-reduce. Cause: the chunk prompt told
    // the model to "OMIT the encounter-reason section entirely" — but a
    // progress note HAS no encounter-reason section, so the model applied it
    // to `## Interval History` at the top of the palette and emitted nothing.
    // The palette was type-aware; the instructions around it were not.
    test('progress-note chunk prompt has no encounter-reason instruction', () {
      final prompt = chunk(NoteType.inpatientSoap);
      expect(prompt, isNot(contains('OMIT the encounter-reason')));
      expect(prompt, isNot(contains('Do NOT synthesize the encounter-reason')));
      expect(prompt, isNot(contains('omit the encounter-reason heading')));
      expect(prompt, contains('There is no encounter-reason section'));
      expect(prompt, contains('## Interval History'));
    });

    test('note types that DO have a reason keep the omit instruction', () {
      for (final t in [
        NoteType.admissionHp,
        NoteType.erInitial,
        NoteType.consultSpecialty,
        NoteType.outpatientFollowup,
        NoteType.outpatientInitial,
      ]) {
        expect(chunk(t), contains('OMIT the encounter-reason'), reason: '$t');
      }
    });

    test('chunk stage carries the type but never the encounter reason', () {
      expect(chunk(NoteType.erInitial), contains('## ED Course'));
      expect(chunk(NoteType.erInitial), isNot(contains('## Reason for Visit')));
      expect(
        chunk(NoteType.consultSpecialty),
        isNot(contains('## Reason for Consult')),
      );
      expect(
        chunk(NoteType.admissionHp),
        contains('## Past Surgical History (PSH)'),
      );
    });
  });

  group('ClinicalPrompts.mergeChunks', () {
    test('includes XML structure and partials block', () {
      final block = ClinicalPrompts.formatPartialNotesBlock(['p1', 'p2', 'p3']);
      final prompt = ClinicalPrompts.mergeChunks(
        totalChunks: 3,
        partialNotesBlock: block,
      );

      expect(prompt, contains('<task>'));
      expect(prompt, contains('<grounding>'));
      expect(prompt, contains('<encounter_reason>'));
      expect(prompt, contains('<partial_notes>'));
      expect(prompt, contains(block));
      expect(prompt, contains('partial 1 = earliest, partial 3 = final'));
    });
  });

  // -----------------------------------------------------------------
  // Prior-note merge.
  // -----------------------------------------------------------------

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

  group('ClinicalPrompts.editSoap', () {
    test('includes note and edit instruction', () {
      const note = 'SUBJECTIVE: Patient reports pain.';
      const command = 'Change pain to 3/10';

      final prompt = ClinicalPrompts.editSoap(note, command);

      expect(prompt, contains('NOTE:'));
      expect(prompt, contains(note));
      expect(prompt, contains('INSTRUCTION: $command'));
    });
  });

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
