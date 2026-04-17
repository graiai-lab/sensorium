/// Prompt templates for clinical note generation.
///
/// The note generation pipeline is transcript -> Gemma -> SOAP note. Entity
/// extraction was tested and rejected (2026-03-26) -- direct transcript input
/// beat the entity-based pipeline. See sensorium/CLAUDE.md.
///
/// IMPORTANT: Do not use XML tags in prompts -- flutter_gemma's createChat()
/// applies the Gemma chat template internally. XML tags cause garbage output.
class ClinicalPrompts {
  // --- Inpatient (rounding) ---------------------------------------

  /// Generate updated SOAP from the rounding conversation transcript.
  static String updateSoap(
    String previousNote,
    String conversation, {
    int? hospitalDay,
  }) {
    final dayLabel = hospitalDay != null
        ? ' for Hospital Day #$hospitalDay'
        : '';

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
