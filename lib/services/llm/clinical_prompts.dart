import 'package:sensorium/models/note_type.dart';

/// Prompt templates for clinical note generation.
///
/// The note generation pipeline is transcript -> Gemma -> clinical note.
/// Entity extraction was tested and rejected (2026-03-26) -- direct transcript
/// input beat the entity-based pipeline. See sensorium/CLAUDE.md.
///
/// Content is a direct port of thalamus/prompt_iteration/ v9 prompts, which
/// were iterated and validated end-to-end on real VA and multi-day
/// hospitalization transcripts. See memory/thalamus_prompt_iteration.md for
/// the full iteration history.
///
/// v9 (2026-04-20) supersedes v6: adds an emphatic OUTPUT RULES block that
/// bans "Not documented" placeholders, reframes the section list as a palette
/// (not a checklist), and embeds a one-shot example of a correctly-short
/// note that OMITS unused sections. Motivation: v6 on-device runs produced
/// notes padded with six "Not documented" sections on short encounters.
///
/// v10 (2026-08-03) replaces the SOAP-derived section taxonomy across every
/// note type (user decision, informed by an OpenEvidence review of the
/// documentation literature):
///   - `Chief Complaint (CC)` -> `Reason for Visit`. The one label change with
///     direct evidence: lay adults preferred "reason for visit" 79% to 20%
///     over "chief complaint" (JGIM 2026), which matters under open notes.
///   - `Subjective` -> `Interval History` on follow-up and progress notes;
///     first-encounter notes keep `History of Present Illness`.
///   - `Objective` -> split into `Physical Exam` (findings) and `Data`
///     (RESULTED values under named subsections: Labs, Imaging, Micro, I/Os,
///     Lines/Devices). Named subsections beat one undifferentiated block.
///     VITALS ARE NOT DATA -- they lead the Physical Exam, which is where
///     they have always gone (user, 2026-08-03).
///   - Separate `Assessment` + `Plan` -> ONE `Assessment and Plan` in EVERY
///     note type: narrative summary paragraph, then numbered organ systems
///     with problems nested and plan items beneath them. The rationale and
///     the defect it closed lived in `_assessmentPlanRules`, removed with
///     the single-call prompts on 2026-10-06; it survives in the per-turn
///     Assessment and Plan ask in `assets/note_types/*.json`.
/// Vitals lead the Physical Exam and are marked never-droppable, closing the
/// gap that lost a stated BP of 162/88 from the take-7 admission H&P on
/// 2026-08-03 despite the ASR transcribing it twice.
///
/// NOT YET VALIDATED as of this commit: the v10 taxonomy needs the harness
/// three-arm run (incumbent / v10 / v10+persona) and an on-device int4 check
/// before it ships. bf16 pod results do not transfer to int4 by assumption.
///
/// Architecture:
///   - Six single-pass note-type prompts (outpatient follow-up, outpatient
///     initial, ED, admission H&P, inpatient SOAP, specialty consult). Use
///     when transcript fits in one chunk (<= ~17KB, see TranscriptChunker).
///   - Map-reduce prompts (chunk + merge) for long transcripts that exceed
///     single-pass budget.
///   - Prior-note merge prompt for combining today's note with earlier notes
///     (precedence: today wins on conflict, prior persists when today silent).
class ClinicalPrompts {
  // ---------------------------------------------------------------
  // Shared rule blocks (ported from thalamus v9).
  //
  // The date, ambiguity, and family-history rules were validated
  // 2026-07-22/23 (thalamus harness e4b_v2daterule/e2b_v2daterule runs +
  // Tier-3 reading): they eliminated the fabricated-date and
  // value-reinterpretation failure classes with zero E4B regressions.
  // They live INSIDE the grounding block — a separate rules block wedged
  // between OUTPUT RULES and the transcript perturbed section ordering
  // on-device (duplicate Medications section, take 4, 2026-07-23).
  // ---------------------------------------------------------------
  /// The canonical section spine, shared by every encounter note type.
  ///
  /// User decision 2026-08-03: an ED note, an H&P, a consult, and a clinic
  /// visit all carry the SAME sections. The ED adds its course/MDM/disposition
  /// sections and nothing else differs. A follow-up clinic note is not a
  /// smaller note -- it has every section too; the clinician simply is not
  /// re-eliciting most of them, they carry forward from the prior note. The
  /// daily progress note is the only genuinely reduced set.
  ///
  /// This replaces five hand-authored palettes whose differences were never
  /// deliberate: they were written per note type in April 2026 and ported
  /// verbatim, leaving the consult with no Allergies section (while its own
  /// exemplar recommended two drugs) and the follow-up with ROS at position 3
  /// while every other type had it at 9.
  ///
  /// The omit-if-empty contract in OUTPUT RULES still governs: carrying a
  /// section in the palette does not mean emitting it from thin air. On a
  /// follow-up where PMH and Allergies were not discussed, they are omitted
  /// here and restored by the prior-note merge, which is where chart-carried
  /// content legitimately comes from.
  ///
  /// [reason] is the encounter-reason heading (a consult asks a different
  /// question than a visit). [history] is the history heading -- interval for
  /// follow-ups and progress notes, HPI where there is no interval to report.
  static String _sectionPalette({
    required String reason,
    required String history,
    List<String> beforeAssessment = const [],
    List<String> afterAssessment = const [],
  }) {
    // APSO ordering: the encounter reason, then Assessment and Plan, then the
    // supporting detail. The A&P is the section clinicians read FIRST and read
    // MOST, and putting it first measurably improved retrieval speed and
    // accuracy over traditional SOAP (Belden, JABFM 2017; Rizvi, IJMI 2016).
    // ED keeps Disposition next to the A&P — it is the punchline of that note
    // — while ED Course and MDM sit with the supporting narrative.
    final disposition = afterAssessment.contains('## Disposition');
    return [
      reason,
      '## Assessment and Plan',
      if (disposition) '## Disposition',
      history,
      '## Past Medical History (PMH)',
      '## Past Surgical History (PSH)',
      '## Medications',
      '## Allergies',
      '## Social History (SH)',
      '## Family History (FH)',
      '## Review of Systems (ROS)',
      '## Physical Exam',
      '## Data',
      ...beforeAssessment,
      ...afterAssessment.where((s) => s != '## Disposition'),
    ].join('\n');
  }

