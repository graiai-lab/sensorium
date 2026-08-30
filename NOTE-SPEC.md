# Note specification

What a generated note is, section by section, and how each rule is enforced.

This document exists because we did not have it. Every defect found so far got a new rule
bolted onto the prompt, which is now six rule blocks and a palette, and the defects
persisted. Nothing said what a note *is*, so nothing said what a defect *is*, so each one
was argued case by case.

**Status: DRAFT. Not yet ratified. Nothing is built from it yet.**

---

## 1. The contract

**Conversation in, note out. Anything said in the conversation may go in the note. Anything
else may not.**

This is the whole contract, and it decides what counts as a defect.

Out of scope, and therefore not defects:
- A medication list the patient handed over on paper and nobody read aloud.
- Vital signs measured but never spoken.
- An examination performed in silence.
- Past history, allergies or family history nobody discussed.
- Orders placed on a computer without being said.

In scope, and therefore defects:
- Anything in the note that was not said (§4.1).
- Anything said and clinically relevant that is not in the note (§4.2).
- Anything said whose meaning the note changes (§4.3).

The note is a record of one conversation. It is not the chart, and it must not pretend to be.

---

## 2. The enforcement principle

**A rule the model reliably follows may live in the prompt. A rule it does not must be
enforced mechanically. We cannot predict which is which, so any rule whose violation is
mechanically detectable is enforced mechanically, regardless of whether the prompt also
states it.**

The evidence for this is not theoretical.

**Section order.** Five interventions — rule text, emphasis, a worked example demonstrating
the order, deleting the competing rules, and sampling — produced **0% compliance across 560
notes**. `render_note` produced **100%** and never rewrote clinical text.

**Rules the shipped prompt already states, in writing, and that were violated anyway** in
the 40-encounter device run (`thalamus/reports/`):

| the prompt says | violated in |
|---|---|
| "Choose from, and name it exactly as: [23 domains]" | 10/40 |
| "A system with no problems addressed does not appear. Never list a system just to fill the outline." | 5/40 |
| "Name medications specifically — never render as 'new medication' or 'medication for X'" | 7/40 |
| "NEVER write a placeholder of any kind in this line" (Vitals) | 2/40 |
| "ALWAYS in that order, abbreviated T, BP, HR, RR, SpO2 and Wt" | 1/40 |
| "record the exam findings the clinician actually stated" | 8/40 |
| "NEVER attach a date... unless that date is explicitly stated" | 1/40 |

**Rules the prompt states that were followed perfectly:**

| the prompt says | violated in |
|---|---|
| "Do NOT emit a separate `## Assessment` or `## Plan` heading" | 0/40 |
| "ROS: include each system only with its stated content" | 0/40 |

We do not have a theory that predicts which column a new rule lands in. Until we do, the
prompt is where we ask, and the renderer is where we enforce.

Three enforcement tiers, named in every rule below:

- **[M] model** — requires judgement about meaning. Only the model can do it. Measured, never
  assumed.
- **[R] renderer** — mechanically checkable against the transcript. `note_renderer.dart` may
  only delete contentless text or move whole sections; it never rewrites clinical prose.
- **[S] scorer** — not fixable, but must be counted, so we know whether a change helped.

---

## 3. Sections

Order is fixed and enforced by the renderer (APSO: reason, plan, then supporting detail).
Every section is **omit-if-empty**: a section with nothing to say is absent, never present
with a placeholder.

### Reason for Visit
- **In**: 1–2 sentences naming what drove this encounter. May be synthesised from context.
- **Out**: a list of every topic that came up.
- **Empty**: this section and Assessment and Plan are the only two that always appear.
- **Enforcement**: [M]

### History of Present Illness / Interval History
- **In**: one narrative paragraph of the clinically relevant history stated in this
  conversation, including trajectory, prior workup, and pertinent negatives that were
  explicitly raised.
- **Out**: tangential life detail. Anything not said. Exam findings. Plan items.
- **Empty**: omit.
- **Enforcement**: [M]

### Past Medical History
- **In**: conditions the patient has or had, as explicitly stated.
- **Out**: conditions inferred from a medication or a symptom. Conditions named as a worry, a
  risk, an analogy, or something being ruled out. Family members' conditions.
- **Empty**: omit. If no past history was discussed, there is no PMH section, and that is
  correct, not a gap.
- **Enforcement**: [M] for the include/exclude judgement. [R] for "no PMH entry may name a
  condition absent from the transcript."

### Past Surgical History · Allergies · Family History · Social History
- **In**: only what was stated. Social History covers tobacco, alcohol, drugs, housing, work,
  and who the patient lives with, when discussed.
- **Out**: a spouse's or partner's conditions are not Family History.
- **Empty**: omit.
- **Enforcement**: [M]

### Medications
- **In**: every drug named, with dose and status as stated. Dose changes written as
  "<Med> <dose>, increased to <new dose> at this visit".
- **Out**: any dose not stated. Any drug not named. Never "medication for X" or "a new
  medication" — if the name was not said, the drug does not get a line.
- **Empty**: omit. If the list was on paper and never read aloud, this section is absent,
  and the note must not gesture at a list it does not have ("continue current medications"
  pointing at nothing).
