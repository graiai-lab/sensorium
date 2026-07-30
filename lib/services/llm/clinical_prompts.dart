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
''';

  static const String _styleRules = '''
STYLE RULES:
- HPI is one narrative paragraph. Do NOT repeat "Patient reports..." across sentences.
- Medications: list inline with dose and status. Name medications specifically -- never render as "new medication" or "medication for X". For dose changes: "<Med> <dose>, increased/decreased/changed to <new dose> at this visit".
- Use standard clinical abbreviations (HTN, DM, HF, GERD, BPH, COPD).
- Write spoken-out numbers as numerals in standard clinical notation: "one fifty two over ninety four" -> 152/94, "ten milligrams" -> 10 mg, "three point two" -> 3.2. Never alter the value itself.
- Assessment: numbered items, each with a brief clinical interpretation grounded in the transcript.
- Skip redaction markers (@@, @@@) -- do not include them in prose.
''';

  static const String _sectionSpecificRules = '''
SECTION-SPECIFIC RULES:
- Physical Exam (PE): emit ONLY if the clinician stated actual findings (e.g., "lungs clear to auscultation", "abdomen soft non-tender", "no edema", "regular rate and rhythm"). Do NOT emit PE because the clinician merely offered/attempted an exam without documenting findings (e.g., "let me feel your pulse", "let me listen" with no stated finding).
- Review of Systems (ROS): emit ONLY if the clinician or patient explicitly discussed symptoms by system. Do NOT list body systems just to fill the section. Include each system only with its stated content.
''';

  /// Common OUTPUT RULES block (the #1 change in v9 — bans placeholder fills).
  static String _outputRules(String alwaysInclude) {
    return '''
OUTPUT RULES (critical -- follow exactly):
- ALWAYS include $alwaysInclude. Synthesize if needed.
- For EVERY other section listed above: OMIT THE HEADING ENTIRELY if the transcript has no information for that section. Do not write an empty heading. Do not write a heading followed by a placeholder.
- NEVER write "Not documented", "None discussed", "None reported", "N/A", "Unremarkable", "Not assessed", "Not applicable", "Not performed", or any similar placeholder as the content of a section -- if that is all you would write, OMIT THE HEADING instead.
- NEVER list body systems, subtopics, or categories inside a section just to mark them "Not documented" (e.g., do NOT write "Integumentary: Not documented" inside ROS). Only list subtopics with actual stated content.
- Only emit a section because the transcript supports it, never because it appears on the list above.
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
- Chief Complaint EXCEPTION: synthesize a 1-2 sentence CC capturing the visit's primary driver (e.g., "Follow-up for X, Y, and Z"). You MAY synthesize from context -- it does not need to be an explicit quote. Only write "Not documented" if no driver can be inferred.

$_thoroughnessRules
$_styleRules
$_sectionSpecificRules

Available sections (palette -- emit only the ones with actual transcript content):

## Chief Complaint (CC)
## History of Present Illness (HPI)
## Review of Systems (ROS)
## Past Medical History (PMH)
## Medications
## Social History (SH)
## Family History (FH)
## Physical Exam (PE)
## Assessment
## Plan

${_outputRules('`## Chief Complaint (CC)`')}

EXAMPLE of a correctly-short note from a brief encounter (transcript not shown):

## Chief Complaint (CC)
Follow-up for hypertension and stable knee pain.

## History of Present Illness (HPI)
Blood pressure has been running in the 130s-140s at home on Lisinopril 20mg daily. Right knee pain is unchanged from prior visits and managed with over-the-counter ibuprofen as needed.

## Medications
Lisinopril 20mg daily.

## Assessment
1. Hypertension -- reasonably controlled on current regimen.
2. Chronic right knee pain -- stable.

## Plan
Continue Lisinopril. Recheck BP in 3 months. Continue ibuprofen PRN for knee pain.

In the example above there is NO Review of Systems, Past Medical History, Social History, Family History, or Physical Exam heading -- the encounter did not cover those, so they are OMITTED ENTIRELY rather than emitted with a placeholder. Your note should do the same: include only sections with transcript content.

Transcript:

```
$transcript
```

Generate the clinical note using ## Markdown headers. Emit ONLY sections with actual transcript content (CC is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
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
- Allergies: document with reaction type if stated. Write "No known drug allergies" ONLY if explicitly stated.

$_sectionSpecificRules

Available sections (palette -- emit only the ones with actual transcript content):

## Chief Complaint (CC)
## History of Present Illness (HPI)
## Past Medical History (PMH)
## Past Surgical History (PSH)
## Medications
## Allergies
## Social History (SH)
## Family History (FH)
## Review of Systems (ROS)
## Physical Exam (PE)
## Assessment
## Plan

