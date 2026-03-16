/// Prompt templates for clinical note generation.
///
/// Two input modes:
/// - Entity-based: entities from conversation NER + prior note -> updated SOAP
/// - Transcript-based: raw transcript + prior note -> updated SOAP (fallback)
///
/// IMPORTANT: Do not use XML tags in prompts -- flutter_gemma's createChat()
/// applies the Gemma chat template internally. XML tags cause garbage output.
class ClinicalPrompts {
  // --- Entity-based prompts (primary -- conversation mode) -------

  /// Generate/update a SOAP note from extracted entities.
  /// This is the primary prompt used in the entity->note pipeline.
  static String updateSoapFromEntities(
    String formattedEntities,
    String previousNote, {
    int? hospitalDay,
  }) {
    final dayLabel = hospitalDay != null
        ? ' for Hospital Day #$hospitalDay'
        : '';

    if (previousNote.isEmpty) {
      return '''
Medical scribe. Write a SOAP note$dayLabel from these entities extracted from a patient conversation.

ENTITIES:
$formattedEntities

Rules:
SUBJECTIVE: Narrative from patient-reported entities (SYMPTOM, ALLERGY).
OBJECTIVE:
- Vitals: Include VITAL entities, or write "Vitals: pending".
- Physical exam: Include FINDING entities. If none, write "Deferred".
- Labs/imaging: Include LAB_TEST entities. If none, omit.
- Medications: Include MEDICATION entities.
ASSESSMENT: Numbered problem list from CONDITION entities.
PLAN: Numbered plan items from PROCEDURE entities and clinical context.

Do not invent information not in the entities. Use standard medical abbreviations.

SOAP Note:''';
    }

    return '''
Medical scribe. Update this SOAP note$dayLabel with new entities from a patient conversation.

PREVIOUS NOTE:
$previousNote

NEW ENTITIES:
$formattedEntities

Rules:
SUBJECTIVE: Replace with patient-reported info from new entities.
OBJECTIVE:
- Vitals: Update with VITAL entities, or leave as "pending".
- Physical exam: Carry forward, update with FINDING entities.
- Labs/imaging: Only new LAB_TEST entities. Do not carry forward old values.
- Medications: Carry forward. Add/remove per MEDICATION entities.
ASSESSMENT: Carry forward. Update with CONDITION entities.
PLAN: Carry forward. Update with PROCEDURE entities and clinical context.

Do not remove information not contradicted by new entities.

Updated SOAP Note:''';
  }

  // --- Transcript-based prompts (fallback / inpatient) ----------

  /// Generate updated SOAP from transcript (when NER is unavailable).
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

Update this SOAP note$dayLabel based on the rounding conversation below. Follow these rules:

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
