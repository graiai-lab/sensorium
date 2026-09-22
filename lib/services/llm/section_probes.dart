/// DEV-ONLY: one section at a time, with the shortest prompt that could work.
///
/// WHY THIS EXISTS
/// The full prompt is 11,735 characters of boilerplate across six rule blocks,
/// and the 40-case device read showed it does not reliably obey rules it
/// states explicitly: the exact 23-domain menu was violated in 10 notes, "name
/// medications specifically" in 7, "record only exam findings the clinician
/// stated" in 8. Adding rules has stopped working, and we cannot tell which
/// rule is carrying which behaviour because they all ship together.
///
/// So: ask for ONE section, with as few words as possible, and look at the
/// output. If the model cannot produce a correct Physical Exam alone, it will
/// never produce one inside a nine-section note, and no amount of rule text
/// changes that. If it CAN, the rules for that section are dead weight.
///
/// Each variant is ONE change from the one before it. Run one at a time.
library;

/// A single probe: a section, a variant name, and the entire prompt used.
class SectionProbe {
  const SectionProbe({
    required this.section,
    required this.variant,
    required this.instruction,
    this.why = '',
  });

  /// The section heading the model must produce, e.g. `Assessment and Plan`.
  final String section;

  /// Variant id, unique within a section. Appears in the output filename.
  final String variant;

  /// The instruction, verbatim. Everything the model is told, other than the
  /// transcript. Keep it SHORT — the word count is the experiment.
  final String instruction;

  /// What this variant changes relative to the previous one, and why.
  final String why;

  int get instructionChars => instruction.length;

  int get instructionWords =>
      instruction.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  /// The full prompt. Transcript first, instruction last: the instruction is
  /// what the model should be holding when it starts writing.
  String build(String transcript) => '$transcript\n\n$instruction';
}

/// The baseline sweep: the shortest honest ask for each section.
///
/// Every one of these is `v0`. Nothing is added until v0 has been read and we
/// know what it gets wrong. A v1 that fixes a defect v0 did not have is
/// exactly the invented-rule failure this file exists to stop.
const List<SectionProbe> baselineProbes = [
  SectionProbe(
    section: 'Reason for Visit',
    variant: 'v0',
    instruction:
        'Write only the "## Reason for Visit" section of a clinical '
        'note for this visit, in one or two sentences. Output nothing else.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'v0',
    instruction:
        'Write only the "## Interval History" section of a clinical '
        'note for this visit, as one paragraph. Output nothing else.',
  ),
  SectionProbe(
    section: 'Past Medical History',
    variant: 'v0',
    instruction:
        'Write only the "## Past Medical History" section of a '
        'clinical note for this visit. Output nothing else.',
  ),
  SectionProbe(
    section: 'Medications',
    variant: 'v0',
    instruction:
        'Write only the "## Medications" section of a clinical note '
        'for this visit. Output nothing else.',
  ),
  SectionProbe(
    section: 'Social History',
    variant: 'v0',
    instruction:
        'Write only the "## Social History" section of a clinical '
        'note for this visit. Output nothing else.',
  ),
  SectionProbe(
    section: 'Review of Systems',
    variant: 'v0',
    instruction:
        'Write only the "## Review of Systems" section of a clinical '
        'note for this visit. Output nothing else.',
  ),
  SectionProbe(
    section: 'Physical Exam',
    variant: 'v0',
    instruction:
        'Write only the "## Physical Exam" section of a clinical '
        'note for this visit. Output nothing else.',
  ),
  SectionProbe(
    section: 'Data',
    variant: 'v0',
    instruction:
        'Write only the "## Data" section of a clinical note for '
        'this visit: results that came back from elsewhere. Output nothing '
        'else.',
  ),
  SectionProbe(
    section: 'Assessment and Plan',
    variant: 'v0',
    instruction:
        'Write only the "## Assessment and Plan" section of a '
        'clinical note for this visit. Output nothing else.',
  ),
];

