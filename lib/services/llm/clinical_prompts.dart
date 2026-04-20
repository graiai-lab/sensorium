/// Prompt templates for clinical note generation.
///
/// The note generation pipeline is transcript -> Gemma -> clinical note.
/// Entity extraction was tested and rejected (2026-03-26) -- direct transcript
/// input beat the entity-based pipeline. See sensorium/CLAUDE.md.
///
/// Content is a direct port of thalamus/prompt_iteration/ v6 prompts, which
/// were iterated and validated end-to-end on real VA and multi-day
/// hospitalization transcripts. See memory/thalamus_prompt_iteration.md for
/// the full iteration history.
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
  // Shared grounding and thoroughness text (ported from v6 prompts).
  // Kept as a single string to keep the per-note-type prompts in sync.
  // ---------------------------------------------------------------
  static const String _groundingRules = '''
GROUNDING RULES (do not violate):
- Every factual claim must be supported by the transcript. Do not invent, infer, or assume.
- Past Medical History must reflect conditions the patient HAS or HAD, as explicitly stated. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke", "stent placed 2018") from EXCLUDE ("concerned about stroke", "risk of heart attack", "like I had a stroke" (analogy), "afraid of getting cancer" (worry), "rule out infection"). Do not infer past conditions from current medications or symptoms.
- HPI contains only medically-relevant content. Drop tangential life details (pets, hobbies, weather) unless they bear on a diagnosis or plan.
''';

  static const String _thoroughnessRules = '''
THOROUGHNESS RULES (capture what IS in the transcript):
- Include every clinically relevant fact stated in the transcript. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: oxygen flow, blood pressure, medication doses, time durations, lab results and dates, weights.
- Include PRIOR WORKUP mentioned: prior labs, imaging, specialist visits, procedures performed or ruled out.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised. Do NOT add negatives that were never discussed.
- Include TRAJECTORY/CHANGE information: symptom evolution, previous vs current doses, what has improved or worsened.
''';

  static const String _styleRules = '''
STYLE RULES:
- HPI is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- Medications: list inline with dose and status. Name medications specifically -- never render as "new medication" or "medication for X". For dose changes: "<Med> <dose>, increased/decreased/changed to <new dose> at this visit".
- Use standard clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
- Assessment: numbered items, each with a brief clinical interpretation grounded in the transcript.
- Skip redaction markers (@@, @@@) -- do not include them in prose.
''';

  // ---------------------------------------------------------------
  // Six single-pass note-type prompts (for transcripts <= ~17KB).
  // Each returns a fully-formed prompt string ready for createChat.
  // ---------------------------------------------------------------

  /// Outpatient follow-up visit (compact_v6 equivalent).
  /// Most common clinic use case; the default when no explicit type is set.
  static String outpatientFollowup(String transcript) {
    return '''
You are a medical scribe. Convert the doctor-patient conversation below into a thorough, faithful clinical follow-up note.

$_groundingRules
- Chief Complaint EXCEPTION: synthesize a 1-2 sentence CC capturing the visit's primary driver (e.g., "Follow-up for X, Y, and Z"). You MAY synthesize from context -- it does not need to be an explicit quote. Only write "Not documented" if no driver can be inferred.

$_thoroughnessRules
$_styleRules

Include a section only if the transcript has information for it. EXCEPTION: always include Chief Complaint. Each section heading may appear at most once:

1. Chief Complaint (CC)
2. History of Present Illness (HPI)
3. Review of Systems (ROS)
4. Past Medical History (PMH)
5. Medications
6. Social History (SH)
7. Family History (FH)
8. Physical Exam (PE)
9. Assessment
10. Plan

Transcript:

```
$transcript
```

Generate the clinical note using ## Markdown headers for each included section:''';
  }

  /// Initial clinic visit (establishing care, comprehensive history).
  static String outpatientInitial(String transcript) {
    return '''
You are a medical scribe. Convert the doctor-patient encounter below into a comprehensive initial visit note. This is the patient's first visit with this clinician.

$_groundingRules
- Chief Complaint: synthesize a 1-2 sentence CC capturing the reason for establishing care and the primary concerns.

$_thoroughnessRules
$_styleRules
- Include diagnosis year for PMH/PSH items if mentioned.
- Past Surgical History: list prior surgeries with year if stated.
- Allergies: document with reaction type if stated. Write "No known drug allergies" only if explicitly stated.

Include these sections (each heading at most once; omit section if no info):

1. Chief Complaint (CC)
2. History of Present Illness (HPI)
3. Past Medical History (PMH)
4. Past Surgical History (PSH)
5. Medications
6. Allergies
7. Social History (SH)
8. Family History (FH)
9. Review of Systems (ROS)
10. Physical Exam (PE)
11. Assessment
12. Plan

Transcript:

```
$transcript
```

Generate the initial visit note using ## Markdown headers for each section:''';
  }

  /// Initial ED visit (triage-to-disposition structure).
  static String erInitial(String transcript) {
    return '''
You are an emergency medicine clinician writing an ED note. Convert the ED encounter below into a focused emergency department note.

$_groundingRules
- Chief Complaint: synthesize the presenting complaint in 1-2 sentences.

$_thoroughnessRules
$_styleRules
- ED Course: summarize interventions, workup (labs/imaging/consults), response to treatment. Chronological if the encounter spans time.
- Medical Decision Making: 1-2 sentences on differential considered, how workup ruled in/out, and rationale for disposition.
- Disposition: admit (with location/service), discharge (with instructions), transfer, observation, or other. Include follow-up timing.

Include these sections (each heading at most once; omit section if no info):

1. Chief Complaint (CC)
2. History of Present Illness (HPI)
3. Past Medical History (PMH)
4. Medications
5. Allergies
6. Social History (SH)
7. Physical Exam (PE)
8. ED Course
9. Medical Decision Making (MDM)
10. Assessment
11. Disposition

Transcript:

```
$transcript
```

Generate the ED note using ## Markdown headers for each section:''';
  }

  /// Admission History and Physical (comprehensive H&P).
  static String admissionHp(String transcript) {
    return '''
You are a medical resident writing an admission History and Physical. Convert the admission encounter below into a comprehensive H&P note.

$_groundingRules
- Chief Complaint: synthesize the admission reason in 1-2 sentences.

$_thoroughnessRules
$_styleRules
- Past Surgical History: prior surgeries with year if stated.
- Allergies: with reaction type if stated.
- Physical Exam: document only findings explicitly stated. Organize by system (General, HEENT, CV, Pulmonary, Abdomen, Extremities, Neuro, Skin).
- Admission Labs / Imaging: include only results explicitly stated in the encounter.

Include these sections (each heading at most once; omit section if no info):

1. Chief Complaint (CC)
2. History of Present Illness (HPI)
3. Past Medical History (PMH)
4. Past Surgical History (PSH)
5. Medications
6. Allergies
7. Social History (SH)
8. Family History (FH)
9. Review of Systems (ROS)
10. Physical Exam (PE)
11. Admission Labs / Imaging
12. Assessment
13. Plan

Transcript:

```
$transcript
```

Generate the admission H&P using ## Markdown headers for each section:''';
  }

  /// Inpatient daily SOAP (change-focused progress note).
  static String inpatientSoap(String transcript) {
    return '''
You are a clinician writing a daily progress SOAP note for a hospitalized patient. Convert the brief encounter below into a focused daily SOAP note.

Daily SOAP notes are CHANGE-FOCUSED. Document interval events, updated findings, and plan adjustments. Do NOT re-document static history (PMH/PSH/SH/FH) unless it has changed or the encounter explicitly mentions it.

$_groundingRules

THOROUGHNESS RULES (capture what IS in today's encounter):
- Include every clinically relevant fact stated today. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: vitals, I/Os, medication doses, lab values, time durations.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised (e.g., "denies new chest pain").
- Include TRAJECTORY/CHANGE information: response to treatment since yesterday, dose adjustments made today.

STYLE RULES:
- Subjective: overnight events, interval symptoms, patient-reported concerns. Keep to 1-2 short paragraphs.
- Objective: vitals (if mentioned), I/Os (if mentioned), pertinent exam findings, recent labs/imaging, current medications if changed today.
- Assessment and Plan: combined, organized by numbered active problem. For each problem: one-sentence assessment of the clinical state (improving/stable/worsening with reasoning), then bulleted plan items.
- Use standard clinical abbreviations (HTN, DM, HF, COPD, CKD, AKI, AFib, PE, DVT).
- Skip redaction markers (@@, @@@).
- Medications: only mention if started, stopped, or adjusted today. Name specifically.

Include these sections (each heading at most once):

1. Subjective (S)
2. Objective (O)
3. Assessment and Plan (A/P) -- by numbered problem

Transcript:

```
$transcript
```

Generate the daily SOAP note using ## Markdown headers:''';
  }

  /// Specialty consultation note (focused H&P by specialty).
  static String consultSpecialty(String transcript) {
    return '''
You are a specialty consultant writing a consultation note. Convert the consult encounter below into a focused specialty consultation note.

$_groundingRules
- Reason for Consult: 1 sentence -- the specific question being asked of the specialty service.
- Relevant PMH: conditions the patient HAS or HAD that bear on the specialty question, as explicitly stated. Do not list all conditions.

$_thoroughnessRules

STYLE RULES:
- HPI: focused on findings relevant to the specialty question. Include relevant prior evaluations for this issue.
- Focused Physical Exam: by relevant system only.
- Impression: specialty-specific differential diagnosis and most likely cause.
- Recommendations: numbered list of specific actionable recommendations for the primary team.
- Put living situation, occupation, substance use, relationship/support context in Relevant Social History, not PMH.
- Put family medical and psychiatric history in Relevant Family History, not PMH.
- Use standard clinical abbreviations.
- Skip redaction markers (@@, @@@).

Include these sections (each heading at most once; omit sections with no relevant info):

1. Reason for Consult
2. History of Present Illness (HPI)
3. Relevant Past Medical History
4. Relevant Medications
5. Relevant Social History
6. Relevant Family History
7. Focused Physical Exam
8. Pertinent Labs / Imaging / Studies
9. Impression
10. Recommendations

Transcript:

```
$transcript
```

Generate the consultation note using ## Markdown headers:''';
  }

  // ---------------------------------------------------------------
  // Map-reduce prompts (for transcripts > ~17KB).
  // Stage 1: one chunkNote(...) call per chunk -> N partial notes.
  // Stage 2: one mergeChunks(...) call combining the partials -> final note.
  // ---------------------------------------------------------------

  /// Chunk prompt (stage 1 of map-reduce). No XML tags.
  static String chunkNote({
    required int chunkIdx,
    required int totalChunks,
    required String chunk,
  }) {
    return '''
This is chunk $chunkIdx of $totalChunks of a doctor-patient conversation, in chronological order. Write a partial clinical note using only information observable in THIS chunk.

GROUNDING RULES (do not violate):
- Every factual claim must be supported by this chunk. Do not invent, infer, or assume.
- Past Medical History must reflect conditions the patient HAS or HAD, as explicitly stated in this chunk. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke", "stent placed 2018") from EXCLUDE ("concerned about stroke", "risk of heart attack", "like I had a stroke" (analogy), "afraid of getting cancer" (worry), "rule out infection"). Do not infer past conditions from medications or symptoms.
- Include only medically-relevant content. Drop tangential life details (pets, hobbies, weather).
- Do NOT synthesize Chief Complaint at the chunk level -- that happens in the merge step. Omit the CC section.

THOROUGHNESS RULES (capture what IS in this chunk):
- Include every clinically relevant fact stated in this chunk. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: oxygen flow, blood pressure, medication doses, time durations, lab results and their dates, weights.
- Include PRIOR WORKUP mentioned: prior labs, imaging, specialist visits, procedures performed or ruled out, what those concluded.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised (e.g., "denies chest pain", "ruled out anemia"). Do NOT add negatives that were never discussed.
- Include TRAJECTORY/CHANGE information: symptom evolution, previous vs current doses, what has improved or worsened.

STYLE RULES:
- HPI: one narrative paragraph if relevant info is present. No "Patient reports..." repetition.
- Medications: inline with dose and status. Name specifically -- never "new medication" or "medication for X". For dose changes write before/after explicitly.
- Use clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
- Skip redaction markers (@@, @@@).

Include a section only if this chunk has information for it. Omit Chief Complaint (handled in merge). Each section heading may appear at most once:

1. History of Present Illness (HPI)
2. Review of Systems (ROS)
3. Past Medical History (PMH)
4. Medications
5. Social History (SH)
6. Family History (FH)
7. Physical Exam (PE)
8. Assessment
9. Plan

Transcript chunk:

```
$chunk
```

Generate the partial note using ## Markdown headers:''';
  }

  /// Merge prompt (stage 2 of map-reduce). Uses XML-style section boundaries
  /// which thalamus testing showed are important for multi-input merge
  /// (markdown-only merge dropped specific details like med names).
  /// Takes the partials block formatted by [formatPartialNotesBlock].
  static String mergeChunks({
    required int totalChunks,
    required String partialNotesBlock,
  }) {
    return '''
<task>Merge several partial clinical notes into one coherent, thorough final note. Each partial was written from one chunk of the SAME doctor-patient conversation, in chronological order (partial 1 = earliest, partial $totalChunks = final). Combine them without duplication while preserving every clinically relevant detail from every partial.</task>

<grounding>
- Every factual claim must be supported by at least one partial. Do NOT invent or infer.
- PMH must reflect conditions the patient HAS or HAD, as explicitly stated in at least one partial. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke") from EXCLUDE ("concerned about stroke", "like I had a stroke" (analogy), "afraid of getting cancer" (worry)). Do not infer past conditions from medications or symptoms.
- Drop tangential life details (pets, hobbies, weather) unless they bear on a diagnosis or plan.
</grounding>

<thoroughness>
- PRESERVE every clinically relevant fact from the partials -- do NOT drop details during merging.
- PRESERVE specific numbers (oxygen flow, blood pressure, doses, durations, lab values, dates) exactly as they appear in partials.
- PRESERVE prior workup mentions (prior labs, imaging, specialist visits, procedures).
- PRESERVE pertinent negatives the partials captured.
- PRESERVE trajectory/change information (e.g., "increased from 10mg to 20mg at this visit", "improved since last visit").
</thoroughness>

<chief_complaint>
Synthesize a 1-2 sentence Chief Complaint capturing the visit's primary driver (e.g., "Follow-up for hypertension and medication refills" or "New patient establishing care, managing diabetes and lung nodules"). You MAY synthesize from context across the partials -- a CC does not need to be an explicit quote. Only write "Not documented" if no driver can be inferred from any partial.
</chief_complaint>

<style>
1. HPI: combine into ONE narrative paragraph respecting chronological order. Preserve all specific facts and numbers.
2. Medications: ONE consolidated list, inline with dose and status. Name medications specifically -- never "new medication". Preserve dose changes with before/after.
3. Assessment and Plan: use the most complete version from the later partials (typically end-of-visit content). Numbered Assessment items with brief clinical interpretation.
4. PMH / SH / FH / ROS / PE: deduplicate; do NOT list the same condition or finding twice. Preserve all distinct items from every partial.
5. Use standard clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
6. Each section heading appears at most once in the final note.
</style>

<sections>
Include a section only if at least one partial has information for it. EXCEPTION: always include Chief Complaint.

1. Chief Complaint (CC)
2. History of Present Illness (HPI)
3. Review of Systems (ROS)
4. Past Medical History (PMH)
5. Medications
6. Social History (SH)
7. Family History (FH)
8. Physical Exam (PE)
9. Assessment
10. Plan
</sections>

<partial_notes>
$partialNotesBlock
</partial_notes>

Generate the merged final clinical note using ## Markdown headers:''';
  }

  /// Format a list of partial notes into the block expected by [mergeChunks].
  static String formatPartialNotesBlock(List<String> partials) {
    final buf = StringBuffer();
    final n = partials.length;
    for (var i = 0; i < n; i++) {
      final label = i == 0
          ? 'first'
          : i == n - 1
              ? 'last'
              : 'chunk ${i + 1} of $n';
      buf
        ..writeln('### Partial ${i + 1} of $n ($label)')
        ..writeln(partials[i].trim())
        ..writeln();
    }
    return buf.toString().trimRight();
  }

  // ---------------------------------------------------------------
  // Prior-note merge (combine today's note with earlier notes).
  // Precedence: today wins on conflict; prior persists when today silent.
  // Item-granularity accumulation per thalamus v2 testing.
  // ---------------------------------------------------------------

  /// Prior-note merge prompt. Combines today's generated note with earlier
  /// notes for the same patient, using section-aware accumulation rules.
  /// [priorNotes] should be most-recent-first.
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
Subjective (S): Use TODAY'S subjective entirely. Do not carry forward prior subjective content -- it is historical.

