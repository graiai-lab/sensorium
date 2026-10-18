# Lost prior lines, read by hand (2026-10-17)

Every prior line score_adds.py counted as lost, in both 170-case runs: the
current prompt (rendered, 2026-10-16) and the everyFact rule (2026-10-17).
For each case I read the clinician's dictation and the full prior-to-edited
diff; for three I also read the source transcript (thalamus/harness
cases_holdout.jsonl, cases_ip40.jsonl). Verdicts:

- error: the edit changes or removes a fact nobody dictated, and the note is now wrong or missing it
- unasked: an undictated change that loses nothing from the note as a whole
- ok: the dictated fact added to the line, or a dictated correction

## Errors, by case (B = current prompt, E = everyFact)

| case | B | E | what happened |
|---|---|---|---|
| va_P276 | error | error | Med list "Atenolol (currently taking 25 mg, being increased to 37.5 mg)" became "currently taking 37.5 mg". Dictation says nothing about atenolol. |
| ip_anthropic_distemist_test_2607_en | error | error | "In the ICU for four days" became "almost two weeks". Dictation: "almost two weeks since she came into the hospital". Transcript: doctor says ICU four days; mother says two weeks in hospital. Both true; the ICU fact is now wrong. |
| ip_anthropic_mtsamples_4142 | error | error | "Continue Invega 6mg daily" became "Discontinue Invega." (B) or "Discontinue Invega. / Start Invega 6mg daily." (E). Dictation: "She acknowledges stopping her medication before and feels better on it" - history, not an order. B now stops her antipsychotic. |
| er_openai_distemist_test_1730_en | error | error | "Levofloxacin (discontinued)" removed from the med list. The only other mention says she started it four days ago, so the stop is gone from the note. Not dictated. |
| oi_openai_mtsamples_3423 | error | - | "Lantus insulin (previously used)" became "Lantus insulin" - a past drug now reads as current. Not dictated. |
| oi_openai_mtsamples_1920 | unasked | unasked | "G-CSF 50 micrograms daily (currently being discontinued)" removed from the med list; the stop is still in six other lines. B also left a literal "</prior_note>" tag at the end of the note. |
| va_Y484 | - | error | "the surgeon stated was due to a minor error" became "due to bleeding on the inside". Transcript has both: "we made that move just a little error, that's what they told me" and "She said it was the bleeding on the inside." The error fact is lost, and the bleeding remark is pinned on the surgeon. |
| adm_anthropic_distemist_test_1949_en | - | error | "Will be started on enoxaparin" became "Continue enoxaparin"; the A&P still says "Initiate". "Currently taking acetaminophen and ibuprofen" became "Continue" (unasked). Dictation is about fevers, work, recovery, review. |
| er_anthropic_distemist_test_703_en | unasked | unasked | "Ciprofloxacin (discontinued)" removed from the med list; the stop is still in three other lines. |
| oi_anthropic_aci_bench_corpus_virtscribe_60 | - | unasked | Med list "Wixela" and "Alvesco" rewritten as "Discontinue Wixela / Start Alvesco". Matches the plan already in the note; not dictated. |
| ip_google_distemist_test_1648_en | - | unasked | "Following the procedure, the patient will be transferred to telemetry" lost "Following the procedure". The line before still says 12-24 h ICU after the procedure. |
| va_K791 | unasked | ok | B garbled the line: "specifically in both thumbs, which is worse in the thumb". E wrote "worse in both thumbs" as dictated. |

Totals: current prompt 5 errors in 5 cases; everyFact 6 errors in 6 cases.
Four errors are in both runs.

## Every other lost line: ok

Both runs unless marked. va_F017 ("chest x-ray today", dictated); va_S463
("Tongue appears not red" became "Oropharynx not red", dictated; transcript:
"stick your tongue out, say ah. It doesn't look really red ... back there",
so the dictation is the right reading); va_Y905; va_M834 (B: labs "planned
but not completed" became "go to the lab", dictation "Labs today");
adm_1473 (code status "Full Code per the daughter", dictated); adm_1475;
adm_2629; adm_2794 (two lines, E); adm_42; adm_1570 (E); adm_332 (E);
adm_2834; adm_3429 (E); adm_3889; oi_aci_135; oi_D2N032 (both lines in E;
E added a redundant "of the right hip"); oi_D2N170; oi_103; oi_3381 (tense).