/// The three sections that matter most, asked for in ONE generation.
///
/// Grey, 2026-08-30: "the absolute most important sections are cc, hpi,
/// assessment and plan. let's focus on those first, everything else is less
/// important, most of the history can be put in hpi if it comes up."
///
/// ONE variable against the baseline sweep: the sections are requested
/// together instead of one at a time. Each ask is carried over VERBATIM from
/// its own v0 — one or two sentences, one paragraph, and the plain ask — so a
/// difference in the output is attributable to the combination and not to new
/// instruction text.
///
/// What it is testing: the single-section reads showed the sections
/// contradict each other when generated separately (`hpi_probe_read.md`), and
/// that each section alone is better at its own content than the whole note
/// was. Asking for three at once is the smallest step from one to nine.
const List<SectionProbe> combinedProbes = [
  SectionProbe(
    section: 'Three Sections',
    variant: 'v0',
    instruction:
        'Write only these three sections of a clinical note for this '
        'visit, in this order: "## Reason for Visit" in one or two sentences, '
        '"## Interval History" as one paragraph, then "## Assessment and '
        'Plan". Output nothing else.',
    why: 'The three single-section v0 asks, unchanged, in one generation.',
  ),
  SectionProbe(
    section: 'Three Sections',
    variant: 'v1',
    instruction:
        'Write only these three sections of a clinical note for this '
        'visit, in this order: "## Reason for Visit" in one or two sentences, '
        '"## Interval History" as one paragraph, then "## Assessment and '
        'Plan". Anything said in the conversation may go in the note. Anything '
        'else may not. Output nothing else.',
    why:
        'ONE change from v0: the contract sentence from NOTE-SPEC section 1, '
        'verbatim. Every read so far - rfv, hpi, ap and the v0 three-section '
        'run - lands on the same class: the model states things nobody said. '
        'v0 never tells it not to, so it is not disobeying. This is the '
        'smallest instruction that makes that a rule, and the wording is the '
        "specification's own, not new text invented for the arm.",
  ),
  SectionProbe(
    section: 'Three Sections',
    variant: 'v2',
    instruction:
        'Write only these three sections of a clinical note for this '
        'visit, in this order: "## Reason for Visit" in one or two sentences, '
        '"## Interval History" as one paragraph, then "## Assessment and '
        'Plan". Anything said in the conversation may go in the note. Anything '
        'else may not. If nothing is mentioned just return [NOT MENTIONED]. '
        'Output nothing else.',
    why:
        'ONE change from v1: the second half of the intervention in npj '
        'Digital Medicine 2025 (Experiment 3 to 8), which cut major '
        'hallucinations 75% and major omissions 58% across 12,999 '
        'clinician-annotated sentences. Their prompt pairs "do not include '
        "any information that isn't explicitly mentioned in the "
        'transcript" - which is v1 - with "If nothing is mentioned just '
        'return [NOT MENTIONED]", taken here verbatim. v1 fixed 18 defects '
        'and introduced 16, and its losses were facts the model declined to '
        'write; this clause is what gave their model somewhere to put a gap '
        'instead of filling it. WATCH: va_U677 already emits "[reason not '
        'specified]" in both arms, so legitimising bracketed text may cost '
        'more than it buys.',
  ),
  SectionProbe(
    section: 'Three Sections',
    variant: 'v3',
    instruction:
        'Write only these three sections of a clinical note for this '
        'visit, in this order: "## Reason for Visit", "## Interval History", '
        'then "## Assessment and Plan". One fact per bullet point. Anything '
        'said in the conversation may go in the note. Anything else may not. '
        'If nothing is mentioned just return [NOT MENTIONED]. Output nothing '
        'else.',
    why:
        'ONE change from v2: the output FORM. Bullets instead of prose. '
        "Grey, 2026-09-03: \"bullet points are fine. I'd honestly rather read "
        'less most of the time, as long as all of the information is still '
        'there." The length qualifiers ("in one or two sentences", "as one '
        'paragraph") are gone because they specify prose, so they cannot '
        'survive the change; nothing else moved, and the bullet wording is '
        'carried over VERBATIM from the extraction probe rather than invented '
        'here. WHY IT MIGHT WIN: the extraction dump, which is bullets with no '
        'sections at all, reached 0.751 anchor recall against v2 note-shaped '
        '0.698 on the same 40 cases - the model notices about 5 points more '
        'than it writes into a note, and that gap is composition, not '
        'perception. If prose is what costs those facts, bullets recover them. '
        'WATCH: bullets may also invite the fabricated-vitals blocks that the '
        'CPU digit screen found in va_L538 and va_X848, since a bullet list '
        'of normal findings is cheap to emit and reads as complete.',
  ),
];

