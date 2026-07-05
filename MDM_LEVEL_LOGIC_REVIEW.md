# MDM Level Logic — Correctness Review vs CMS/AMA 2021–2025

**Purpose:** State exactly what the CMS/AMA Medical Decision Making (MDM) rules
are, what our code currently does, and where it diverges — so a domain reviewer
(e.g. OpenEvidence) can check the *rules* and the *diagnosis* independently.

**Scope:** the on-device billing-level computation in
`sensorium/lib/models/mdm_result.dart` (`MdmResult.fromEntities`). This runs
after note generation on the MDM NER's entities.

**Sources cited (all in-repo):** `lens/detailed_mdm.md` (comprehensive AMA/CMS
guide), `lens/training/MDM_DATA_OFFICIAL_GUIDELINES.md` (data categories, "based
on official sources"), `lens/cheat_sheet.md` (CDI cheat sheet). Where these
disagree, the disagreement is flagged explicitly below.

---

## 1. The CMS/AMA MDM framework (what we believe is correct)

Final MDM level = the level met or exceeded by **at least 2 of the 3 pillars**
(Problems, Data, Risk). Four levels: Straightforward < Low < Moderate < High.
(Equivalently: sort the three pillar levels and take the **median** — the median
of three is exactly the level ≥2 of them reach.)

### Pillar 1 — Number & Complexity of Problems Addressed
Per `detailed_mdm.md` Master Grid (matches the AMA table):
- **Straightforward:** 1 self-limited or minor problem.
- **Low:** 2+ self-limited/minor problems; **OR** 1 stable chronic illness;
  **OR** 1 acute uncomplicated illness/injury.
- **Moderate:** 1+ chronic illness with **exacerbation/progression/side effects**;
  **OR 2+ stable chronic illnesses**; **OR** 1 undiagnosed new problem with
  uncertain prognosis; **OR** 1 acute illness with systemic symptoms; **OR** 1
  acute complicated injury.
- **High:** 1+ chronic illness with **severe** exacerbation; **OR** 1 acute/chronic
  illness/injury posing a threat to life or bodily function.

**Key point:** Problems is **count-and-combination based, not a single max.**
The distinction between 1 stable chronic (Low) and **2+ stable chronic (Moderate)**
is a *count*.

### Pillar 2 — Amount & Complexity of Data
Three data **categories** (`MDM_DATA_OFFICIAL_GUIDELINES.md`):
- **Category 1** — tests / external records / independent historian. Count-based:
  each *unique* test (by CPT), each unique external source, each order, or an
  independent historian = 1 item. (Ordering **and** reviewing the same test = 1.)
- **Category 2** — provider's **independent interpretation** of a test
  (imaging/EKG/tracing; not labs, not reading someone else's report).
- **Category 3** — **discussion** with an external physician/QHP (different tax ID).

Data level from categories:
- **Minimal/None:** (Straightforward).
- **Limited (Low):** meet **1 of 2** — Category 1 with **2** items, **OR** an
  independent historian.
- **Moderate:** meet **1 of 3** — Category 1 with **3** items, **OR** Category 2,
  **OR** Category 3.
- **Extensive (High):** meet **2 of 3** categories.

So a **single** Category-2 *or* Category-3 element = **Moderate** data. Category 3
alone is **Moderate, not High.** High requires **two** categories.

### Pillar 3 — Risk of Complications/Morbidity/Mortality
Level = the **single highest-risk** management decision (max is correct here):
- **Low:** OTC drugs; minor surgery, no risk factors; PT; IV fluids.
- **Moderate:** **prescription drug management** (start/continue/discontinue);
  minor surgery with risk factors; elective major surgery without risk factors;
  treatment limited by social determinants of health.
- **High:** drug therapy needing intensive toxicity monitoring; major surgery with
  risk factors / emergency surgery; decision to hospitalize/escalate; parenteral
  controlled substances; DNR/de-escalation.

---

## 2. What our model's labels mean
- `PROBLEM_MINIMAL` = self-limited/minor problem.
- `PROBLEM_LOW` = **stable chronic illness** or acute uncomplicated
  (cheat_sheet Part 1A: "Hypertension, stable on lisinopril" = LOW).
- `PROBLEM_MODERATE` = chronic w/ exacerbation/progression; undiagnosed new;
  acute w/ systemic symptoms.
- `PROBLEM_HIGH` = severe exacerbation / threat to life/bodily function.
- `DATA_CAT1/CAT2/CAT3` = CMS Category **1/2/3** (above).
- `RISK_LOW/MODERATE/HIGH` = the risk level of a management decision.

---

## 3. What the code does now (`mdm_result.dart`) and where it's wrong

### Overall (median of the 3 pillar levels) — **CORRECT.**
Median of three = the level ≥2 pillars reach = the CMS 2-of-3 rule. ✔

### Risk (`_determineRiskLevel`) — **CORRECT.**
Any `RISK_HIGH`→High, else any `RISK_MODERATE`→Moderate, else any `RISK_LOW`→Low.
Risk is genuinely a max; this matches CMS. ✔

### Problems (`_determineProblemLevel`) — **WRONG (undercodes).**
Current code: any `PROBLEM_HIGH`→High; else any `PROBLEM_MODERATE`→Moderate;
else any `PROBLEM_LOW`→Low; else Straightforward. It is a **max over single
entities** and **ignores counts**. Two concrete errors:
1. **2+ `PROBLEM_LOW` should be Moderate** ("2+ stable chronic illnesses = Moderate").
   Code returns **Low.** ← this is the bug that undercodes multi-chronic patients.
2. **2+ `PROBLEM_MINIMAL` should be Low** ("2+ self-limited/minor = Low"); a single
   `PROBLEM_MINIMAL` should be Straightforward. Code returns Straightforward for
   any number of MINIMAL (they never trigger Low).

Correct logic:
```
HIGH         if count(PROBLEM_HIGH) >= 1
MODERATE     else if count(PROBLEM_MODERATE) >= 1  OR  count(PROBLEM_LOW) >= 2
LOW          else if count(PROBLEM_LOW) >= 1        OR  count(PROBLEM_MINIMAL) >= 2
STRAIGHTFWD  else if count(PROBLEM_MINIMAL) >= 1
(none)       else
```

### Data (`_determineDataLevel`) — **WRONG.**
Current code: any `DATA_CAT3`→High; else any `DATA_CAT2`→Moderate; else any
`DATA_CAT1`→Low. Errors:
1. **`DATA_CAT3` alone should be Moderate, not High.** (High needs 2 of 3
   categories.) ← overcodes.
2. **`DATA_CAT1` ignores the count.** 3+ unique Cat-1 items = **Moderate**; exactly
   2 = Low; 1 = insufficient. Code returns Low for any Cat-1 presence.
3. **High is never reached correctly** (should require **2 of 3** categories, e.g.
   Cat1≥3 **and** Cat2, not a single Cat3).
4. `DATA_CAT2` alone → Moderate is the one case that is accidentally right.

Correct logic (count **unique** Cat-1 items):
```
cat1 = unique Category-1 items ; cat2 = (#CAT2 >= 1) ; cat3 = (#CAT3 >= 1)
categoriesMet = (cat1 >= 3) + cat2 + cat3
HIGH      if categoriesMet >= 2
MODERATE  else if (cat1 >= 3) OR cat2 OR cat3
LOW       else if cat1 >= 2
(minimal) else
```
(Caveat: our NER doesn't separately flag "independent historian," and can emit
duplicate/fragmented Cat-1 spans; "unique" counting needs dedup by test/source.)

---

## 4. Worked example — the demo patient (4 real runs, via the MDM server /test)

Same patient, 4 Gemma-generated notes. Entities from the deployed model:

| Run | PROBLEM entities | DATA | RISK |
|-----|------------------|------|------|
| A | 4× LOW (HTN, hyperlipidemia, hypothyroid, depression) | CAT1 ×3 | MODERATE |
| B | 4× LOW | CAT1 ×4 | MODERATE |
| C | 1× MODERATE (HTN) + 3× LOW | CAT1 ×7* | MODERATE |
| D | 4× LOW | CAT1 ×5* | MODERATE |
(*some Cat-1 spans are fragmented/duplicated; unique tests ≈ LDL, TSH, BP.)

**Current code output:** A,B,D → Problems=Low → **Overall Low**; C → Problems=Moderate
→ **Overall Moderate**. i.e. it flips, decided entirely by whether the HTN entity
happens to be tagged LOW vs MODERATE (Gemma wording noise).

**Correct CMS output (all 4 runs):**
- Problems = **Moderate** (2+ stable chronic illnesses; 4 of them).
- Risk = **Moderate** (prescription drug management).
- Data = **Low** (≈2 unique Cat-1 tests; would be Moderate at 3 unique).
- Overall = 2 of 3 at Moderate (Problems + Risk) = **Moderate**, every run.

So the clinically correct, stable answer is **Moderate**; the current code
undercodes 3 of 4 to Low and is unstable, purely because Problems uses max-severity
instead of the CMS count rule.

---

## 4b. External review outcome (OpenEvidence, 2026-07-05)

The framework in §1 and the diagnosis in §3–§4 were **confirmed**, with one
correction:

- **Confirmed:** 2-of-3 overall; Problems count-based with **2+ stable chronic =
  Moderate**; **Category 3 alone = Moderate** and **High Data = 2 of 3 categories**;
  Category 1 counts **2 = Low, 3 = Moderate**; "unique test" defined by CPT (a
  panel counts once); prescription drug management incl. "continue" = **Moderate
  risk**; worked example = **Moderate (99214/99204)**. Added nuance: uncontrolled
  HTN = "chronic illness with mild exacerbation" = Moderate on its own; it only
  reaches High with a threat to life/bodily function AND Data also reaching High.
- **Correction (Data, Category 1 counting):** OpenEvidence states that **ordering
  a test and later reviewing its result count as TWO separate Category-1 items**,
  not one.
  ⚠️ **This conflicts with our own `lens/training/MDM_DATA_OFFICIAL_GUIDELINES.md`**
  ("Ordering + reviewing same test = 1 point total (not 2)") — which is the
  convention the MDM NER was annotated under. This is one of the genuinely
  contested points in 2021 E/M coding. Resolution pending; it does NOT change the
  demo patient (overall = Moderate via Problems + Risk regardless of Data level).
  Because our NER emits Cat-1 *spans* (already reflecting the annotation
  convention), the level logic counts emitted Cat-1 entities; the order-vs-review
  convention is an annotation-time decision, not a level-logic one.

## 5. Questions for the reviewer (OpenEvidence)
1. Confirm **2+ stable chronic illnesses = Moderate** problems (not Low).
2. Confirm **Category 3 alone = Moderate** data (not High), and **High data
   requires 2 of 3 categories**.
3. Confirm **Category 1 counting**: 2 unique items = Low, 3 = Moderate; ordering +
   reviewing the same unique test = 1 item.
4. Confirm **prescription drug management (incl. "continue")** = Moderate risk.
5. Confirm the **2-of-3 / median** aggregation.
6. Flag any place our label taxonomy can't capture a rule (e.g. independent
   historian is a Cat-1 item but has no dedicated label; "unique test" dedup).

## Appendix — in-repo doc inconsistencies found (need reconciliation)
- `cheat_sheet.md` **line 189–190** ("Limited(LOW): Category 1 3+ elements OR
  Category 2" / "Minimal: Cat1 1–2 elements") contradicts its **own line 138**
  ("Category 1 … Need 3+ for Moderate"), `detailed_mdm.md`, and
  `MDM_DATA_OFFICIAL_GUIDELINES.md`. The latter three agree: **Cat1 2=Low, 3=Moderate;
  Cat2 alone=Moderate; Cat3 alone=Moderate; High=2 of 3.** Treat line 189–190 as an
  error.
- `cheat_sheet.md` **line 211** ("LOW problems: 2+ LOW") contradicts **line 210**
  ("MODERATE: 1+ MODERATE **or 2+ LOW**"). Authoritative reading: **2+ stable
  chronic (LOW) = Moderate**; **2+ self-limited/minor (MINIMAL) = Low**.
