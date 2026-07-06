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

  /// Sim-mode demo transcript: a short excerpt in the shape of a real
  /// code-sim transcription (unattributed, overlapping team speech).
  static const String simTranscript = '''
What brought you in today? My chest hurts.
Can we get EKG leads on him? And maybe turn up the oxygen please.
That's like the tombstone. Is he having a heart attack?
Can we give him nitro, please? And aspirin.
Heart rate's 37, and BP is 81 over 53.
Atropine. Atropine. You can give atropine, one milligram.
Can we pace him? Let's do it.
Heart rate's coming up. Blood pressure's up too.''';

  /// Sim-mode demo debrief (six-section shape, matching Stage 9 output).
  static const String simFeedback = '''
## 1. Case Summary & Timeline
STEMI with complete heart block. [00:30] chest pain recognized, [01:10] EKG
obtained, [02:40] nitro + aspirin given, [05:20] atropine 1mg, [07:45]
transcutaneous pacing with capture.

## 2. Taskwork
Appropriate ACLS bradycardia pathway: atropine before pacing. Nitro given
despite hypotension — review contraindications.

## 3. Teamwork & Communication
Clear closed-loop on atropine dosing. Role clarity degraded during pacing
setup.

## 4. Strengths
- [05:20] Correct atropine dose with closed-loop confirmation.
- [07:45] Team verified electrical capture before trusting the monitor.

## 5. Growth Areas
- [02:40] Verify blood pressure before nitrates in inferior STEMI.
- [06:30] Assign a dedicated timekeeper for repeat atropine dosing.

## 6. Key Teaching Points
- Bradycardia + hypotension: pacing readiness before the second atropine.
- Nitrates are contraindicated in hypotension.''';
}