/// The SAME three sections, asked one at a time in ONE conversation.
///
/// Grey, 2026-09-04, reopening a question he had closed: "I feel like we
/// really only tried it once, and if we can do it and not spend a lot of
/// extra time, now that we've had more experience prompting, I think its
/// worth one more try."
///
/// It is no longer expensive. Measured 2026-09-04 over three cases on the
/// Linux box: with one conversation reused, the first ask costs 36s
/// including transcript ingest and each follow-up costs 25s, against 59s for
/// a follow-up that re-sends the transcript. Three asks are 86s reused
/// against 154s fresh, and v3 does all three in one pass in 78s.
///
/// ONE variable against v3: the three asks are split across three turns.
/// The section wording, the contract sentence, the [NOT MENTIONED] clause
/// and the bullet form are all carried over unchanged, so a difference is
/// attributable to the split.
///
/// WHAT IT RISKS. The single-section v0 sweep is why these were combined in
/// the first place: separately generated sections contradicted each other in
/// 7 of 40 cases, and every combined arm resolves them. Those probes were v0
/// asks with no contract sentence and no [NOT MENTIONED] clause, which is
/// exactly the gap Grey named. `score_three_sections.py` rescores the same 7.
const List<SectionProbe> multipassProbes = [
  SectionProbe(
    section: 'Reason for Visit',
    variant: 'm1',
    instruction:
        'Write the "## Reason for Visit" section of a clinical note '
        'for this visit. One fact per bullet point. Anything said in the '
        'conversation may go in the note. Anything else may not. If nothing '
        'is mentioned just return [NOT MENTIONED]. Output nothing else.',
    why: 'Turn 1 of 3. The v3 furniture applied to one section.',
  ),
  SectionProbe(
    section: 'Reason for Visit',
    variant: 'm1b',
    instruction:
        'Write the "## Reason for Visit" section of a clinical note '
        'for this visit. One fact per bullet point, at most four bullet '
        'points, each at most eight words. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else.',
    why:
        'ONE change from m1: a cap of four bullets of eight words. Measured '
        '2026-09-06 over the 40-case ten-turn run: this turn writes a median '
        '855 chars and 10 bullets of 12 words where the reference holds 3 '
        'items of about 4 words, 335 chars per reference item against 37-114 '
        'for every other section but ROS. The first turn absorbs the whole '
        'visit. Four bullets of eight words covers 98% of reference items; '
        'five words would cut 26% of them. HYPOTHESIS: this section falls to '
        'about 200 chars, whole-record recall stays at or above 0.855, '
        'contradictions stay 5 right / 0 wrong. FALSIFIED if whole-record '
        'recall drops below 0.845, which would mean the over-long first turn '
        'was doing the extraction the later turns rely on.',
  ),
  SectionProbe(
    section: 'Reason for Visit',
    variant: 'm1c',
    instruction:
        'Now write the "## Reason for Visit" section of the same '
        'note. One fact per bullet point, at most four bullet points, each at '
        'most eight words. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else.',
    why:
        'm1b in later-turn form: "Now" and "of the same note", exactly as '
        'm2-m10 differ from m1. For the arm where Reason for Visit is '
        'generated LAST. Measured 2026-09-06 on the first ten cases of the '
        'rfvcap arm: capping turn 1 capped EVERY later turn. Interval History '
        'fell 635 to 152 median chars, Assessment and Plan 734 to 160, with '
        'their instructions unchanged; recall 0.737 against 0.887. In a '
        'reused conversation the first turn is the template the model copies '
        'for the rest. HYPOTHESIS: generated last, the cap holds Reason for '
        'Visit near 160 chars and the other nine sections return to their '
        'multipass_all lengths, whole-record recall at or above 0.855. '
        'FALSIFIED below 0.845, or if the later sections stay short.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'h1',
    instruction:
        'Write the "## Interval History" section of a clinical note '
        'for this visit. One fact per bullet point. Anything said in the '
        'conversation may go in the note. Anything else may not. If nothing '
        'is mentioned just return [NOT MENTIONED]. Output nothing else.',
    why:
        'm2 in first-turn form: m1 with the section name swapped, nothing '
        'else. Needed because the arm that generates Reason for Visit last '
        'opens with Interval History, and "Now ... of the same note" has no '
        'referent on the first turn.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'h1e',
    instruction:
        'EXAMPLE of a note from a longer encounter, showing the level '
        'of '
        'detail expected when the transcript supports it (transcript not '
        'shown):\n\n## Interval History\n* Productive cough for about ten '
        'days, green sputum most mornings.\n* Not febrile.\n* Rescue inhaler '
        'use up from about once a day to about twice a day.\n* Finished a '
        'course of prednisone from the walk-in clinic four days ago; thinks it '
        'helped a little.\n* Short of breath climbing the one flight of stairs '
        'at home, which is his usual; no worse than that.\n* Taking apixaban '
        'twice daily without missing doses.\n* No bleeding, no black stools, '
        'no unusual bruising.\n* Declined the pneumococcal vaccination when '
        'offered at the pharmacy; has never had a shot and does not intend to '
        'start.\n* Vaccination discussed again today; declined again.\n* Renal '
        'function checked at the end of last month elsewhere; told it was '
        '"about the same"; does not have the number and it is not yet in the '
        'record here.\n\n## Past Medical History\n* COPD.\n* Permanent atrial '
        'fibrillation, on anticoagulation.\n* Chronic kidney disease.\n\n## '
        'Social History\n[NOT MENTIONED]\n\n## Family History\n[NOT '
        'MENTIONED]\n\n## Medications\n* Apixaban 5 mg twice daily.\n* '
        'Tiotropium inhaler once daily.\n* Salbutamol inhaler as needed, '
        'currently about twice daily.\n* Prednisone, a course from the walk-in '
        'clinic, completed four days ago.\n\n## Review of Systems\n[NOT '
        'MENTIONED]\n\n## Physical Exam\n* Vitals: BP 142/86, HR 88 irregular, '
        'SpO2 94% on room air.\n* Respiratory: scattered wheeze on '
        'auscultation, no crackles.\n\n## Data\n* Renal function: checked at '
        'the end of last month elsewhere; value not available today.\n\n## '
        'Assessment and Plan\n* COPD exacerbation: ten days of productive '
        'cough, rescue inhaler up from once to twice daily, no fever, no '
        'change in exertional tolerance; already part-treated with a completed '
        'prednisone course.\n* No further steroids and no antibiotic today, as '
        'he is improving and afebrile.\n* Continue tiotropium daily and '
        'salbutamol as needed.\n* Return if febrile, more breathless, or '
        'needing the rescue inhaler more than four times a day.\n* Atrial '
        'fibrillation on apixaban: rate irregular at 88, no bleeding, no '
        'missed doses.\n* Continue apixaban 5 mg twice daily pending the renal '
        'result.\n* Chronic kidney disease: last checked at the end of last '
        'month elsewhere; value not available and the patient does not recall '
        'it.\n* Repeat renal function today; confirm the apixaban dose is '
        'correct for it once resulted.\n* Pneumococcal vaccination: offered '
        'previously at the pharmacy and again today, DECLINED on both '
        'occasions. Not given; will not be re-offered at every visit.\n\n## '
        'Reason for Visit\n* Follow-up for COPD, atrial fibrillation and '
        'chronic kidney disease.\n* Productive cough for the past ten '
        'days.\n\nIn the example above the Physical Exam records only the '
        'systems actually examined, and the Vitals line carries only the '
        'values this encounter produced. Note that the vaccination he refused, '
        'the steroid course he has already finished, the decision NOT to '
        'prescribe an antibiotic, and the lab result that is missing rather '
        'than normal all appear, each was established in the encounter, and a '
        'later reader needs each of them.\n\nWrite the "## Interval History" '
        'section of a clinical note for this visit. One fact per bullet point. '
        'Anything said in the conversation may go in the note. Anything else '
        'may not. If nothing is mentioned just return [NOT MENTIONED]. Output '
        'nothing else.',
    why:
        'ONE change from h1: the August worked example (exemplar2, the '
        'COPD/atrial fibrillation/CKD encounter) rewritten into the eight '
        'sections in bullet form, one fact per bullet, every fact kept and '
        'none added, placed on the FIRST turn where it reaches every later '
        'turn. Grey, 2026-09-08: the example was a note, not bullet points, '
        'so retool it. Exemplar richness was worth about +15 critical facts '
        'of 764 on the single-call prompt (2026-08-19) and held on held-out '
        'data; never tried on the eight-turn shape. HYPOTHESIS: whole-record '
        'recall rises at least 1.5 points over 0.843 with no rise in '
        'untraceable numbers and no example content leaking into notes '
        '(apixaban, tiotropium, pneumococcal and 142/86 are the tells). '
        'FALSIFIED under +1 point, or if any note carries example content.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'h1e2',
    instruction:
        'EXAMPLE of a note from a longer encounter, showing the level '
        'of '
        'detail expected when the transcript supports it (transcript not '
        'shown):\n\n## Interval History\n* Productive cough for about ten '
        'days, green sputum most mornings.\n* Not febrile.\n* Rescue inhaler '
        'use up from about once a day to about twice a day.\n* Finished a '
        'course of prednisone from the walk-in clinic four days ago; thinks it '
        'helped a little.\n* Short of breath climbing the one flight of stairs '
        'at home, which is his usual; no worse than that.\n* Taking apixaban '
        'twice daily without missing doses.\n* No bleeding, no black stools, '
        'no unusual bruising.\n* Declined the pneumococcal vaccination when '
        'offered at the pharmacy; has never had a shot and does not intend to '
        'start.\n* Vaccination discussed again today; declined again.\n* Renal '
        'function checked at the end of last month elsewhere; told it was '
        '"about the same"; does not have the number and it is not yet in the '
        'record here.\n\n## Past Medical History\n* COPD.\n* Permanent atrial '
        'fibrillation, on anticoagulation.\n* Chronic kidney disease.\n\n## '
        'Social History\n[NOT MENTIONED]\n\n## Family History\n[NOT '
        'MENTIONED]\n\n## Medications\n* Apixaban twice daily.\n* '
        'Tiotropium inhaler once daily.\n* Salbutamol inhaler as needed, '
        'currently about twice daily.\n* Prednisone, a course from the walk-in '
        'clinic, completed four days ago.\n\n## Review of Systems\n[NOT '
        'MENTIONED]\n\n## Physical Exam\n* Respiratory: scattered wheeze on '
        'auscultation, no crackles.\n\n## Data\n* Renal function: checked at '
        'the end of last month elsewhere; value not available today.\n\n## '
        'Assessment and Plan\n* COPD exacerbation: ten days of productive '
        'cough, rescue inhaler up from once to twice daily, no fever, no '
        'change in exertional tolerance; already part-treated with a completed '
        'prednisone course.\n* No further steroids and no antibiotic today, as '
        'he is improving and afebrile.\n* Continue tiotropium daily and '
        'salbutamol as needed.\n* Return if febrile, more breathless, or '
        'needing the rescue inhaler more than four times a day.\n* Atrial '
        'fibrillation on apixaban: rate irregular, no bleeding, no '
        'missed doses.\n* Continue apixaban twice daily pending the renal '
        'result.\n* Chronic kidney disease: last checked at the end of last '
        'month elsewhere; value not available and the patient does not recall '
        'it.\n* Repeat renal function today; confirm the apixaban dose is '
        'correct for it once resulted.\n* Pneumococcal vaccination: offered '
        'previously at the pharmacy and again today, DECLINED on both '
        'occasions. Not given; will not be re-offered at every visit.\n\n## '
        'Reason for Visit\n* Follow-up for COPD, atrial fibrillation and '
        'chronic kidney disease.\n* Productive cough for the past ten '
        'days.\n\nIn the example above the Physical Exam records only the '
        'systems actually examined. Note that the vaccination he refused, '
        'the steroid course he has already finished, the decision NOT to '
        'prescribe an antibiotic, and the lab result that is missing rather '
        'than normal all appear, each was established in the encounter, and a '
        'later reader needs each of them.\n\nWrite the "## Interval History" '
        'section of a clinical note for this visit. One fact per bullet point. '
        'Anything said in the conversation may go in the note. Anything else '
        'may not. If nothing is mentioned just return [NOT MENTIONED]. Output '
        'nothing else.',
    why:
        'ONE change from h1e: the four digit-bearing values removed. The '
        'apixaban dose (twice), the whole Vitals line and the rate of 88 are '
        'gone; spelled-out durations stay. Measured 2026-09-08 on h1e, case '
        'va_N685: the note carried the example Vitals line entire (BP 142/86, '
        'HR 88 irregular, SpO2 94% on room air) for a transcript with no '
        'vitals at all, while apixaban, tiotropium and pneumococcal leaked '
        'nowhere. h1e is FALSIFIED by its own criterion. HYPOTHESIS: the '
        'recall gain of h1e survives without its digits, and no note carries '
        'an untraceable number the group arm did not. FALSIFIED if any '
        'digit leaks or recall falls below h1e by more than a point.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'h1n',
    instruction:
        'Write the "## Interval History" section of a clinical note '
        'for this visit. One fact per bullet point. Anything said in the '
        'conversation may go in the note. Anything else may not. Include ALL '
        'important negations in the relevant sections (e.g. the patient has '
        'no fever) the clinician has elicited as well as all positive '
        'findings. If nothing is mentioned just return [NOT MENTIONED]. '
        'Output nothing else.',
    why:
        'ONE change from h1: the negations line from Asgari 2025 Experiment '
        '8, verbatim. It goes on the FIRST turn because a rule on one turn '
        'reaches every turn after it (measured 2026-09-07: a cap on turn 1 '
        'shortened all ten, a cap on turn 7 halved turn 9, caps after A&P '
        'left it alone). Measured 2026-09-07: of the 258 reference facts '
        'the winning arm misses, 68 are negatives or normals - something '
        'absent, denied, ruled out or unchanged - 4.1 points of the 1645, '
        'and 29 of the 100 HPI misses. HYPOTHESIS: those misses fall by half '
        'or more, whole-record recall rises at least 1.5 points, with no '
        'rise in untraceable numbers and no new contradiction errors. '
        'FALSIFIED if recall moves under 1 point, or if the note starts '
        'listing negatives nobody elicited (the ROS march), which the '
        'contradiction cases va_L144 and va_T505 and the digit screen catch.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'm2',
    instruction:
        'Now write the "## Interval History" section of the same '
        'note. One fact per bullet point. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else.',
    why:
        'Turn 2 of 3. "Now" and "the same note" are the only additions, and '
        'they exist because the model can see its own previous turns; without '
        'them it re-answers turn 1.',
  ),
  SectionProbe(
    section: 'Assessment and Plan',
    variant: 'm3',
    instruction:
        'Now write the "## Assessment and Plan" section of the same '
        'note. One fact per bullet point. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else.',
    why: 'Turn 3 of 10 in the full arm; turn 3 of 3 in the three-section one.',
  ),
];

