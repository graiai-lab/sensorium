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
///     with problems nested and plan items beneath them. See
///     [_assessmentPlanRules] for the rationale and the defect it closes.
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
  static const String _groundingRules = '''
GROUNDING RULES (do not violate):
- Every factual claim must be supported by the transcript. Do not invent, infer, or assume.
- Past Medical History must reflect conditions the patient HAS or HAD, as explicitly stated. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke", "stent placed 2018") from EXCLUDE ("concerned about stroke", "risk of heart attack", "like I had a stroke" (analogy), "afraid of getting cancer" (worry), "rule out infection"). Do not infer past conditions from current medications or symptoms.
- HPI contains only medically-relevant content. Drop tangential life details (pets, hobbies, weather) unless they bear on a diagnosis or plan.
- NEVER attach a date, year, or time reference to any event, procedure, diagnosis, or medication unless that date/time is explicitly stated in the transcript. If no date is stated, describe the event WITHOUT one.
- When a spoken value is ambiguous (it could be a year, a lab value, or a dose), preserve it EXACTLY as spoken and do NOT guess which kind of number it is. Writing a clearly-identified value in standard numeric form (e.g. a spoken blood pressure as "152/94") is correct -- but NEVER change the value itself or what kind of number it is.
- Conditions of FAMILY MEMBERS (mother, father, siblings, etc.) NEVER appear in Past Medical History -- they belong ONLY in Family History.
''';

  static const String _thoroughnessRules = '''
THOROUGHNESS RULES (capture what IS in the transcript):
- Include every clinically relevant fact stated in the transcript. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: oxygen flow, blood pressure, medication doses, time durations, lab results and dates, weights.
- Include PRIOR WORKUP mentioned: prior labs, imaging, specialist visits, procedures performed or ruled out.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised. Do NOT add negatives that were never discussed.
- Include TRAJECTORY/CHANGE information: symptom evolution, previous vs current doses, what has improved or worsened.
- NOTHING RAISED IN THE ENCOUNTER IS LEFT OUT. Before finishing, check that the note accounts for every one of these that the encounter actually raised: each active problem; each medication, including ones the patient is NOT taking when that is stated; each test, scan or procedure that is pending, scheduled or was declined; each referral or specialist appointment; each immunisation given, due or refused; each substance use history; and each thing the patient explicitly asked for. An item the encounter raised but the note omits is a worse failure than a note that is longer than you would like. This is a completeness check over what was SAID -- it is never a licence to add anything that was not said.
- A DECISION NOT TO ACT IS A FINDING, AND SO IS A TREATMENT NOT BEING RECEIVED. When the encounter establishes any of the following, record it as explicitly as you would record a positive, with the stated reason where one was given: a medication, test, referral or admission that was considered and decided against, deferred, cancelled or refused; a diagnosis or cause that was raised and then excluded, whether by a result or by the clinician reasoning it out; a prescribed treatment the patient is not actually taking, or monitoring the patient is not doing; and anything blocking care -- a supply that ran out, a procedure held up by another problem, a system the patient cannot use. Write what was ruled out and why alongside what was found, because the next clinician needs to know a path was already closed. This applies ONLY to negatives the encounter actually established -- never write that something was denied, normal, or not present unless it was asked and answered.
''';

  static const String _styleRules = '''
STYLE RULES:
- HPI is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- Medications: list inline with dose and status. Name medications specifically -- never render as "new medication" or "medication for X". For dose changes: "<Med> <dose>, increased/decreased/changed to <new dose> at this visit".
- Use standard clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
- Write spoken-out numbers as numerals in standard clinical notation: "one fifty two over ninety four" -> 152/94, "ten milligrams" -> 10 mg, "three point two" -> 3.2. Never alter the value itself.
- Skip redaction markers (@@, @@@) -- do not include them in prose.
''';

  /// Combined Assessment and Plan structure, shared by every note type.
  ///
  /// Design (user decision 2026-08-03, aligned with the OpenEvidence review):
  /// a single A&P section, never a bare diagnosis list followed by a
  /// disconnected treatment list. Narrative synthesis paragraph first, then
  /// numbered ORGAN SYSTEMS with the problems nested under each and that
  /// system's plan beneath them.
  ///
  /// Rationale, with evidence: the A&P is the most-read section of a note, a
  /// categorized list is the majority physician preference for it, and the
  /// reasoning -- not just the medication list -- is what readers value.
  /// Systems-as-headers with problems nested inside is the hybrid the ICU
  /// card-sort work supports. It also closes a real defect in the split
  /// format: with two parallel lists nothing forces a plan item to belong to
  /// a problem, so take 7 (2026-08-03) started atorvastatin 80 mg in the Plan
  /// while never naming hyperlipidemia in the Assessment. Under this
  /// structure that line has nowhere to live except under a named problem.
  static const String _assessmentPlanRules = '''
ASSESSMENT AND PLAN STRUCTURE (follow exactly -- this is ONE section, never two):
- Open with a SUMMARY PARAGRAPH: 2-4 sentences of narrative synthesis describing who this patient is and their current overall state. It may reference relevant history and active diagnoses, but does NOT go problem-by-problem and does NOT list plan items -- those follow. This paragraph is the orientation a covering clinician reads first.
- Then a NUMBERED LIST organized by ORGAN SYSTEM or clinical domain. Choose from, and name it exactly as: Cardiovascular, Pulmonary, Renal, Neurologic, Gastrointestinal, Hepatobiliary, Endocrine, Infectious Disease, Hematologic, Oncology, Musculoskeletal, Rheumatologic, Dermatologic, ENT / Head and Neck, Ophthalmologic, Dental, Genitourinary, Obstetric / Gynecologic, Psychiatric, Substance Use, Allergy / Immunology, Nutrition, Health Maintenance. This is a menu to pick from, NOT a checklist to work through — a system appears only if this encounter addressed a problem belonging to it, and most notes will use two to five of them. Put each problem under the domain a clinician would actually file it under: a malignancy goes under Oncology (not Infectious Disease), a laryngeal or sinus problem under ENT / Head and Neck, smoking cessation under Substance Use. If a problem genuinely spans two domains, pick the one driving today's management rather than duplicating it.
- Under each numbered system: name the problem or problems belonging to that system with a brief assessment of each (improving / stable / worsening, with the reasoning grounded in the transcript), then the plan items for that system as sub-bullets.
- EVERY plan item must sit under the system whose problem it treats. If you are writing a medication, test, consult, or intervention, the problem it addresses must be named above it. A plan item with no problem to belong to means the problem was omitted -- name the problem.
- Do NOT emit a separate `## Assessment` or `## Plan` heading. There is exactly one `## Assessment and Plan`.
''';

  static const String _sectionSpecificRules = '''
SECTION-SPECIFIC RULES:
- Physical Exam, VITALS: the only vital signs are temperature, blood pressure, heart rate, respiratory rate, oxygen saturation, and weight. Write them on a single `**Vitals:**` line leading the section, ALWAYS in that order, abbreviated T, BP, HR, RR, SpO2 and Wt, each followed by the measured value exactly as the transcript states it, comma-separated. Write ONLY vitals the transcript actually gives a value for. NEVER write a placeholder of any kind in this line -- no question marks, no blanks, no dashes, no bracketed slots. A vital without a stated value is simply absent from the line. Include an individual vital ONLY if the transcript states its measured value; a vital with no stated value is left out of the line entirely -- never written as blank, dashed, or "not documented". If NOT ONE of them has a stated value, there is no `**Vitals:**` line at all. "Blood pressure has been good", "vitals are stable", or "afebrile" are clinician impressions, not measured values -- they never create a Vitals line, and belong in the assessment if they matter. Vitals belong here, never under Data. After vitals, record the exam findings the clinician actually stated (e.g., "lungs clear to auscultation", "abdomen soft non-tender", "no edema"), labelling each with the system it belongs to. Include a system ONLY when a finding for it was stated: a note documenting two systems has exactly two labelled lines. Never write a system label followed by a placeholder, and never work through a list of systems to show which were not examined.
- Data: RESULTED values only -- things that came back from somewhere else. Use named subsections for whichever are present: Labs, Imaging, Micro, I/Os, Lines/Devices. Omit the rest entirely rather than noting their absence. Vitals are NOT data; they belong to the Physical Exam.
''';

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

  /// The always-emit sections for [noteType], phrased for OUTPUT RULES.
  static String _alwaysInclude(NoteType noteType) => switch (noteType) {
    NoteType.consultSpecialty =>
      '`## Reason for Consult` and `## Assessment and Plan`',
    NoteType.inpatientSoap =>
      '`## Interval History` and `## Assessment and Plan`',
    _ => '`## Reason for Visit`',
  };

  /// Note-type-specific guidance for the map-reduce merge step. Without this
  /// a long ED encounter merges into a generic note with no ED Course, MDM,
  /// or Disposition, and a long progress note grows sections it should not
  /// have — the shape depended on transcript LENGTH rather than note type.
  static String _mergeTypeRules(NoteType noteType) => switch (noteType) {
    NoteType.erInitial =>
      '''
- This is an ED note. ED Course summarizes interventions, workup, and response to treatment across the partials, chronologically. Medical Decision Making carries the differential considered and the rationale for disposition, only if a partial articulated one. Disposition states admit / discharge / transfer / observation with follow-up timing.''',
    NoteType.admissionHp =>
      '''
- This is an admission H&P. Preserve the full history across partials -- past medical, surgical, allergies, social, family -- and organize the Physical Exam by system.''',
    NoteType.consultSpecialty =>
      '''
- This is a specialty consultation. Populate each section with what bears on the consult question rather than everything known about the patient. The Assessment and Plan summary paragraph carries the specialty impression; the numbered items carry recommendations addressed TO the primary team.''',
    NoteType.inpatientSoap =>
      '''
- This is a daily progress note: CHANGE-FOCUSED. Document interval events, updated findings, and plan adjustments. Do NOT re-document static history (PMH/PSH/SH/FH) even if a partial mentions it in passing.''',
    NoteType.outpatientInitial =>
      '''
- This is an initial visit establishing care. Preserve the comprehensive history across partials, including surgical history and allergies.''',
    NoteType.outpatientFollowup =>
      '''
- This is a follow-up visit. The history section covers what has happened since the last visit. Sections not discussed today are omitted here rather than invented; they carry forward from the prior note.''',
  };

  /// Common OUTPUT RULES block (the #1 change in v9 — bans placeholder fills).
  static String _outputRules(String alwaysInclude) {
    return '''
OUTPUT RULES (critical -- follow exactly):
- ALWAYS include $alwaysInclude. Synthesize if needed.
- Each section heading appears at most once. Preserve the order above.
''';
  }

  // ---------------------------------------------------------------
  // Six single-pass note-type prompts (for transcripts <= ~17KB).
  // Each returns a fully-formed prompt string ready for createChat.
  // ---------------------------------------------------------------

  /// Outpatient follow-up visit (compact_v9 equivalent).
  /// Most common clinic use case; the default when no explicit type is set.
  static String outpatientFollowup(String transcript) {
    return '''
You are a medical scribe. Convert the doctor-patient conversation below into a thorough, faithful clinical follow-up note.

$_groundingRules
- Reason for Visit EXCEPTION: synthesize a 1-2 sentence reason capturing the visit's primary driver (e.g., "Follow-up for X, Y, and Z"). You MAY synthesize from context -- it does not need to be an explicit quote. Only write "Not documented" if no driver can be inferred.

$_thoroughnessRules
$_styleRules
- Interval History is one narrative paragraph covering what has happened since the last visit. Do NOT repeat "Patient reports..." across sentences.

$_sectionSpecificRules
$_assessmentPlanRules

Available sections (palette -- emit only the ones with actual transcript content):

${_sectionPalette(reason: '## Reason for Visit', history: '## Interval History')}

A follow-up note carries the same sections as any other encounter note. Most of them are usually NOT re-elicited at a follow-up -- they carry forward from the prior note. That is handled elsewhere: if this visit did not discuss PMH, surgeries, allergies, social or family history, OMIT those headings here rather than inventing content for them.

${_outputRules('`## Reason for Visit`')}

EXAMPLE of a note from a longer encounter, showing the level of detail expected when the transcript supports it (transcript not shown):

## Reason for Visit
Follow-up for COPD, atrial fibrillation and chronic kidney disease, with a productive cough for the past ten days.

## Interval History
The cough started about ten days ago and brings up green sputum most mornings; he has not been febrile and has not needed his rescue inhaler more than usual, perhaps twice a day rather than once. He finished a course of prednisone from the walk-in clinic four days ago and thinks it helped a little. He is short of breath climbing the one flight of stairs at home, which is his usual, and has not been worse than that. He has been taking his apixaban twice daily without missing doses and has had no bleeding, no black stools and no unusual bruising. He declined the pneumococcal vaccination when it was offered at the pharmacy, saying he has never had a shot and does not intend to start; this was discussed again today and he declined again. Renal function was checked at the end of last month and he was told it was "about the same", but he does not have the number and it is not yet in the record here.

## Medications
Apixaban 5 mg twice daily. Tiotropium inhaler once daily. Salbutamol inhaler as needed, currently about twice daily. Prednisone — a course from the walk-in clinic, completed four days ago.

## Physical Exam
**Vitals:** BP 142/86, HR 88 irregular, SpO2 94% on room air.
**Respiratory:** Scattered wheeze on auscultation, no crackles.

## Assessment and Plan
A patient with COPD, permanent atrial fibrillation on anticoagulation and chronic kidney disease, presenting with a ten-day productive cough and a modest increase in rescue inhaler use, without fever, hypoxia beyond his baseline or increased exertional limitation. This is most consistent with an exacerbation that has already been partly treated. Anticoagulation is being taken reliably with no bleeding. Renal function is unconfirmed here, which matters because his apixaban dose depends on it.

1. **Respiratory**
   - COPD exacerbation -- ten days of productive cough, rescue inhaler up from once to twice daily, no fever and no change in exertional tolerance; already part-treated with a completed prednisone course.
     - No further steroids and no antibiotic today, as he is improving and afebrile.
     - Continue tiotropium daily and salbutamol as needed.
     - Return if he becomes febrile, more breathless, or needs the rescue inhaler more than four times a day.
2. **Cardiovascular**
   - Atrial fibrillation on apixaban -- rate irregular at 88, no bleeding and no missed doses.
     - Continue apixaban 5 mg twice daily pending the renal result.
3. **Renal**
   - Chronic kidney disease -- last checked at the end of last month elsewhere; the value is not available and the patient does not recall it.
     - Repeat renal function today, and confirm the apixaban dose is correct for it once resulted.
4. **Health Maintenance**
   - Pneumococcal vaccination -- offered previously at the pharmacy and again today, and DECLINED on both occasions.
     - Not given. Will not be re-offered at every visit.

In the example above the Physical Exam records only the systems actually examined, and the Vitals line carries only the values this encounter produced. Note that the vaccination he refused, the steroid course he has already finished, the decision NOT to prescribe an antibiotic, and the lab result that is missing rather than normal all appear -- each was established in the encounter, and a later reader needs each of them.

Transcript:

```
$transcript
```

Generate the clinical note using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Visit is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Initial clinic visit (establishing care, comprehensive history).
  static String outpatientInitial(String transcript) {
    return '''
You are a medical scribe. Convert the doctor-patient encounter below into a comprehensive initial visit note. This is the patient's first visit with this clinician.

$_groundingRules
- Reason for Visit: synthesize a 1-2 sentence reason capturing why the patient is establishing care and the primary concerns.

$_thoroughnessRules
$_styleRules
- History of Present Illness is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- Include diagnosis year for PMH/PSH items if mentioned.
- Past Surgical History: list prior surgeries with year if stated.
- Allergies: document with reaction type if stated. Write "No known drug allergies" ONLY if explicitly stated.

$_sectionSpecificRules
$_assessmentPlanRules

Available sections (palette -- emit only the ones with actual transcript content):

${_sectionPalette(reason: '## Reason for Visit', history: '## History of Present Illness (HPI)')}

${_outputRules('`## Reason for Visit`')}

EXAMPLE of a correctly-short note from a brief new-patient encounter (transcript not shown):

## Reason for Visit
New-patient visit to establish care. Patient requests evaluation for chronic back pain.

## History of Present Illness (HPI)
The patient has had low back pain for approximately eight years. Pain is worse with prolonged sitting and improves with walking. Managed with over-the-counter naproxen as needed.

## Past Medical History (PMH)
Chronic low back pain.

## Medications
Naproxen 220mg PRN.

## Assessment and Plan
A patient new to this practice, establishing care for long-standing mechanical low back pain that has been self-managed without formal evaluation. The pattern is positional and has been stable for years, with no red-flag features raised today.

1. **Musculoskeletal**
   - Chronic mechanical low back pain -- stable over eight years, worse with prolonged sitting, better with walking.
     - Continue naproxen 220mg PRN.
     - Referral to physical therapy.
     - Return in 3 months, sooner if symptoms worsen.

Sections NOT emitted in the example (PSH, Allergies, SH, FH, ROS, Physical Exam, Data) would have been empty or a placeholder -- so they are omitted entirely. Your note should do the same.

Transcript:

```
$transcript
```

Generate the initial visit note using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Visit is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Initial ED visit (triage-to-disposition structure).
  static String erInitial(String transcript) {
    return '''
You are an emergency medicine clinician writing an ED note. Convert the ED encounter below into a focused emergency department note.

$_groundingRules
- Reason for Visit: synthesize the presenting problem in 1-2 sentences.
- Social History: only if relevant to the presentation (e.g., tobacco/alcohol use for a chest pain patient).

$_thoroughnessRules
$_styleRules
- History of Present Illness is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- ED Course: summarize interventions, workup (labs/imaging/consults), response to treatment. Chronological if the encounter spans time.
- Medical Decision Making (MDM): 1-2 sentences on differential considered, how workup ruled in/out, and rationale for disposition. Emit only if the clinician articulated a differential or rationale beyond what is in the Assessment and Plan.
- Disposition: admit (with location/service), discharge (with instructions), transfer, observation, or other. Include follow-up timing.

$_sectionSpecificRules
$_assessmentPlanRules

Available sections (palette -- emit only the ones with actual transcript content):

${_sectionPalette(reason: '## Reason for Visit', history: '## History of Present Illness (HPI)', beforeAssessment: const ['## ED Course', '## Medical Decision Making (MDM)'], afterAssessment: const ['## Disposition'])}

${_outputRules('`## Reason for Visit`')}

EXAMPLE of a correctly-short ED note from a brief encounter (transcript not shown):

## Reason for Visit
Right ankle injury after a fall while walking on uneven pavement.

## History of Present Illness (HPI)
The patient rolled the right ankle inversion-style while walking home approximately one hour prior. Able to ambulate with pain. Denies numbness, tingling, or other injuries.

## Physical Exam
**Extremities:** Right ankle with mild lateral swelling, tender over the ATFL, no bony tenderness, intact distal neurovascular status.

## Assessment and Plan
An otherwise well patient with an isolated inversion injury of the right ankle, ambulatory, with an exam localizing to the lateral ligaments and no findings suggesting fracture.

1. **Musculoskeletal**
   - Right lateral ankle sprain, grade I -- no bony tenderness, distal neurovascular status intact.
     - RICE instructions.
     - Ibuprofen PRN.
     - Crutches as needed.

## Disposition
Discharge home. Follow up with primary care if not improved in one week.

Sections NOT emitted in the example (PMH, Medications, Allergies, SH, Data, ED Course, MDM) were not addressed by the encounter, so they are omitted entirely. Your note should do the same. Note also that the Physical Exam has NO `**Vitals:**` line -- no vital sign was measured in this encounter, so the label simply does not appear. One system was examined, so there is exactly one labelled line.

Transcript:

```
$transcript
```

Generate the ED note using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Visit is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Admission History and Physical (comprehensive H&P note).
  static String admissionHp(String transcript) {
    return '''
You are a medical resident writing an admission History and Physical. Convert the admission encounter below into a comprehensive H&P note.

$_groundingRules
- Reason for Visit: synthesize the admission reason in 1-2 sentences.

$_thoroughnessRules
$_styleRules
- History of Present Illness is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- Past Surgical History: prior surgeries with year if stated.
- Allergies: with reaction type if stated.

$_sectionSpecificRules
$_assessmentPlanRules

Available sections (palette -- emit only the ones with actual transcript content):

${_sectionPalette(reason: '## Reason for Visit', history: '## History of Present Illness (HPI)')}

${_outputRules('`## Reason for Visit`')}

EXAMPLE of a correctly-short admission H&P from a brief admit encounter (transcript not shown):

## Reason for Visit
Admission for intravenous antibiotics for cellulitis of the right lower extremity.

## History of Present Illness (HPI)
The patient presented with a three-day history of progressive redness, warmth, and swelling of the right lower extremity, not improved on oral cephalexin started two days ago by the primary care clinician. No fever at home; denies trauma or insect bite.

## Past Medical History (PMH)
Type 2 diabetes mellitus.

## Medications
Cephalexin 500mg QID (started two days ago).

## Physical Exam
**Vitals:** T 37.8, BP 128/76, HR 92, RR 16, SpO2 98% on room air.
**Extremities:** Right lower extremity with erythema extending from mid-shin to knee, warm, tender, no fluctuance, intact distal pulses.

## Assessment and Plan
A patient with type 2 diabetes admitted with a progressive right lower extremity cellulitis that has failed two days of oral cephalexin. Afebrile and hemodynamically stable on arrival, with no fluctuance to suggest abscess and intact distal perfusion, so this is a straightforward admission for parenteral therapy with diabetes management alongside.

1. **Infectious Disease**
   - Cellulitis of the right lower extremity -- progressive despite oral therapy, no abscess on exam.
     - Admit to medicine.
     - IV cefazolin.
     - Mark the erythema border and reassess in 24 hours.
2. **Endocrine**
   - Type 2 diabetes mellitus -- home regimen interrupted by admission.
     - Hold home regimen while NPO for procedures.
     - Sliding-scale insulin.

Sections NOT emitted in the example (PSH, Allergies, SH, FH, ROS) were not addressed, so they are omitted entirely. Your note should do the same. Note that the exam shows only the two things the encounter actually documented -- vitals and one extremity finding. A STATED vital sign always leads the Physical Exam and is never filed under Data; vitals that were never stated simply produce no Vitals line.

Transcript:

```
$transcript
```

Generate the admission H&P using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Visit is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Inpatient daily SOAP (change-focused progress note).
  static String inpatientSoap(String transcript) {
    return '''
You are a clinician writing a daily progress note for a hospitalized patient. Convert the brief encounter below into a focused daily progress note.

Daily progress notes are CHANGE-FOCUSED. Document interval events, updated findings, and plan adjustments. Do NOT re-document static history (PMH/PSH/SH/FH) unless it has changed or the encounter explicitly mentions it.

$_groundingRules

THOROUGHNESS RULES (capture what IS in today's encounter):
- Include every clinically relevant fact stated today. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: vitals, I/Os, medication doses, lab values, time durations.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised (e.g., "denies new chest pain").
- Include TRAJECTORY/CHANGE information: response to treatment since yesterday, dose adjustments made today.
- NOTHING RAISED IN THE ENCOUNTER IS LEFT OUT. Before finishing, check that the note accounts for every one of these that the encounter actually raised: each active problem; each medication, including ones the patient is NOT taking when that is stated; each test, scan or procedure that is pending, scheduled or was declined; each referral or specialist appointment; each immunisation given, due or refused; each substance use history; and each thing the patient explicitly asked for. An item the encounter raised but the note omits is a worse failure than a note that is longer than you would like. This is a completeness check over what was SAID -- it is never a licence to add anything that was not said.
- A DECISION NOT TO ACT IS A FINDING, AND SO IS A TREATMENT NOT BEING RECEIVED. When the encounter establishes any of the following, record it as explicitly as you would record a positive, with the stated reason where one was given: a medication, test, referral or admission that was considered and decided against, deferred, cancelled or refused; a diagnosis or cause that was raised and then excluded, whether by a result or by the clinician reasoning it out; a prescribed treatment the patient is not actually taking, or monitoring the patient is not doing; and anything blocking care -- a supply that ran out, a procedure held up by another problem, a system the patient cannot use. Write what was ruled out and why alongside what was found, because the next clinician needs to know a path was already closed. This applies ONLY to negatives the encounter actually established -- never write that something was denied, normal, or not present unless it was asked and answered.

STYLE RULES:
- Interval History: overnight events, interval symptoms, patient-reported concerns since the last note. Keep to 1-2 short paragraphs.
- Physical Exam: today's pertinent exam findings, by system.
- Physical Exam: if today's vitals were stated, they lead the section on a `**Vitals:**` line (never under Data); if none were stated, no Vitals line appears. Then today's stated exam findings, each labelled with its system -- only systems actually examined today.
- Data: today's RESULTED values under named subsections -- Labs, Imaging, Micro, I/Os, Lines/Devices -- omitting any not mentioned.
- Use standard clinical abbreviations (HTN, DM, HF, COPD, CKD, AKI, AFib, PE, DVT).
- Skip redaction markers (@@, @@@).
- Medications: only mention if started, stopped, or adjusted today. Name specifically.

$_assessmentPlanRules

Available sections (palette -- emit only the ones with actual transcript content):

## Interval History
## Physical Exam
## Data
## Assessment and Plan

${_outputRules('`## Interval History` and `## Assessment and Plan`')}

EXAMPLE of a correctly-short daily progress note from a brief encounter (transcript not shown):

## Interval History
Overnight uneventful. Patient reports improved shortness of breath, ambulated in hallway this morning without difficulty. Denies chest pain or new symptoms.

## Assessment and Plan
A patient admitted with an acute heart failure exacerbation, now several days into IV diuresis and moving in the right direction -- symptoms and exertional tolerance are both better, with renal function holding steady.

1. **Cardiovascular**
   - Acute heart failure exacerbation -- improving on IV diuresis, now ambulating without dyspnea.
     - Continue IV furosemide 40mg BID.
     - Transition to oral tomorrow if trajectory holds.
     - Monitor daily weights and I/Os.
2. **Renal**
   - Chronic kidney disease -- stable, no change with diuresis to date.
     - Continue to monitor creatinine.

The example omits `## Physical Exam` and `## Data` because the encounter did not include vitals, exam findings, I/Os, or results today. Your note should do the same -- omit any section that lacks transcript content.

Transcript:

```
$transcript
```

Generate the daily progress note using ## Markdown headers. Emit ONLY sections with actual transcript content (Interval History and Assessment and Plan are always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Specialty consultation note (focused H&P by specialty).
  static String consultSpecialty(String transcript) {
    return '''
You are a specialty consultant writing a consultation note. Convert the consult encounter below into a focused specialty consultation note.

$_groundingRules
- Reason for Consult: 1 sentence -- the specific question being asked of the specialty service.
- Past Medical History: conditions the patient HAS or HAD that bear on the specialty question, as explicitly stated. Do not list all conditions.
- Medications: only those relevant to the specialty evaluation.
- Allergies: any allergy stated in the encounter, with reaction type if given. A consult recommends drugs, so a stated allergy is never omitted.
- Physical Exam: by relevant system only.

$_thoroughnessRules
- Include PRIOR WORKUP relevant to the consult question: prior labs, imaging, specialist visits, procedures performed or ruled out.

$_styleRules
- HPI: focused on findings relevant to the specialty question, as one narrative paragraph. Include relevant prior evaluations for this issue.
- Put living situation, occupation, substance use, relationship/support context in Social History, not PMH.
- Put family medical and psychiatric history in Family History, not PMH.

SECTION-SPECIFIC RULES:
- Physical Exam: emit ONLY if the consultant stated actual findings relevant to the specialty question. Do NOT emit because an exam was attempted without findings.
- Data: RESULTED values relevant to the consult question, under named subsections (Labs, Imaging, Micro) -- omit those not mentioned. Vitals are not data; they lead the Physical Exam.

$_assessmentPlanRules
- CONSULT VARIANT: the summary paragraph carries the specialty impression -- the differential considered and the most likely cause. The numbered items carry the recommendations for the primary team, organized by system exactly as above. Recommendations are addressed TO the primary team; state them as specific actionable items, not as orders you are placing.

Available sections (palette -- emit only the ones with actual transcript content):

${_sectionPalette(reason: '## Reason for Consult', history: '## History of Present Illness (HPI)')}

A consult carries the same sections as any other encounter note; what differs is SCOPE, not structure. Populate each section with what bears on the consult question rather than everything known about the patient -- but use these headings, not "Relevant ..." variants of them.

${_outputRules('`## Reason for Consult` and `## Assessment and Plan`')}

EXAMPLE of a correctly-short consult note from a brief encounter (transcript not shown):

## Reason for Consult
Cardiology consultation requested for new-onset atrial fibrillation with rapid ventricular response in a patient admitted for community-acquired pneumonia.

## History of Present Illness (HPI)
The patient has been in atrial fibrillation since admission two days ago, with ventricular rates in the 130s-140s despite initial IV metoprolol. Reports occasional palpitations but denies chest pain, syncope, or worsening dyspnea beyond baseline pneumonia symptoms.

## Past Medical History (PMH)
Hypertension. Type 2 diabetes mellitus.

## Medications
Metoprolol IV (titrated during admission).

## Allergies
Penicillin -- rash.

## Data
**Labs:** TSH normal. Electrolytes within normal limits.
**Imaging:** Echocardiogram pending.

## Assessment and Plan
Likely new-onset atrial fibrillation triggered by acute infection, with rate control incompletely achieved on IV metoprolol. The rhythm disturbance appears secondary rather than primary, so the priority is adequate rate control and stroke-risk assessment while the pneumonia is treated, with structural assessment to follow.

1. **Cardiovascular**
   - New-onset atrial fibrillation with rapid ventricular response -- rates persistently 130s-140s despite IV metoprolol, likely triggered by acute infection.
     - Transition to oral metoprolol 50mg BID; titrate as tolerated.
     - Obtain TTE to assess structural heart disease.
     - Consider anticoagulation once CHADS-VASc is calculated (likely >=2).
     - Reassess rhythm after pneumonia treatment is complete.

Sections NOT emitted (PSH, Social History, Family History, ROS, Physical Exam) were not discussed relative to the consult question. Your note should do the same -- include only sections that have transcript content relevant to the consult.

Transcript:

```
$transcript
```

Generate the consultation note using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Consult and Assessment and Plan are always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  // ---------------------------------------------------------------
  // Map-reduce prompts (for transcripts > ~17KB).
  // Stage 1: one chunkNote(...) call per chunk -> N partial notes.
  // Stage 2: one mergeChunks(...) call combining the partials -> final note.
  // ---------------------------------------------------------------

  /// Chunk prompt (stage 1 of map-reduce). No XML tags.
  ///
  /// [noteType] carries the note's shape into the chunk step. Before
  /// 2026-08-03 both map-reduce stages used one fixed palette, so any
  /// transcript over the single-pass threshold silently came out
  /// follow-up-shaped regardless of the type the clinician selected.
  static String chunkNote({
    required int chunkIdx,
    required int totalChunks,
    required String chunk,
    NoteType noteType = NoteType.outpatientFollowup,
  }) {
    return '''
This is chunk $chunkIdx of $totalChunks of a doctor-patient conversation, in chronological order. Write a partial clinical note using only information observable in THIS chunk.

GROUNDING RULES (do not violate):
- Every factual claim must be supported by this chunk. Do not invent, infer, or assume.
- Past Medical History must reflect conditions the patient HAS or HAD, as explicitly stated in this chunk. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke", "stent placed 2018") from EXCLUDE ("concerned about stroke", "risk of heart attack", "like I had a stroke" (analogy), "afraid of getting cancer" (worry), "rule out infection"). Do not infer past conditions from medications or symptoms.
- Include only medically-relevant content. Drop tangential life details (pets, hobbies, weather).
- NEVER attach a date, year, or time reference to any event, procedure, diagnosis, or medication unless that date/time is explicitly stated in this chunk. If no date is stated, describe the event WITHOUT one.
- When a spoken value is ambiguous (it could be a year, a lab value, or a dose), preserve it EXACTLY as spoken and do NOT guess which kind of number it is. Writing a clearly-identified value in standard numeric form (e.g. a spoken blood pressure as "152/94") is correct -- but NEVER change the value itself or what kind of number it is.
- Conditions of FAMILY MEMBERS (mother, father, siblings, etc.) NEVER appear in Past Medical History -- they belong ONLY in Family History.
${_reasonHeading(noteType) == null ? '' : '- Do NOT synthesize the encounter-reason section at the chunk level -- that happens in the merge step. Omit it.'}

THOROUGHNESS RULES (capture what IS in this chunk):
- Include every clinically relevant fact stated in this chunk. Do not summarize away specific details.
- Include specific NUMBERS and VALUES when stated: oxygen flow, blood pressure, medication doses, time durations, lab results and their dates, weights.
- Include PRIOR WORKUP mentioned: prior labs, imaging, specialist visits, procedures performed or ruled out, what those concluded.
- Include PERTINENT NEGATIVES the patient or clinician explicitly raised (e.g., "denies chest pain", "ruled out anemia"). Do NOT add negatives that were never discussed.
- Include TRAJECTORY/CHANGE information: symptom evolution, previous vs current doses, what has improved or worsened.
- NOTHING RAISED IN THE ENCOUNTER IS LEFT OUT. Before finishing, check that the note accounts for every one of these that the encounter actually raised: each active problem; each medication, including ones the patient is NOT taking when that is stated; each test, scan or procedure that is pending, scheduled or was declined; each referral or specialist appointment; each immunisation given, due or refused; each substance use history; and each thing the patient explicitly asked for. An item the encounter raised but the note omits is a worse failure than a note that is longer than you would like. This is a completeness check over what was SAID -- it is never a licence to add anything that was not said.
- A DECISION NOT TO ACT IS A FINDING, AND SO IS A TREATMENT NOT BEING RECEIVED. When the encounter establishes any of the following, record it as explicitly as you would record a positive, with the stated reason where one was given: a medication, test, referral or admission that was considered and decided against, deferred, cancelled or refused; a diagnosis or cause that was raised and then excluded, whether by a result or by the clinician reasoning it out; a prescribed treatment the patient is not actually taking, or monitoring the patient is not doing; and anything blocking care -- a supply that ran out, a procedure held up by another problem, a system the patient cannot use. Write what was ruled out and why alongside what was found, because the next clinician needs to know a path was already closed. This applies ONLY to negatives the encounter actually established -- never write that something was denied, normal, or not present unless it was asked and answered.

STYLE RULES:
- HPI: one narrative paragraph if relevant info is present. No "Patient reports..." repetition.
- Medications: inline with dose and status. Name specifically -- never "new medication" or "medication for X". For dose changes write before/after explicitly.
- Use clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
- Write spoken-out numbers as numerals in standard clinical notation: "one fifty two over ninety four" -> 152/94, "ten milligrams" -> 10 mg. Never alter the value itself.
- Skip redaction markers (@@, @@@).

Available sections (palette -- emit only the ones with content from this chunk${_reasonHeading(noteType) == null ? '' : '; omit the encounter-reason heading entirely, it is synthesized in the merge step'}):

${paletteFor(noteType, forChunk: true)}

Chunk-level note on the last two: put any stated VITALS on a `**Vitals:**` line leading `## Physical Exam` (never under Data; no Vitals line at all if this chunk states none), put resulted values (labs, imaging, micro) under `## Data` with named subsections, and keep any assessment or plan content from this chunk together under `## Assessment and Plan` -- never as separate Assessment and Plan headings. A chunk often contains plan fragments with no stated problem; record them as stated and let the merge step attach them.

OUTPUT RULES (critical -- follow exactly):
${_reasonHeading(noteType) == null ? '- Emit the sections above that this chunk has content for. There is no encounter-reason section in this note type -- do not omit a section because you expect the merge step to synthesize it.' : '- OMIT the encounter-reason section entirely (it is synthesized by the merge step).'}
- A short chunk may produce only 1-2 headings -- that is fine. Do not pad with empty sections.
- Each section heading appears at most once. Preserve the order above.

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
    NoteType noteType = NoteType.outpatientFollowup,
  }) {
    return '''
<task>Merge several partial clinical notes into one coherent, thorough final note. Each partial was written from one chunk of the SAME doctor-patient conversation, in chronological order (partial 1 = earliest, partial $totalChunks = final). Combine them without duplication while preserving every clinically relevant detail from every partial.</task>

<grounding>
- Every factual claim must be supported by at least one partial. Do NOT invent or infer.
- PMH must reflect conditions the patient HAS or HAD, as explicitly stated in at least one partial. Do NOT list a condition just because its name appears. Distinguish INCLUDE ("patient has HTN", "history of MI", "prior stroke") from EXCLUDE ("concerned about stroke", "like I had a stroke" (analogy), "afraid of getting cancer" (worry)). Do not infer past conditions from medications or symptoms.
- Drop tangential life details (pets, hobbies, weather) unless they bear on a diagnosis or plan.
- NEVER attach a date, year, or time reference to any event, procedure, diagnosis, or medication unless that date/time appears in a partial. If no date is stated, describe the event WITHOUT one.
- When a value in a partial is ambiguous (it could be a year, a lab value, or a dose), preserve it EXACTLY and do NOT guess which kind of number it is. Writing a clearly-identified value in standard numeric form (e.g. a blood pressure as "152/94") is correct -- but NEVER change the value itself or what kind of number it is.
- Conditions of FAMILY MEMBERS (mother, father, siblings, etc.) NEVER appear in Past Medical History -- they belong ONLY in Family History.
</grounding>

<thoroughness>
- PRESERVE every clinically relevant fact from the partials -- do NOT drop details during merging.
- PRESERVE specific numbers (oxygen flow, blood pressure, doses, durations, lab values, dates) exactly as they appear in partials.
- PRESERVE prior workup mentions (prior labs, imaging, specialist visits, procedures).
- PRESERVE pertinent negatives the partials captured.
- PRESERVE trajectory/change information (e.g., "increased from 10mg to 20mg at this visit", "improved since last visit").
</thoroughness>

${_reasonHeading(noteType) == null ? '' : '''
<encounter_reason>
Synthesize a 1-2 sentence `${_reasonHeading(noteType)}` capturing the encounter's primary driver (e.g., "Follow-up for hypertension and medication refills", "Admission for IV antibiotics for cellulitis", "Cardiology consultation for new-onset atrial fibrillation"). You MAY synthesize from context across the partials -- it does not need to be an explicit quote. If no single driver stands out, describe what the encounter actually covered -- never write a placeholder.
</encounter_reason>

'''}<note_type>
${_mergeTypeRules(noteType)}
</note_type>

<style>
1. ${_historyHeading(noteType).replaceAll('## ', '')}: combine into ONE narrative paragraph respecting chronological order. Preserve all specific facts and numbers.
2. Medications: ONE consolidated list, inline with dose and status. Name medications specifically -- never "new medication". Preserve dose changes with before/after.
3. Assessment and Plan: ONE section, never a separate Assessment and Plan. Open with a 2-4 sentence narrative summary of the patient's overall state, then a numbered list organized by ORGAN SYSTEM, with each system's problems named and assessed and that system's plan items as sub-bullets beneath them. Use the most complete content from the later partials (typically end-of-visit). EVERY plan item must sit under the problem it treats -- if a partial recorded a plan fragment with no stated problem, name the problem it belongs to from the partials rather than leaving it orphaned.
4. Physical Exam / Data: vitals stated in ANY partial lead the Physical Exam on a `**Vitals:**` line and are never moved to Data; if no partial states a vital sign, there is no Vitals line. Consolidate resulted values from all partials under named Data subsections (Labs, Imaging, Micro, I/Os, Lines/Devices). Only label systems and subsections that have content.
5. ${noteType == NoteType.inpatientSoap ? 'Physical Exam' : 'PMH / SH / FH / ROS / Physical Exam'}: deduplicate; do NOT list the same condition or finding twice. Preserve all distinct items from every partial.
6. Use standard clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
7. Each section heading appears at most once in the final note.
</style>

<sections>
Available sections (palette -- emit only the ones with content in at least one partial):

${paletteFor(noteType)}
</sections>

<output_rules>
- ALWAYS include ${_alwaysInclude(noteType)}${_reasonHeading(noteType) == null ? '' : ', synthesizing the encounter reason from the partials'}.
- Each section heading at most once. Preserve the order above.
</output_rules>

<partial_notes>
$partialNotesBlock
</partial_notes>

Generate the merged final clinical note using ## Markdown headers. Emit ONLY sections with content from the partials (the always-include sections above are emitted regardless). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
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
  // Standalone edit (unchanged from prior architecture; used when the user
  // types a free-text edit instruction against an existing note).
  // ---------------------------------------------------------------

  /// Edit a clinical note with a free-text instruction. Returns the complete
  /// updated note.
  static String editSoap(String note, String command) {
    return '''
You are a medical scribe. Apply this edit to the clinical note. Output the complete updated note.

NOTE:
$note

INSTRUCTION: $command

Updated Note:''';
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

  static String spotWeld({
    required String priorNote,
    required String dictation,
  }) {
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

<prior_note>
${priorNote.trim()}
</prior_note>

<dictation>
${dictation.trim()}
</dictation>

Output the complete edited note using the same section headers and formatting as the prior note. Do NOT output a diff, change list, commentary, or summary -- output the full note with the changes applied.''';
  }
}