- **Enforcement**: [R] every dose must appear in the transcript. [R] no unnamed-drug
  placeholder. [M] the rest.

### Review of Systems
- **In**: only systems whose symptoms were explicitly discussed, with the stated content.
- **Out**: a system listed to fill the section. A finding filed under a system it does not
  belong to.
- **Empty**: omit.
- **Enforcement**: [R] valid system names. [M] the mapping of a symptom to its system.

### Physical Exam
- **In**: findings the clinician stated out loud, each labelled with its system. A `**Vitals:**`
  line first, T/BP/HR/RR/SpO2/Wt in that order, only those with a stated measured value.
- **Out**: **any finding not spoken.** A manoeuvre being audible in the transcript is not a
  finding. "Deep breath" followed by "good" is not "lungs clear to auscultation". Patient
  reports are history, not exam. Clinician impressions ("blood pressure's been good") are not
  measured values.
- **Empty**: omit, including the Vitals line. A visit where the clinician examined in silence
  has no Physical Exam section, and that is correct.
- **Enforcement**: [R] every vital value must appear in the transcript, or the line is
  dropped. [R] no placeholder rows. [M] the distinction between a stated finding and an
  inferred one — this is the hardest rule in the document and the one most often broken.

### Data
- **In**: resulted values only, under named subsections: Labs, Imaging, Micro, I/Os,
  Lines/Devices.
- **Out**: vitals. Pending things. Absent subsections.
- **Empty**: omit.
- **Enforcement**: [R] every value and every date must appear in the transcript.

### Assessment and Plan
- **In**: a 2–4 sentence summary paragraph, then a numbered list by organ system, problems
  named under each with their assessment, plan items as sub-bullets under the problem they
  treat.
- **Out**: a system with no problem addressed. A plan item with no problem above it. A domain
  not on the 23-item menu. A separate Assessment or Plan heading.
- **Empty**: never. This section and Reason for Visit always appear.
- **Enforcement**: [R] valid domain names, no empty systems, no orphan plan items. [M] the
  assessment of each problem, and which domain a problem belongs to.

### Status words
A problem's assessment says what the clinician said about it. Where they said nothing,
the problem is named without a status. **"Stable" is not a default.** It appeared 42 times
in 181 problem lines, including on a laryngeal cancer under active radiation, an A1c of 8.7
and rising, and a fall from the previous week.
- **Enforcement**: [R] drop a bare status token with no stated support.

---

## 4. What counts as a defect

Three classes. Each is countable, and the scorer must report all three separately.

### 4.1 Present but not said
Anything asserted that no speaker said. Measured 32 times in 40 notes.

The failure is not random. **It fills in where the transcript shows an action happened but
not what came of it.** Proven by three controls in the same corpus: doctor auscultates and
says only "good" → "Lungs clear to auscultation"; doctor says "your lungs sound good" →
recorded correctly; no examination at all → nothing invented.

Subclasses, all counted separately: exam findings, vital signs, doses, dates, diagnoses,
orders, causation, acuity, sex, speaker attribution.

### 4.2 Said but absent
Anything clinically relevant that was said and is not in the note.

The dominant shape: **a fact is spoken, lands in the history paragraph, and never reaches the
plan.** Hypoglycaemia was raised in 5 encounters and is absent from the assessment in all 5,
including 43 mg/dL with unawareness and a syncopal episode on glyburide in a note whose plan
restarts glyburide. Also: a heart rate of 38 in sleep, waking unable to breathe, and the
reason attached to an order where the order survives and the reason does not.

### 4.3 Said but changed
Anything whose meaning the note alters. "Not in the groin" becomes groin. "I can't put any
weight on" (cannot gain weight) becomes trouble walking. The clinician says "no tremor" and
the note says tremor. A caregiver's words become the patient's. A superseded decision wins
over the revision.

---

## 5. What the scorer must measure

Today it measures critical-fact capture, which is §4.2 only, and partially. **A note scores
well while asserting a normal abdomen nobody touched.** That is why a prompt could read as
+42 critical facts on the pod and lose four Assessment and Plans on the phone.

Minimum for a change to be evaluable:

1. **Traceability** (§4.1) — every number and every exam finding in the note appears in the
   transcript. Deterministic. Catches all five bad Vitals lines.
2. **Carry-through** (§4.2) — a symptom in the history paragraph appears in the plan or is
   explicitly dismissed. Catches all five dropped hypoglycaemias.
3. **Fidelity** (§4.3) — sampled and read, until we know how to detect it mechanically.
4. **Structure** — the existing `score_structure.py` checks, extended to the [R] rules above.

A change is not evaluated on one axis. Every arm reports all four, and a gain on one that
costs another is not a gain.

---

## 6. Open, and mine to resolve before this is ratified

- §4.1's 32 instances were classified by hand with no written definition. They need
  re-counting against §4 now that one exists.
- §4.3 has no mechanical detector and may not get one.
- The map-reduce path has never run on device with this prompt. Its output must satisfy this
  spec too, and nothing has checked that.
- Whether the [M] rules in §3 can be moved by prompting at all is unmeasured. Section order
  could not be. If they cannot, they become [R] or they become known limits.