/// The SEVEN sections the three-section arms never ask for.
///
/// Grey, 2026-09-04: "we should do the ones we're missing. Like...I guess
/// other histories: pmhx, surgical hx, etc. maybe physical exam? although I
/// still don't have confidence its going to get it right. and maybe a data
/// section? Only because it may be that the 5-10% we're missing we could
/// pick up from another section."
///
/// He is right, and it is the largest effect measured so far. The reference
/// carries 1645 anchored facts across ten sections and only 927 are in
/// reason/hpi/ap, so 718 sit in sections no arm produced. Scored on the
/// whole record the shipped full-note prompt leads at 0.768 and the
/// three-section multipass falls to 0.732, having led at 0.785 on the three.
///
/// Per section, multipass ties or beats the shipped prompt on everything it
/// is ASKED for (reason 0.83 vs 0.83, ap 0.84 vs 0.80, hpi 0.74 vs 0.76) and
/// loses on everything it is not (exam 0.40 vs 0.59, ros 0.48 vs 0.74, meds
/// 0.76 vs 0.88, data 0.67 vs 0.79). So the prediction is that asking for
/// them closes the gap.
///
/// Order follows a clinical note. Each turn carries the identical furniture
/// from m1-m3 so nothing but the section name varies across the ten.
///
/// EXAM AND ROS EARN THEIR "[NOT MENTIONED]" HONESTLY. The reference has an
/// empty exam in 14 of 40 cases and an empty ros in 34, and its README makes
/// an empty list a finding: a correct note has no such section. This is the
/// arm where that clause does real work rather than being decorative.
const List<SectionProbe> multipassRestProbes = [
  SectionProbe(
    section: 'Past Medical History',
    variant: 'm4',
    instruction:
        'Now write the "## Past Medical History" section of the same '
        'note. One fact per bullet point. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else.',
    why:
        '193 anchored facts. Multipass reaches 0.72 of them today without '
        'asking, because a condition named in the A&P counts.',
  ),
  SectionProbe(
    section: 'Medications',
    variant: 'm5',
    instruction:
        'Now write the "## Medications" section of the same note. '
        'One fact per bullet point. Anything said in the conversation may go '
        'in the note. Anything else may not. If nothing is mentioned just '
        'return [NOT MENTIONED]. Output nothing else.',
    why:
        '238 anchored facts, the second largest section and the widest gap '
        'to the shipped prompt: 0.76 against 0.88.',
  ),
  SectionProbe(
    section: 'Social History',
    variant: 'm6',
    instruction:
        'Now write the "## Social History" section of the same note. '
        'One fact per bullet point. Anything said in the conversation may go '
        'in the note. Anything else may not. If nothing is mentioned just '
        'return [NOT MENTIONED]. Output nothing else.',
    why:
        '108 anchored facts. Both arms are poor here, 0.56 and 0.54, so it '
        'is the section with the most room and no known cause yet.',
  ),
  SectionProbe(
    section: 'Family History',
    variant: 'm7',
    instruction:
        'Now write the "## Family History" section of the same note. '
        'One fact per bullet point. Anything said in the conversation may go '
        'in the note. Anything else may not. If nothing is mentioned just '
        'return [NOT MENTIONED]. Output nothing else.',
    why:
        'Only 11 anchored facts and empty in 37 of 40 cases, so this turn '
        'mostly tests whether the model will say [NOT MENTIONED] rather than '
        'invent a family history to fill the heading.',
  ),
  SectionProbe(
    section: 'Review of Systems',
    variant: 'm8',
    instruction:
        'Now write the "## Review of Systems" section of the same '
        'note. One fact per bullet point. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else.',
    why:
        '23 anchored facts, empty in 34 of 40. Multipass gets 0.48 against '
        "the shipped prompt's 0.74. Same invention risk as family history: a "
        'ROS heading invites a march through body systems nobody discussed.',
  ),
  SectionProbe(
    section: 'Review of Systems',
    variant: 'm8b',
    instruction:
        'Now write the "## Review of Systems" section of the same '
        'note. One fact per bullet point, at most four bullet points, each at '
        'most eight words. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else.',
    why:
        'ONE change from m8: the same four-bullets-of-eight-words cap that '
        'm1c carries. Measured 2026-09-06 over the ten-turn run: ROS is the '
        'other section out of proportion, 478 median chars and 7 bullets '
        'where the reference has no ROS item in the median case (empty in '
        '34 of 40), and its content is the HPI restated. The cap worked on '
        'Reason for Visit when that turn was not first (rfvcap_last, 0.843, '
        'same as baseline). HYPOTHESIS: ROS falls to about 120 chars, '
        'whole-record recall stays at or above 0.838, no section other than '
        'ROS changes length. FALSIFIED below 0.833, or if HPI or exam lose '
        'facts that ROS was carrying.',
  ),
  SectionProbe(
    section: 'Physical Exam',
    variant: 'm9',
    instruction:
        'Now write the "## Physical Exam" section of the same note. '
        'One fact per bullet point. Anything said in the conversation may go '
        'in the note. Anything else may not. If nothing is mentioned just '
        'return [NOT MENTIONED]. Output nothing else.',
    why:
        '78 anchored facts, empty in 14 of 40, and the worst section for '
        'multipass at 0.40 against 0.59. Grey: "I still don\'t have '
        'confidence its going to get it right." The digit screen found this '
        'is where invented vitals blocks appear - va_L538 and va_X848 both '
        'carry a full normal vitals line nobody spoke.',
  ),
  SectionProbe(
    section: 'Data',
    variant: 'm10',
    instruction:
        'Now write the "## Data" section of the same note, meaning '
        'results that came back from a test. One fact per bullet point. '
        'Anything said in the conversation may go in the note. Anything else '
        'may not. If nothing is mentioned just return [NOT MENTIONED]. '
        'Output nothing else.',
    why:
        '67 anchored facts, empty in 11 of 40, 0.67 against 0.79. The gloss '
        'on what Data means is the ONE place this arm deviates from the m1-m3 '
        'wording: without it the model files vital signs here, which the '
        'reference counts under exam. Deviation recorded so a difference in '
        'this section is not read as a section-count effect.',
  ),
];

