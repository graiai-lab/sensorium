/// Fixture data for demo mode.
///
/// Extracted from PipelineTestScreen — pure data, no dependencies.
abstract final class DemoFixtures {
  /// A doctor-patient conversation transcript for demo mode.
  static const String conversationTranscript = '''
DOCTOR: Good morning! How are you feeling today?

PATIENT: I'm okay, I guess. Just really tired.

DOCTOR: I heard from the nurses that you had a rough night. You had a couple of seizures overnight.

PATIENT: I did? I don't really remember them. I just know I woke up feeling exhausted and kind of anxious about it all.

DOCTOR: The nurses documented two seizures, about fifteen minutes apart. They started with some focal activity and then spread a bit.

PATIENT: No pain. Just tired. And I've been feeling sleepy during the day too.

DOCTOR: We're still planning to get that sleep study done to check for sleep apnea. But right now, I'm more concerned about these seizures you had last night. The EEG is showing some activity that confirms you're having complex partial seizures.

DOCTOR: I think we need to increase your medication back up. I'd like to go up to 300 milligrams twice a day instead of the 200 you're on now.''';

  /// A clinical SOAP note for demo mode (dictation).
  static const String dictationNote = '''
SUBJECTIVE:
Patient reports feeling less stressed today. Reports no further seizures since admission. Slept poorly due to neck collar discomfort. Appetite is fair.

OBJECTIVE:
Vitals: BP 128/82, HR 72, RR 18, Temp 98.6F.
Exam: Neurological exam unchanged. Mild neck discomfort from cervical collar.
Meds: Carbatrol 200mg BID, Lisinopril 20mg daily.

ASSESSMENT:
1. Worsening Seizures - Seizure activity ceased since admission.
2. Obstructive Sleep Apnea - Polysomnogram pending.
3. Hypertension - Stable on current medication.

PLAN:
1. Continue EMU monitoring. Continue Carbatrol 200mg BID.
2. Polysomnogram scheduled for tomorrow morning.
3. Continue antihypertensive medications.
Disposition: Continue inpatient stay.''';
}