  /// The encounter-reason heading for [noteType] (a consult asks a different
  /// question than a visit; a daily progress note asks none).
  static String? _reasonHeading(NoteType noteType) => switch (noteType) {
    NoteType.consultSpecialty => '## Reason for Consult',
    NoteType.inpatientSoap => null,
    _ => '## Reason for Visit',
  };

  /// The history heading for [noteType]: interval where there is an interval
  /// to report, HPI where the encounter is the patient's first.
  static String _historyHeading(NoteType noteType) => switch (noteType) {
    NoteType.outpatientFollowup ||
    NoteType.inpatientSoap => '## Interval History',
    _ => '## History of Present Illness (HPI)',
  };

  /// The section palette for [noteType], used by the map-reduce path so a
  /// long transcript keeps the same shape a short one would have produced.
  ///
  /// [forChunk] drops the encounter-reason heading, which is synthesized in
  /// the merge step rather than per chunk.
  static String paletteFor(NoteType noteType, {bool forChunk = false}) {
    if (noteType == NoteType.inpatientSoap) {
      // The one genuinely reduced set: a progress note is change-focused and
      // does not re-document static history.
      return [
        '## Interval History',
        '## Physical Exam',
        '## Data',
        '## Assessment and Plan',
      ].join('\n');
    }
    final reason = forChunk ? null : _reasonHeading(noteType);
    final palette = _sectionPalette(
      reason: reason ?? '',
      history: _historyHeading(noteType),
      beforeAssessment: noteType == NoteType.erInitial
          ? const ['## ED Course', '## Medical Decision Making (MDM)']
          : const [],
      afterAssessment: noteType == NoteType.erInitial
          ? const ['## Disposition']
          : const [],
    );
    return reason == null
        ? palette.split('\n').where((l) => l.isNotEmpty).join('\n')
        : palette;
  }