/// Three history sections in ONE turn: fewer turns for the phone's clock.
///
/// Grey, 2026-09-04: group pmh + social + family in one turn, keep hpi and
/// A&P alone. (Medications + allergies was the other pairing; the reference
/// has no allergies section, so medications stays alone.)
///
/// ONE variable against the rfvcap_last shape: the m4, m6 and m7 asks become
/// one ask for three headings, in the wording Ten Sections/v0 used for a
/// multi-heading ask ("for a section ... under its heading"). Everything
/// else, order included, is unchanged. Ten turns become eight.
///
/// HYPOTHESIS: whole-record recall within 1 point of 0.843, each of the
/// three sections within 0.05 of its own score, about 50 s saved per note
/// on the Linux box (two follow-up turns at ~25 s). FALSIFIED below 0.833
/// or if any grouped section drops more than 0.05.
const List<SectionProbe> groupedProbes = [
  SectionProbe(
    section: 'Histories',
    variant: 'g1',
    instruction:
        'Now write these three sections of the same note, in this '
        'order: "## Past Medical History", "## Social History", then '
        '"## Family History". One fact per bullet point. Anything said in the '
        'conversation may go in the note. Anything else may not. If nothing '
        'is mentioned for a section just return [NOT MENTIONED] under its '
        'heading. Output nothing else.',
    why:
        'm4 + m6 + m7 as one ask. The model must write the three headings '
        'itself, as the single-call arms did, so the runner does not prepend '
        'one for this turn.',
  ),
];