${_outputRules('`## Chief Complaint (CC)`')}

EXAMPLE of a correctly-short note from a brief new-patient encounter (transcript not shown):

## Chief Complaint (CC)
New-patient visit to establish care. Patient requests evaluation for chronic back pain.

## History of Present Illness (HPI)
The patient has had low back pain for approximately eight years. Pain is worse with prolonged sitting and improves with walking. Managed with over-the-counter naproxen as needed.

## Past Medical History (PMH)
Chronic low back pain.

## Medications
Naproxen 220mg PRN.

## Assessment
1. Chronic mechanical low back pain.

## Plan
Continue naproxen as needed. Physical therapy referral. Return in 3 months or sooner if symptoms worsen.

Sections NOT emitted in the example (PSH, Allergies, SH, FH, ROS, PE) would have been empty or a placeholder -- so they are omitted entirely. Your note should do the same.

Transcript:

```
$transcript
```

Generate the initial visit note using ## Markdown headers. Emit ONLY sections with actual transcript content (CC is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Initial ED visit (triage-to-disposition structure).
  static String erInitial(String transcript) {
    return '''
You are an emergency medicine clinician writing an ED note. Convert the ED encounter below into a focused emergency department note.

$_groundingRules
- Chief Complaint: synthesize the presenting complaint in 1-2 sentences.
- Social History: only if relevant to the presentation (e.g., tobacco/alcohol use for a chest pain patient).

$_thoroughnessRules
$_styleRules
- ED Course: summarize interventions, workup (labs/imaging/consults), response to treatment. Chronological if the encounter spans time.
- Medical Decision Making (MDM): 1-2 sentences on differential considered, how workup ruled in/out, and rationale for disposition. Emit only if the clinician articulated a differential or rationale beyond what is in Assessment.
- Disposition: admit (with location/service), discharge (with instructions), transfer, observation, or other. Include follow-up timing.

$_sectionSpecificRules

Available sections (palette -- emit only the ones with actual transcript content):

## Chief Complaint (CC)
## History of Present Illness (HPI)
## Past Medical History (PMH)
## Medications
## Allergies
## Social History (SH)
## Physical Exam (PE)
## ED Course
## Medical Decision Making (MDM)
## Assessment
## Disposition

${_outputRules('`## Chief Complaint (CC)`')}

EXAMPLE of a correctly-short ED note from a brief encounter (transcript not shown):

## Chief Complaint (CC)
Right ankle injury after a fall while walking on uneven pavement.

## History of Present Illness (HPI)
The patient rolled the right ankle inversion-style while walking home approximately one hour prior. Able to ambulate with pain. Denies numbness, tingling, or other injuries.

## Physical Exam (PE)
Right ankle with mild lateral swelling, tender over the ATFL, no bony tenderness, intact distal neurovascular status.

## Assessment
1. Right lateral ankle sprain, grade I.

## Disposition
Discharge home. RICE instructions, ibuprofen PRN, crutches as needed. Follow up with primary care if not improved in one week.

Sections NOT emitted in the example (PMH, Medications, Allergies, SH, ED Course, MDM) were not addressed by the encounter, so they are omitted entirely. Your note should do the same.

Transcript:

```
$transcript
```

Generate the ED note using ## Markdown headers. Emit ONLY sections with actual transcript content (CC is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Admission History and Physical (comprehensive H&P note).
  static String admissionHp(String transcript) {
    return '''
You are a medical resident writing an admission History and Physical. Convert the admission encounter below into a comprehensive H&P note.

$_groundingRules
- Chief Complaint: synthesize the admission reason in 1-2 sentences.

$_thoroughnessRules
$_styleRules
- Past Surgical History: prior surgeries with year if stated.
- Allergies: with reaction type if stated.
- Physical Exam: when multiple systems are documented, organize by system (General, HEENT, CV, Pulmonary, Abdomen, Extremities, Neuro, Skin).
- Admission Labs / Imaging: include only results explicitly stated in the encounter.

$_sectionSpecificRules

Available sections (palette -- emit only the ones with actual transcript content):

## Chief Complaint (CC)
## History of Present Illness (HPI)
## Past Medical History (PMH)
## Past Surgical History (PSH)
## Medications
## Allergies
## Social History (SH)
## Family History (FH)
## Review of Systems (ROS)
## Physical Exam (PE)
## Admission Labs / Imaging
## Assessment
## Plan

${_outputRules('`## Chief Complaint (CC)`')}

EXAMPLE of a correctly-short admission H&P from a brief admit encounter (transcript not shown):

## Chief Complaint (CC)
Admission for intravenous antibiotics for cellulitis of the right lower extremity.

## History of Present Illness (HPI)
The patient presented with a three-day history of progressive redness, warmth, and swelling of the right lower extremity, not improved on oral cephalexin started two days ago by the primary care clinician. No fever at home; denies trauma or insect bite.

## Past Medical History (PMH)
Type 2 diabetes mellitus.

## Medications
Cephalexin 500mg QID (started two days ago).

## Physical Exam (PE)
Right lower extremity with erythema extending from mid-shin to knee, warm, tender, no fluctuance, intact distal pulses.

## Assessment
1. Cellulitis of the right lower extremity, not responsive to oral therapy.
2. Type 2 diabetes mellitus.

## Plan
1. Admit to medicine. IV cefazolin. Mark the erythema border and reassess in 24 hours.
2. Diabetes: hold home regimen while NPO for procedures; sliding-scale insulin.

Sections NOT emitted in the example (PSH, Allergies, SH, FH, ROS, Admission Labs / Imaging) were not addressed, so they are omitted entirely. Your note should do the same.

Transcript:

```
$transcript
```

Generate the admission H&P using ## Markdown headers. Emit ONLY sections with actual transcript content (CC is always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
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

Available sections (palette -- emit only the ones with actual transcript content):

## Subjective (S)
## Objective (O)
## Assessment and Plan (A/P)

${_outputRules('`## Subjective (S)` and `## Assessment and Plan (A/P)`')}

EXAMPLE of a correctly-short daily SOAP note from a brief encounter (transcript not shown):

## Subjective (S)
Overnight uneventful. Patient reports improved shortness of breath, ambulated in hallway this morning without difficulty. Denies chest pain or new symptoms.

## Assessment and Plan (A/P)
1. Acute heart failure exacerbation -- improving on IV diuresis.
   - Continue IV furosemide 40mg BID.
   - Transition to oral tomorrow if trajectory holds.
   - Monitor daily weights and I/Os.
2. Chronic kidney disease -- stable.
   - Continue to monitor creatinine.

The example omits `## Objective (O)` because the encounter did not include vitals, I/Os, or exam findings today. Your note should do the same -- omit any of the three sections that lack transcript content.

Transcript:

```
$transcript
```

Generate the daily SOAP note using ## Markdown headers. Emit ONLY sections with actual transcript content (Subjective and Assessment and Plan are always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
  }

  /// Specialty consultation note (focused H&P by specialty).
  static String consultSpecialty(String transcript) {
    return '''
You are a specialty consultant writing a consultation note. Convert the consult encounter below into a focused specialty consultation note.

$_groundingRules
- Reason for Consult: 1 sentence -- the specific question being asked of the specialty service.
- Relevant PMH: conditions the patient HAS or HAD that bear on the specialty question, as explicitly stated. Do not list all conditions.
- Relevant Medications: only those relevant to the specialty evaluation.
- Focused Physical Exam: by relevant system only.

$_thoroughnessRules
- Include PRIOR WORKUP relevant to the consult question: prior labs, imaging, specialist visits, procedures performed or ruled out.

$_styleRules
- HPI: focused on findings relevant to the specialty question. Include relevant prior evaluations for this issue.
- Impression: specialty-specific differential diagnosis and most likely cause.
- Recommendations: numbered list of specific actionable recommendations for the primary team.
- Put living situation, occupation, substance use, relationship/support context in Relevant Social History, not PMH.
- Put family medical and psychiatric history in Relevant Family History, not PMH.

SECTION-SPECIFIC RULES:
- Focused Physical Exam: emit ONLY if the consultant stated actual findings relevant to the specialty question. Do NOT emit because an exam was attempted without findings.

Available sections (palette -- emit only the ones with actual transcript content):

## Reason for Consult
## History of Present Illness (HPI)
## Relevant Past Medical History
## Relevant Medications
## Relevant Social History
## Relevant Family History
## Focused Physical Exam
## Pertinent Labs / Imaging / Studies
## Impression
## Recommendations

${_outputRules('`## Reason for Consult`, `## Impression`, and `## Recommendations`')}

EXAMPLE of a correctly-short consult note from a brief encounter (transcript not shown):

## Reason for Consult
Cardiology consultation requested for new-onset atrial fibrillation with rapid ventricular response in a patient admitted for community-acquired pneumonia.

## History of Present Illness (HPI)
The patient has been in atrial fibrillation since admission two days ago, with ventricular rates in the 130s-140s despite initial IV metoprolol. Reports occasional palpitations but denies chest pain, syncope, or worsening dyspnea beyond baseline pneumonia symptoms.

## Relevant Past Medical History
Hypertension. Type 2 diabetes mellitus.

## Relevant Medications
Metoprolol IV (titrated during admission).

## Pertinent Labs / Imaging / Studies
TSH normal. Electrolytes within normal limits. Echocardiogram pending.

## Impression
Likely new-onset atrial fibrillation triggered by acute infection; rate control incompletely achieved on IV metoprolol.

## Recommendations
1. Transition to oral metoprolol 50mg BID; titrate as tolerated.
2. Obtain TTE to assess structural heart disease.
3. Consider anticoagulation once CHADS-VASc is calculated (likely >=2).
4. Reassess rhythm after pneumonia treatment complete.

Sections NOT emitted (Relevant Social History, Relevant Family History, Focused Physical Exam) were not discussed relative to the consult question. Your note should do the same -- include only sections that have transcript content relevant to the consult.

Transcript:

```
$transcript
```

Generate the consultation note using ## Markdown headers. Emit ONLY sections with actual transcript content (Reason for Consult, Impression, and Recommendations are always emitted). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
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
- NEVER attach a date, year, or time reference to any event, procedure, diagnosis, or medication unless that date/time is explicitly stated in this chunk. If no date is stated, describe the event WITHOUT one.
- When a spoken value is ambiguous (it could be a year, a lab value, or a dose), preserve it EXACTLY as spoken and do NOT guess which kind of number it is. Writing a clearly-identified value in standard numeric form (e.g. a spoken blood pressure as "152/94") is correct -- but NEVER change the value itself or what kind of number it is.
- Conditions of FAMILY MEMBERS (mother, father, siblings, etc.) NEVER appear in Past Medical History -- they belong ONLY in Family History.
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
- Write spoken-out numbers as numerals in standard clinical notation: "one fifty two over ninety four" -> 152/94, "ten milligrams" -> 10 mg. Never alter the value itself.
- Skip redaction markers (@@, @@@).

Available sections (palette -- emit only the ones with content from this chunk; omit CC entirely, it is synthesized in the merge step):

## History of Present Illness (HPI)
## Review of Systems (ROS)
## Past Medical History (PMH)
## Medications
## Social History (SH)
## Family History (FH)
## Physical Exam (PE)
## Assessment
## Plan

OUTPUT RULES (critical -- follow exactly):
- OMIT Chief Complaint entirely (CC is synthesized by the merge step).
- For EVERY other section listed above: OMIT THE HEADING ENTIRELY if this chunk has no information for that section. Do not write an empty heading. Do not write a heading followed by a placeholder.
- NEVER write "Not documented", "None discussed", "None reported", "N/A", "Unremarkable", "Not assessed", "Not applicable", "Not performed", or any similar placeholder -- if that is all you would write for a section, OMIT THE HEADING instead.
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

<chief_complaint>
Synthesize a 1-2 sentence Chief Complaint capturing the visit's primary driver (e.g., "Follow-up for hypertension and medication refills" or "New patient establishing care, managing diabetes and lung nodules"). You MAY synthesize from context across the partials -- a CC does not need to be an explicit quote. If no single driver stands out, describe what the visit actually covered (e.g., "Routine follow-up covering several ongoing problems") -- never write a placeholder.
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
Available sections (palette -- emit only the ones with content in at least one partial):

## Chief Complaint (CC)
## History of Present Illness (HPI)
## Review of Systems (ROS)
## Past Medical History (PMH)
## Medications
## Social History (SH)
## Family History (FH)
## Physical Exam (PE)
## Assessment
## Plan
</sections>

<output_rules>
- ALWAYS include `## Chief Complaint (CC)` (synthesize from the partials -- see chief_complaint above).
- For EVERY other section: OMIT THE HEADING ENTIRELY if no partial has content for that section. Do not write an empty heading, or a heading followed by a placeholder.
- NEVER write "Not documented", "None discussed", "N/A", "Unremarkable", or any similar placeholder as section content -- OMIT THE HEADING instead.
- Each section heading at most once. Preserve the order above.
</output_rules>

<partial_notes>
$partialNotesBlock
</partial_notes>

Generate the merged final clinical note using ## Markdown headers. Emit ONLY sections with content from the partials (CC is always synthesized). Never emit a section with "Not documented" or a similar placeholder -- OMIT that heading instead:''';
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
Use the section set of today's note. If today's note uses SOAP headers (Subjective / Objective / Assessment and Plan), keep SOAP. If today's note uses full H&P headers (CC / HPI / PMH / ...), keep full H&P. Do NOT change the note's genre to match the prior notes.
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

Do NOT update vitals, I/Os, labs, imaging, Subjective content, PMH, PSH, allergies, SH, or FH unless the dictation explicitly touches them.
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