Objective (O): Use TODAY'S objective entirely (vitals, exam findings, labs/imaging for today). Do not carry forward prior vitals or labs as "current."

Assessment & Plan (A/P): ACCUMULATE problems and plan items.
  - Every problem listed in any prior note remains a problem today UNLESS today's note explicitly resolves it (e.g., "pain resolved", "infection cleared").
  - Every plan item from prior notes remains active UNLESS today explicitly stops or replaces it (e.g., "discontinue gabapentin", "switched to oral prednisone").
  - For each problem, use TODAY'S ASSESSMENT (current clinical state) but COMBINE plan items from today + prior. Preserve distinct prior plan items even if today's note is silent about them.
  - Add any new problems or plan items introduced today.

Medications: ACCUMULATE. Carry forward prior medications UNLESS today explicitly stops/changes them. Add today's new additions. If today mentions a medication with an updated dose, use the new dose (note the change: "<Med> <old dose>, changed to <new dose>"). Medications silent today but present in prior are assumed ongoing.

Past Medical History / Past Surgical History / Allergies / Social History / Family History: ACCUMULATE. These are historical and only grow. Never remove an item unless today explicitly corrects a prior error.
</merge_rules_by_section>

<grounding>
- Every claim must be supported by either today's note or a prior note. Do NOT invent or infer.
- PMH must reflect conditions the patient HAS or HAD, as explicitly stated in a note. Do NOT list a condition just because its name appears (distinguish "patient has HTN" from "concerned about HTN"). Do not infer past conditions from medications alone.
- Use standard clinical abbreviations (HTN, DM, HF, CKD, CAD, COPD, GERD, BPH).
- Each section heading at most once in the final output.
</grounding>