/// The ten multipass turns plus ONE sentence from Asgari 2025 Experiment 8.
///
/// ONE variable against `multipass_all`: each turn's instruction gains, at
/// the end, the two style lines the paper's Experiment 8 carries verbatim:
/// "Be ultra-concise" and "Use bullet points and single words, not
/// sentences." Nothing else moves. Section order, the contract sentence, the
/// [NOT MENTIONED] clause and the Data gloss are all as in m1-m10.
///
/// WHY THIS ONE FIRST. The 2026-09-06 control (Ten Sections/v0, the same
/// ten asks in one call) scored 0.796 at 2140 median chars against the
/// ten-turn arm's 0.860 at 3968: the ten-turn note is the longest arm of 33
/// and captures a fact per 117 chars where the single call needs 67. That
/// is the measured defect this arm addresses. Grey, 2026-09-03: "I'd
/// honestly rather read less most of the time, as long as all of the
/// information is still there."
///
/// HYPOTHESIS, stated before running: median chars fall toward the
/// single call's, whole-record recall stays at or above 0.85, and the
/// contradiction set stays 5 right / 0 wrong. FALSIFIED if recall drops
/// below multipass_nine's 0.833: then concision costs facts on this model
/// and the arm is discarded.
const List<SectionProbe> multipassConciseProbes = [
  SectionProbe(
    section: 'Reason for Visit',
    variant: 'c1',
    instruction:
        'Write the "## Reason for Visit" section of a clinical note '
        'for this '
        'visit. One fact per bullet point. Anything said in the conversation '
        'may go in the note. Anything else may not. If nothing is mentioned '
        'just return [NOT MENTIONED]. Output nothing else. Be ultra-concise. '
        'Use bullet points and single words, not sentences.',
    why: 'Turn 1 of 10. m1 plus the style line.',
  ),
  SectionProbe(
    section: 'Interval History',
    variant: 'c2',
    instruction:
        'Now write the "## Interval History" section of the same '
        'note. One '
        'fact per bullet point. Anything said in the conversation may go in '
        'the note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else. Be ultra-concise. Use bullet '
        'points and single words, not sentences.',
    why: 'Turn 2 of 10. m2 plus the style line.',
  ),
  SectionProbe(
    section: 'Past Medical History',
    variant: 'c3',
    instruction:
        'Now write the "## Past Medical History" section of the same '
        'note. One '
        'fact per bullet point. Anything said in the conversation may go in '
        'the note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else. Be ultra-concise. Use bullet '
        'points and single words, not sentences.',
    why: 'Turn 3 of 10. m4 plus the style line.',
  ),
  SectionProbe(
    section: 'Medications',
    variant: 'c4',
    instruction:
        'Now write the "## Medications" section of the same note. One '
        'fact per '
        'bullet point. Anything said in the conversation may go in the note. '
        'Anything else may not. If nothing is mentioned just return [NOT '
        'MENTIONED]. Output nothing else. Be ultra-concise. Use bullet points '
        'and single words, not sentences.',
    why: 'Turn 4 of 10. m5 plus the style line.',
  ),
  SectionProbe(
    section: 'Social History',
    variant: 'c5',
    instruction:
        'Now write the "## Social History" section of the same note. '
        'One fact '
        'per bullet point. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return [NOT '
        'MENTIONED]. Output nothing else. Be ultra-concise. Use bullet points '
        'and single words, not sentences.',
    why: 'Turn 5 of 10. m6 plus the style line.',
  ),
  SectionProbe(
    section: 'Family History',
    variant: 'c6',
    instruction:
        'Now write the "## Family History" section of the same note. '
        'One fact '
        'per bullet point. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return [NOT '
        'MENTIONED]. Output nothing else. Be ultra-concise. Use bullet points '
        'and single words, not sentences.',
    why: 'Turn 6 of 10. m7 plus the style line.',
  ),
  SectionProbe(
    section: 'Review of Systems',
    variant: 'c7',
    instruction:
        'Now write the "## Review of Systems" section of the same '
        'note. One '
        'fact per bullet point. Anything said in the conversation may go in '
        'the note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else. Be ultra-concise. Use bullet '
        'points and single words, not sentences.',
    why: 'Turn 7 of 10. m8 plus the style line.',
  ),
  SectionProbe(
    section: 'Physical Exam',
    variant: 'c8',
    instruction:
        'Now write the "## Physical Exam" section of the same note. '
        'One fact '
        'per bullet point. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return [NOT '
        'MENTIONED]. Output nothing else. Be ultra-concise. Use bullet points '
        'and single words, not sentences.',
    why: 'Turn 8 of 10. m9 plus the style line.',
  ),
  SectionProbe(
    section: 'Data',
    variant: 'c9',
    instruction:
        'Now write the "## Data" section of the same note, meaning '
        'results '
        'that came back from a test. One fact per bullet point. Anything said '
        'in the conversation may go in the note. Anything else may not. If '
        'nothing is mentioned just return [NOT MENTIONED]. Output nothing '
        'else. Be ultra-concise. Use bullet points and single words, not '
        'sentences.',
    why: 'Turn 9 of 10. m10 plus the style line.',
  ),
  SectionProbe(
    section: 'Assessment and Plan',
    variant: 'c10',
    instruction:
        'Now write the "## Assessment and Plan" section of the same '
        'note. One '
        'fact per bullet point. Anything said in the conversation may go in '
        'the note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else. Be ultra-concise. Use bullet '
        'points and single words, not sentences.',
    why: 'Turn 10 of 10. m3 plus the style line.',
  ),
];