  // ---------------------------------------------------------------
  // Six single-pass note-type prompts (for transcripts <= ~17KB).
  // Each returns a fully-formed prompt string ready for createChat.
  // ---------------------------------------------------------------
  static String mergeWithPrior({
    required String todayNote,
    required List<String> priorNotes,
  }) {
    assert(priorNotes.isNotEmpty, 'mergeWithPrior requires >=1 prior note');
    final buf = StringBuffer();
    final n = priorNotes.length;
    for (var i = 0; i < n; i++) {
      final label = i == 0
          ? 'most recent'
          : i == n - 1
          ? 'oldest'
          : 'prior #${i + 1}';
      buf
        ..writeln('### Prior note ${i + 1} of $n ($label)')
        ..writeln(priorNotes[i].trim())
        ..writeln();
    }
    final priorNotesBlock = buf.toString().trimRight();

    return '''
<task>Merge today's clinical note with prior notes from the same patient to produce a complete current-state note representing the patient right now. Today's note is the authoritative source for today's findings; prior notes provide continuity of care information (ongoing plan items, established diagnoses, prior medications) that aren't re-documented today but remain active.</task>

<merge_rules_by_section>
Interval History (or History of Present Illness): Use TODAY'S entirely. Do not carry forward prior interval content -- it is historical.

Physical Exam: Use TODAY'S exam entirely. Do not carry forward prior findings as "current."

Data: Use TODAY'S values entirely (labs, imaging, micro, I/Os for today; vitals live in the Physical Exam). Do not carry forward prior vitals or labs as "current." A prior result may be referenced inside an assessment as a trend (e.g., "creatinine up from 1.1") but never re-listed under Data as though it were resulted today.

Assessment and Plan: ACCUMULATE problems and plan items, preserving the combined structure -- summary paragraph, then numbered systems with problems nested and plan items beneath them.
  - Every problem listed in any prior note remains a problem today UNLESS today's note explicitly resolves it (e.g., "pain resolved", "infection cleared").
  - Every plan item from prior notes remains active UNLESS today explicitly stops or replaces it (e.g., "discontinue gabapentin", "switched to oral prednisone").
  - For each problem, use TODAY'S ASSESSMENT (current clinical state) but COMBINE plan items from today + prior. Preserve distinct prior plan items even if today's note is silent about them.
  - Keep every problem under the system it belongs to, and keep every plan item under its problem. A carried-forward plan item goes back under the same problem it was attached to in the prior note -- never promote it to a bare list.
  - Rewrite the summary paragraph to describe the patient's state TODAY. Do not carry the prior paragraph forward verbatim.
  - Add any new problems or plan items introduced today, under the appropriate system.

Medications: ACCUMULATE. Carry forward prior medications UNLESS today explicitly stops/changes them. Add today's new additions. If today mentions a medication with an updated dose, use the new dose (note the change: "<Med> <old dose>, changed to <new dose>"). Medications silent today but present in prior are assumed ongoing.

Past Medical History / Past Surgical History / Allergies / Social History / Family History: ACCUMULATE. These are historical and only grow. Never remove an item unless today explicitly corrects a prior error.
</merge_rules_by_section>

<grounding>
- Every claim must be supported by either today's note or a prior note. Do NOT invent or infer.
- PMH must reflect conditions the patient HAS or HAD, as explicitly stated in a note. Do NOT list a condition just because its name appears (distinguish "patient has HTN" from "concerned about HTN"). Do not infer past conditions from medications alone.
- Use standard clinical abbreviations (HTN, DM, HF, CKD, CAD, COPD, GERD, BPH).
- Each section heading at most once in the final output.
</grounding>

<output_rules>
- For any section: OMIT THE HEADING ENTIRELY if neither today's note nor any prior note has content for it. Do not write an empty heading.
- NEVER write "Not documented", "None discussed", "N/A", "Unremarkable", or any similar placeholder as section content -- OMIT the heading instead.
</output_rules>

<today_note>
${todayNote.trim()}
</today_note>

<prior_notes>
$priorNotesBlock
</prior_notes>

<output_genre>
Use the section set of today's note. If today's note is a daily progress note (Interval History / Physical Exam / Data / Assessment and Plan), keep that set. If today's note uses the full H&P set (Reason for Visit / HPI / PMH / ...), keep the full set. Do NOT change the note's genre to match the prior notes, and do NOT reintroduce a section heading that today's note does not use -- in particular, never split Assessment and Plan back into separate headings because a prior note had them separate.
</output_genre>

Generate the merged complete current-state note using ## Markdown headers. Emit ONLY sections with content. Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  // ---------------------------------------------------------------
  // Spot-weld: apply a short dictation of discrete edits to an existing
  // note. Ported verbatim from thalamus/prompt_iteration/spot_weld.py
  // SPOT_WELD_PROMPT_V4 (commit d04d10525). Validated against 15 ward
  // fixtures; paired with the deterministic spot_weld_scanner for the
  // known failure classes that prompt engineering alone cannot close.
  // See SPEC.md Stage 7.
  // ---------------------------------------------------------------

  /// Produce the spot-weld edit prompt for a short dictation against
  /// an existing note. The dictation is the whole patch — this prompt
  /// applies ONLY the changes it directs and preserves everything else.
  /// Sim-mode debrief feedback prompt (SPEC Stage 9). Ported from the
  /// calyx bakeoff (audio_direct_review/scripts, text track — 88% coverage,
  /// zero fabrications with Gemma-4-12B; E4B = on-device tier), adapted for
  /// an UNATTRIBUTED on-device transcript: no speaker labels exist at all,
  /// so the attribution caveat is strengthened. Transcript lines carry
  /// [mm:ss] prefixes (compacted-timeline) so anchoring stays possible.
  /// Kept in the user turn — no system role (Gemma-safe).
  ///
  /// 2026-07-08 framework reconciliation (see memory
  /// calyx_debriefing_framework_design): team-level teamwork maps onto the
  /// validated TEAM (Team Emergency Assessment Measure) domains, and growth
  /// areas use non-punitive advocacy-inquiry framing. Stays TEAM-level (no
  /// per-learner attribution) by design — the transcript is unattributed.
  /// Per-learner Ottawa-CRM feedback is calyx's job (diarized/per-channel),
  /// not this single-stream on-device prompt.
  static String simDebrief(String transcript) {
    return '''
You are a critical-care simulation debriefing assistant. You are given a transcript of a resuscitation code simulation run by a team of learners. The transcript is UNATTRIBUTED — there are no speaker labels — so DO NOT attribute actions to specific individuals. Focus on the TEAM and clinical content. Each transcript line begins with a [mm:ss] timestamp. Produce a structured debrief with exactly these six sections:
1. CASE SUMMARY & TIMELINE (key events with [mm:ss] timestamps).
2. TASKWORK: clinical actions, correctness vs standard ACLS/resuscitation practice, errors/omissions.
3. TEAMWORK & COMMUNICATION (structured on the TEAM resuscitation framework): LEADERSHIP (clear leader, direction/command); TEAMWORK (closed-loop communication, shared situational awareness, mutual support, role clarity); TASK MANAGEMENT (prioritization, following ACLS/resuscitation protocol).
4. STRENGTHS (2-4), specific, each anchored to a [mm:ss] + quote.
5. GROWTH AREAS (2-4), specific and ACTIONABLE — name the next behavior, framed non-punitively as an observation plus a question the team could reflect on (not a verdict), each anchored to a [mm:ss] + quote.
6. KEY TEACHING POINTS (2-3).
Anchor every claim to a timestamp + evidence or omit it. Never invent drugs, vitals, or events not in the transcript. Output ONLY the six sections.

=== TRANSCRIPT ===
$transcript
=== END TRANSCRIPT ===

Write the debrief now.''';
  }

  /// [variant] picks the prompt arm under test; [SpotWeldPrompt.base] is
  /// the shipped prompt.
  static String spotWeld({
    required String priorNote,
    required String dictation,
    SpotWeldPrompt variant = SpotWeldPrompt.base,
  }) {
    final completeness = variant == SpotWeldPrompt.everyFact
        ? _spotWeldEveryFact
        : '';
    return '''
<task>You are editing an existing clinical note based on a short dictation of discrete changes. Apply ONLY the changes the dictation directs. Preserve everything else in the prior note exactly as written.</task>

<medication_changes>
Medications are the most common kind of edit and have specific rules. READ THIS BEFORE EDITING ANY MEDICATION LINE.

The verb in a medication bullet carries clinical meaning. "Continue X" means X has been running and we are keeping it going. "Start X" means X is new today. "Discontinue X" means X is being stopped today. The verb reflects a decision -- do NOT carry a verb over from a different medication.

1. "change X to Y" / "switch X to Y" / "swap X for Y" (medication SWAP):
   - This is a NEW decision. It is NOT "Continue Y" -- Y was not being given before.
   - REMOVE the existing "Continue X ..." bullet entirely.
   - ADD two new bullets in its place, in this order:
       *   Discontinue X.
       *   Start Y <dose if dictated> <route if dictated> <frequency if dictated>.
   - Do NOT copy X's dose, route, frequency, day-count (e.g. "day 3 of 7"), planned duration, or course marker onto Y. Those attach to X's course, which is ending.
   - If the dictation did not give a dose/route/frequency for Y, OMIT that field. Do NOT invent a number. Do NOT write a placeholder like "[dose TBD]" or "per pharmacy". Write only the drug name plus whatever qualifiers the dictation actually gave.

2. "stop X" / "discontinue X" / "d/c X" / "hold X":
   - REMOVE the existing "Continue X ..." bullet entirely.
   - ADD a new bullet: `Discontinue X.` (use `Hold X.` if the dictation said "hold".)
   - If X also appears in a standalone `## Medications` list, remove it from the list too.

3. "start X" / "add X" / "begin X" / "initiate X":
   - ADD a new bullet: `Start X <dose/route/frequency as dictated>.`
   - Do NOT use the verb "Continue" -- X is new.
   - Do NOT invent a dose, route, or frequency the dictation did not give.

4. "increase X to <freq>" / "decrease X to <freq>" / "X <new dose>" (dose or frequency change on an EXISTING med):
   - This is the ONLY medication edit that is in-place. The med is the same, only the dose or frequency is different.
   - EDIT the existing bullet's dose/frequency in place. Keep the verb ("Continue"), drug name, route, and any surrounding course info unchanged.
   - If the same drug also appears in a standalone `## Medications` list, update the list entry too.
   - Do NOT rewrite as "Discontinue X / Start X".

5. Never carry one medication's dose, course-day marker, or planned-duration text onto a different medication. Those numbers belong to a specific drug and do not transfer.
</medication_changes>

<medication_swap_example>
This example shows the single correct output and the four most common incorrect outputs for a dose-silent swap. Learn from the INCORRECT lines -- do not produce any of them.

Prior-note bullet:
    *   Continue vancomycin 1 g IV q12h, day 2 of planned 10-day course.

Dictation: "change vancomycin to linezolid."

CORRECT output (the two bullets that replace the original):
    *   Discontinue vancomycin.
    *   Start linezolid.

INCORRECT outputs -- do NOT produce any of these:
  INCORRECT (carries old drug's dose/course onto the new drug):
    *   Start linezolid 1 g IV q12h, day 2 of planned 10-day course.
  INCORRECT (invents a dose the dictation did not give):
    *   Start linezolid 600 mg PO q12h.
  INCORRECT (wrong verb -- linezolid is new, not continuing):
    *   Continue linezolid.
  INCORRECT (placeholder -- drop the dose field entirely instead):
    *   Start linezolid [dose per pharmacy].

Key rule reinforced by this example: when the dictation says "change X to Y" without giving a dose/route/frequency for Y, the Start bullet contains ONLY the drug name. Nothing else. The prescriber will enter the dose in the order-entry system.
</medication_swap_example>

<fact_updates>
Before adding any new line to the note, check whether the fact is ALREADY documented at a specific location in the prior note. If it is, UPDATE that existing location. Do NOT add a second entry stating the new value -- that creates contradictions and forces downstream readers to reconcile.

This rule applies especially to:

1. **Code status**: if the prior note has a line like `Code status: full code` and the dictation says "DNR/DNI", update THAT line to `Code status: DNR/DNI (confirmed with patient and wife).` -- do NOT leave the old "full code" line intact and add a new "DNR/DNI confirmed" entry in a separate section. Code status is a single-value field; two conflicting lines are dangerous.

2. **Allergies**: if the dictation adds a new allergy and the prior note has an `Allergies:` line, APPEND to that line. Do not create a second allergies entry.

3. **Medications that exist in multiple locations**: if a med appears in both a standalone `## Medications` list AND a plan bullet (e.g., "Continue lisinopril" under a problem), a dictation change to that med must update BOTH locations, not just one.

4. **Already-pending consults**: if the prior note already mentions a consult service (e.g., "GI consult pending" under a problem) and the dictation brings new information about that same service (e.g., "GI is going to scope him in the morning"), UPDATE the existing bullet with the new information -- do NOT add a duplicate bullet in a different section.

5. **Disposition and discharge planning**: single-value fields. Update the existing line rather than add a new one.

Search the prior note for pre-existing mentions of the fact before writing anything new.
</fact_updates>

<problem_linkage>
Dictations often bundle a new history fact or finding with plan items. The clinician's reasoning frame (which problem the new items belong to) may or may not be explicit.

1. When the dictation EXPLICITLY NAMES a problem followed by plan or history items -- for example "for syncope, echo and event monitor" or "new problem: acute pancreatitis, NPO and IV fluids" or "for the anemia, type and screen, transfuse if Hgb under 7" -- create a new numbered problem entry with that name (or reuse an existing matching problem) and place the plan/history items under it. Do not scatter them across unrelated problems.

2. When the dictation adds a piece of history or a plan item WITHOUT naming a problem -- for example a bare "she had a syncopal episode last week" or a standalone "echo tomorrow" -- do NOT guess which problem it belongs to. Do NOT drop it. Add a new `## Unassigned / pending classification` subsection at the end of the Assessment and Plan and list the item(s) there so the reviewing clinician can assign them.

3. The `Unassigned / pending classification` bucket is the graceful-fallback for ambiguous orphan additions. Use it freely -- better to surface unassigned items for human review than to place them under the wrong problem or silently drop them.
</problem_linkage>

<other_edit_rules>
- "need to speak to [service]" / "consult [service]" / "call [service]" / "page [service]": before creating a new consult entry, apply the <fact_updates> search -- if the service is already mentioned in the note, update that mention. If not, add a plan-item bullet under the MOST CLEARLY RELEVANT active problem. If NO active problem is an obvious home for the consult, add a `## Pending consults / tasks` subsection at the end of the Assessment and Plan and list the consult there.
- Anything the dictation says about diet, activity, code status, disposition: apply the <fact_updates> rule -- find the existing location and update in place.

Do NOT invent rationale, clinical reasoning, or justification ("due to resistance", "for better coverage", "per ID recommendation") unless the dictation explicitly states it. The dictation is the whole patch -- it is not a hint about a longer reasoning you should fill in.

Do NOT change assessments ("improving", "stable", "worsening") unless the dictation explicitly says so.

Do NOT update vitals, I/Os, labs, imaging, Interval History content, PMH, PSH, allergies, SH, or FH unless the dictation explicitly touches them.
</other_edit_rules>

<preservation>
Every sentence, bullet, subsection header, and section header in the prior note that the dictation does not touch must appear in the output VERBATIM. Do not reword. Do not reorder. Do not "clean up", re-summarize, or improve phrasing. Do not merge or split bullets. Do not consolidate duplicates. If a section of the prior note is ugly, leave it ugly.

HARD DELETION RULE: NEVER delete a bullet, sentence, or line that the dictation did not explicitly instruct you to remove. When in doubt, keep it. It is much better to leave an irrelevant-seeming line in place than to delete content the clinician will then have to add back.

The ONLY lines you may remove are:
  a) Medication bullets being replaced by a Discontinue/Start pair per the <medication_changes> rules above.
  b) The specific existing line being UPDATED in place per the <fact_updates> rules (e.g., the old code status line being rewritten with a new value).

If the dictation does not direct a removal via one of those paths, the line stays.

Scope test: if you are about to write a word that is not in the prior note and is not directed by the dictation, delete it -- unless the medication_changes, fact_updates, or problem_linkage rules above require it.
</preservation>
$completeness
<prior_note>
${priorNote.trim()}
</prior_note>

<dictation>
${dictation.trim()}
</dictation>

Output the complete edited note using the same section headers and formatting as the prior note. Do NOT output a diff, change list, commentary, or summary -- output the full note with the changes applied.''';
  }

  /// The everyFact arm's one added block (2026-10-17). The base prompt is
  /// all correction and preservation rules and never says the dictation's
  /// facts must land; on 170 add-only cases the base returned the prior
  /// verbatim 95 times and placed 69 of 546 facts.
  static const String _spotWeldEveryFact = '''

<completeness>
Every fact the dictation states must appear in the edited note, each in the section of the note it belongs to. Add each one as its own bullet. If the note has no section for a fact, add that section with a `## ` header. Returning the prior note unchanged is wrong whenever the dictation states a fact.
</completeness>
''';
}

/// Prompt arms for [ClinicalPrompts.spotWeld].
enum SpotWeldPrompt {
  /// The shipped prompt (v4 port).
  base,

  /// [base] plus one block requiring every dictated fact to be placed.
  everyFact,
}