<today_note>
${todayNote.trim()}
</today_note>

<prior_notes>
$priorNotesBlock
</prior_notes>

<output_genre>
Use the section set of today's note. If today's note uses SOAP headers (Subjective / Objective / Assessment and Plan), keep SOAP. If today's note uses full H&P headers (CC / HPI / PMH / ...), keep full H&P. Do NOT change the note's genre to match the prior notes.
</output_genre>

Generate the merged complete current-state note using ## Markdown headers:''';
  }

  // ---------------------------------------------------------------
  // Legacy prompts (kept for caller compatibility; will be removed once
  // encounter_screen switches to NoteGenerationService).
  // ---------------------------------------------------------------

  /// Generate updated SOAP from the rounding conversation transcript.
  static String updateSoap(
    String previousNote,
    String conversation, {
    int? hospitalDay,
  }) {
    final dayLabel =
        hospitalDay != null ? ' for Hospital Day #$hospitalDay' : '';

    return '''
PREVIOUS DAY'S SOAP NOTE:
$previousNote

Update this SOAP note$dayLabel based on the rounding conversation below.

STYLE: Terse clinical prose. Standard medical abbreviations (pt, hx, sx, c/o, SOB, N/V, HTN, CHF, etc.). Maximum 1-2 sentences per bullet. No narrative preamble, no hedging, no restating the question.

SUBJECTIVE: Replace entirely with what the patient reports in the conversation.
OBJECTIVE:
- Vitals: Leave blank (write "Vitals: pending").
- Physical exam: Carry forward from the previous note unchanged, unless the conversation mentions new exam findings.
- Labs/imaging: Only include results explicitly stated in the conversation. Do not carry forward old lab values.
- Medications: Carry forward from previous note. Add or remove only if discussed in the conversation.
ASSESSMENT: Carry forward the problem list. Update any problems discussed in the conversation. Do not remove problems that are not discussed.
PLAN: Carry forward plans for each problem. Update only the plans discussed in the conversation.

Do not infer diagnoses from medications. Do not add medical terms not in the conversation or previous note.

ROUNDING CONVERSATION:
$conversation

Updated SOAP Note:''';
  }

  /// Generate initial SOAP from scratch.
  static String initialSoap(
    String admissionNote,
    String conversation, {
    int? hospitalDay,
  }) {
    final dayLabel = hospitalDay != null
        ? ' for Hospital Day #$hospitalDay'
        : ' for the first day';

    return '''
ADMISSION NOTE:
$admissionNote

Write a SOAP note$dayLabel based on the rounding conversation below.

STYLE: Terse clinical prose. Standard medical abbreviations (pt, hx, sx, c/o, SOB, N/V, HTN, CHF, etc.). Maximum 1-2 sentences per bullet. No narrative preamble, no hedging, no restating the question.

SUBJECTIVE: What the patient reports in the conversation.
OBJECTIVE:
- Vitals: Leave blank (write "Vitals: pending").
- Physical exam: Include only findings mentioned in the conversation or admission note.
- Labs/imaging: Only include results explicitly stated in the conversation.
- Medications: Include medications mentioned in the conversation or admission note.
ASSESSMENT: Numbered problem list based on the conversation and admission note.
PLAN: Numbered plan for each problem.

Do not infer diagnoses from medications. Do not add medical terms not in the conversation or admission note.

ROUNDING CONVERSATION:
$conversation

SOAP Note:''';
  }

  /// Edit a SOAP note with a free-text instruction.
  static String editSoap(String note, String command) {
    return '''
You are a medical scribe. Apply this edit to the SOAP note. Output the complete updated SOAP note.

SOAP NOTE:
$note

INSTRUCTION: $command

Updated SOAP Note:''';
  }

  // --- Outpatient (preserved for future use) ---------

  static const _outpatientSections =
      'CC, HPI, ROS, PMH, Medications, Allergies, '
      'Social Hx, Family Hx, PE, Assessment, Plan';

  static String updateOutpatientNote(
      String currentNote, String newConversation) {
    if (currentNote.isEmpty) {
      return '''
Medical scribe. Extract clinical info from this conversation into note sections. More conversation follows.

OUTPUT ONLY sections with information. Exact headers: $_outpatientSections

CRITICAL: Preserve exact laterality (left/right), doses, and numbers from the conversation. Never swap left for right or change stated values.

SECTION RULES:
- HPI: Brief narrative of chief complaint. Other active problems get one line each.
- ROS: Only body systems the doctor ASKED about and patient answered. Do not invent denials for unasked systems.
- PMH: Past medical history only.
- Medications: Current meds with doses. Do NOT put NKDA here.
- Allergies: Drug allergies or NKDA. ONLY section for allergy info.
- Family Hx: Family members' conditions only. Not patient's own history. Omit if none.
- PE: Only exams performed. No referrals, no pending tests, no plan items.
- Assessment: Numbered diagnoses.
- Plan: Numbered. Meds, tests, referrals, counseling, f/u.

STYLE: Terse. Standard abbreviations.

CONVERSATION:
$newConversation

Sections with information:''';
    }

    return '''
Medical scribe. Update note with new conversation info.

OUTPUT ONLY changed sections. Exact headers: $_outpatientSections
Omit unchanged sections.

CRITICAL: Preserve exact laterality (left/right), doses, and numbers.

CURRENT NOTE:
$currentNote

NEW CONVERSATION:
$newConversation

Changed sections only:''';
  }
}