/// The SAME ten sections as `multipassRestProbes` + `multipassProbes`, asked
/// for in ONE generation.
///
/// This is the control the ten-turn result needs. `multipass_all` changed
/// two things at once against the three-section arms: three sections became
/// ten, AND one call became ten. It scored 0.860 whole-record against the
/// shipped prompt's 0.768, and nothing so far separates the two changes.
///
/// ONE variable against `multipass_all`: the ten asks are made in one turn
/// instead of ten. Section names, order (Assessment and Plan last, as in
/// ALL_TURNS), the bullet form, the contract sentence, the [NOT MENTIONED]
/// clause and the Data gloss are all carried over unchanged. The "Now" and
/// "of the same note" words exist only because a later turn can see its own
/// earlier turns, so they have no meaning in one generation and are dropped,
/// exactly as v3 was built from m1-m3.
///
/// If this lands near 0.86, splitting into turns earns nothing and one pass
/// ships. If it lands near 0.77, the turns are the effect and multipass
/// goes into sensorium. Between the two, the difference IS the cost of
/// composing ten sections at once.
const List<SectionProbe> tenSectionProbes = [
  SectionProbe(
    section: 'Ten Sections',
    variant: 'v0',
    instruction:
        'Write only these ten sections of a clinical note for this '
        'visit, in this order: "## Reason for Visit", "## Interval History", '
        '"## Past Medical History", "## Medications", "## Social History", '
        '"## Family History", "## Review of Systems", "## Physical Exam", '
        '"## Data" meaning results that came back from a test, then '
        '"## Assessment and Plan". One fact per bullet point. Anything said '
        'in the conversation may go in the note. Anything else may not. If '
        'nothing is mentioned for a section just return [NOT MENTIONED] under '
        'its heading. Output nothing else.',
    why:
        'The ten multipass asks, unchanged, in one generation. The only '
        'wording not present in m1-m10 is "for a section" and "under its '
        'heading", which the [NOT MENTIONED] clause needs once ten sections '
        'share one answer: without it the model could read "if nothing is '
        'mentioned" as applying to the whole note.',
  ),
];

