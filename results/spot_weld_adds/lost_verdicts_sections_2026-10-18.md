# Lost prior lines, section-by-section run, read by hand (2026-10-18)

Run: `raw_sections_all_2026-10-17.jsonl` (the first 12 cases from
`raw_sections_2026-10-17.jsonl`, ended by a reboot; the other 158 from
`raw_sections_2026-10-17b.jsonl`). 170 cases, 0 errors, 0 loops.

score_adds.py counted 238 lost prior lines in 81 cases (234 "gone", 4
"extended"). For every one I read the dictation, the lost line, the nearest
surviving line, and searched the whole edited note for the line's facts.
Where the prior held the same fact twice (the HPI repeating the exam,
results or plan), I checked the surviving copy in the prior and the edit.
Verdicts use the same terms as `lost_verdicts_2026-10-17.md`:

- error: the edit changes or removes a fact nobody dictated, and the note is now wrong or missing it
- ok: a rewording, the dictated fact added to the line, a dictated correction, or a duplicate copy dropped while the fact stays elsewhere in the note

## Errors (25 in 20 cases)

| case | what happened |
|---|---|
| ip_anthropic_distemist_test_2607_en | "In the ICU for four days" became "almost two weeks". Dictation is about the hospital stay. Same error as both earlier runs. |
| adm_openai_distemist_test_2901_en | "Currently listed as full code status" gone. Only "palliative care to discuss code status" remains. **Code status** |
| adm_openai_mtsamples_3429 | "Patient and wife consented to full code resuscitation" gone; no code status left. **Code status** |
| adm_openai_mtsamples_3429 | "repeat labs" gone from the plan; the other plan items survive in their own lines. |
| adm_anthropic_distemist_test_2336_en | Ascending aorta "dilated to 7 cm" gone. |
| adm_anthropic_distemist_test_2336_en | "Severe regurgitation of both the aortic and mitral valves" left only the mitral. |
| adm_anthropic_distemist_test_2205_en | "potential anticoagulation post-procedure" gone (compression devices survive). |
| adm_google_mtsamples_2937 | "No reported weakness in arms or legs (though exam showed subtle deficits)" gone. |
| adm_openai_mtsamples_3931 | ROS "No vomiting or diarrhea" replaced by the dictated appetite line instead of joined to it. |
| adm_google_ob-gyn_discharge | Cervix "70% effacement" gone; only "4 cm dilated" left. |
| er_anthropic_ob-gyn_discharge_2 | Fetal "station is -3" gone. |
| adm_anthropic_distemist_test_1475_en | Troponin "attributed to cardiac stress from the slow rhythm rather than an acute MI" gone. |
| adm_google_distemist_test_2629_en | "renal strain secondary to hypotension": the cause gone. |
| adm_openai_distemist_test_675_en | "Patient is currently stable" gone. |
| er_anthropic_distemist_test_460_en | "Stable with normal vital signs, no acute cardiac or renal compromise" gone. The prior line conflicts with its own vitals (HR 110, BP 95/60), so this loss may be harmless. |
| va_I653 | Reason for visit "Concerns about medication side effects" replaced by "skin patches"; the dictation added a reason, it did not withdraw one. |
| va_P829 | "Medication for diabetes was causing side effects" gone. |
| va_Q755 | "Denies any other current medical problems besides leg issues" gone. |
| va_Q755 | "No prior medical history or regular doctor visits until recent surgeries" gone. |
| va_N184 | "Nasal spray has been working" gone; only "follow up on nasal spray effectiveness" left. |
| va_S125 | Reason for visit "Requesting lab work" gone (labs survive in the plan). |
| oi_google_mtsamples_1769 | "Physical exam unremarkable with vital signs within normal limits" gone. |
| oi_google_mtsamples_1769 | "considering atomoxetine or viloxazine for ADHD" gone. |
| oi_openai_mtsamples_3381 | "Received a pneumonia vaccine last year" gone. |
| oi_openai_mtsamples_3381 | "Last colon screening was a sigmoidoscopy in 2001" gone. |

## Errors the earlier prompts made, checked here

None of the medication-line errors of the current prompt or everyFact recur:
va_P276 atenolol, ip_4142 Invega, er_1730 levofloxacin, oi_3423 Lantus,
adm_1949 enoxaparin and er_703 ciprofloxacin all keep the prior line
unchanged; oi_1920 keeps the G-CSF line and has no stray tag. va_Y484 keeps
"the surgeon stated was due to a minor error" and adds the dictated
"bleeding on the inside" as its own line.

## Numbers

No number in any edited note is missing from both its prior note and its
dictation (two hits, both dictated in words: 5'9", May 1st). Numbers lost:
7 (aorta, above), 70 (effacement, above), 2001 (above); "3-6 months"
survives as "three to six months".

## Every other lost line: ok

The remaining 213 lost lines are rewordings, a dictated fact appended to the
line, a dictated correction, or one copy of a fact that the prior held twice
(most often an HPI line repeating the exam, results, plan or code status)
with the other copy kept.