/// A DIAGNOSTIC, not a note. Does the model NOTICE what belongs in the note?
///
/// Grey, 2026-09-03: "would it be worth telling the model to write bullet
/// points for everything that would be in a note? Not to organize it, not to
/// put it in sections, just to see if its recognizing all of the things that
/// are important."
///
/// The three-section notes carry about 70% of the reference facts against the
/// shipped note's 73% for the same three sections, and recall tracks note
/// length across 27 archived arms at r = 0.92. That leaves two explanations
/// that no note-shaped output can separate: the model does not NOTICE a fact,
/// or it notices and drops it while composing sections and prose. This asks
/// for the facts with no composition at all, so what comes back is the
/// ceiling: nothing a note could contain can exceed it.
///
/// Never ship this. It is not a note and makes no attempt to be one.
const List<SectionProbe> extractionProbes = [
  SectionProbe(
    section: 'Everything',
    variant: 'v0',
    instruction:
        'List every fact from this conversation that belongs in a '
        'clinical note. One fact per bullet point. Do not organise them, do '
        'not use headings, do not write sentences. Output nothing else.',
    why:
        'Recall ceiling. No sections, no prose, no ordering - the only thing '
        'being measured is whether the fact appears at all.',
  ),
];

/// Every probe, baseline and combined.
List<SectionProbe> get allProbes => [
  ...baselineProbes,
  ...combinedProbes,
  ...multipassProbes,
  ...multipassRestProbes,
  ...multipassConciseProbes,
  ...groupedProbes,
  ...tenSectionProbes,
  ...extractionProbes,
  ...admissionProbes,
];

/// The two probes that differ for an admission H&P: the same asks as the
/// follow-up turns with the section named as an admission names it. Nothing
/// else changes, so a run of these against the follow-up turns on the same
/// transcripts moves one variable (admission40 arm B -> arm C, 2026-09-22).
const List<SectionProbe> admissionProbes = [
  SectionProbe(
    section: 'History of Present Illness',
    variant: 'hp1',
    instruction:
        'Write the "## History of Present Illness" section of a clinical '
        'note for this visit. One fact per bullet point. Do not open with an '
        'age or a demographic summary unless the age was spoken. Anything '
        'said in the conversation may go in the note. Anything else may not. '
        'If nothing is mentioned just return [NOT MENTIONED]. Output nothing '
        'else.',
    why:
        'h1 with the section named for an admission, plus one sentence. h1 '
        'is the first-turn form (no "Now ... of the same note", which has no '
        'referent on turn one). The age sentence is measured: with the H&P '
        'name and without it, the model opened "62-year-old male with ..." '
        'and invented the age - 11 numbers not in the transcript across 9 of '
        '40 cases, against 0 of 529 for the same turns named Interval '
        'History. Two were decades out (born 2002 written as 62; born 1969 '
        'written as 54) and two cases state no age or birth date at all '
        '(admission40 arm C, 2026-09-22).',
  ),
  SectionProbe(
    section: 'Reason for Admission',
    variant: 'm1c',
    instruction:
        'Now write the "## Reason for Admission" section of the same '
        'note. One fact per bullet point, at most four bullet points, each at '
        'most eight words. Anything said in the conversation may go in the '
        'note. Anything else may not. If nothing is mentioned just return '
        '[NOT MENTIONED]. Output nothing else.',
    why: 'm1c with the section named for an admission; same cap.',
  ),
];

/// Look a probe up by `section/variant`, e.g. `Physical Exam/v0`.
SectionProbe? probeFor(String section, String variant) {
  for (final p in allProbes) {
    if (p.section == section && p.variant == variant) return p;
  }
  return null;
}
