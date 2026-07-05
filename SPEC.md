# Sensorium — Pipeline Specification

## Vision

Sensorium is an on-device Flutter application that captures clinical conversations, generates clinical notes, and provides MDM billing level feedback. Everything runs locally — no cloud APIs.

## Application Workflow

### Two Modes

**Conversation mode**: Doctor-patient conversation is recorded, transcribed, a clinical note is generated directly from the transcript, and billing feedback is provided on the note.

**Dictation mode**: Doctor dictates directly into a note editor, then billing feedback is provided on the note.

### Conversation Mode — Step by Step

1. **Audio capture**: Microphone → VAD segments speech into utterances. Pre-roll buffer (200ms) captures utterance starts. Force-flushes at 10 seconds.
2. **Dual-pass ASR**: Each VAD segment is sent to whisper-distil AND sensevoice in parallel. Both produce text independently.
3. **ROVER fusion**: Two transcriptions are aligned word-by-word via DP (with medical synonym awareness), then confidence-weighted voting picks the best word per slot. Weights: 55/45 whisper-distil/sensevoice. Result: a single fused transcript.
4. **Note generation (NoteGenerationService)**: Transcript → Gemma 4 E4B via flutter_gemma → clinical note. Routes by transcript length:
   - **≤ 17KB** (≈ 5000 tokens): single-pass note-type prompt, tokens stream directly into the note editor.
   - **> 17KB**: map-reduce. TranscriptChunker splits the transcript at speaker-turn boundaries into ~15KB chunks; each chunk is summarized into a partial note (silently); all partials are consolidated by a merge prompt (final merge streams into the editor).
   - **With previousNote** (follow-up, daily SOAP, multi-day inpatient): after today's note is generated, a prior-note-merge prompt combines it with the previous note using section-aware precedence (today wins on conflict; prior persists when today is silent). Final stream is the merged current-state note.
   - Repetition detection every 15 tokens; looping triggers silence + trim.
   - Conversation NER is **not** used — direct transcript → Gemma was found to beat the entity-intermediated pipeline (tested and rejected 2026-03-26).
5. **MDM NER**: Generated clinical note → BPE tokenize (4096 max) → BioClinical-ModernBERT ONNX → `List<MdmEntity>` (PROBLEM/DATA/RISK with severity levels).
6. **MDM billing level**: CMS 2021 rules — highest severity per category, overall = median of three (2-of-3 rule). Levels: Straightforward → Low → Moderate → High.
7. **MDM feedback**: Educational only — identifies weak categories, suggests documentation improvements. Never suggests changing the note.

### Dictation Mode — Step by Step

1. **Audio capture**: Same VAD pipeline.
2. **Single-pass ASR**: MedASR only (no fusion — MedASR dominates dictation, ROVER hurts).
3. **Note editor**: Recognized text appended to note. Clinician edits manually.
4. **Steps 5–7**: Same MDM pipeline on the dictated note.

### Note Types

`NoteType` enum covers six note genres, each mapped to a tailored single-pass prompt in `ClinicalPrompts` (used for the single-pass branch and inside the map-reduce chunk prompt which shares grounding/thoroughness/style rules):

| Note type | Use case | Distinguishing sections |
|---|---|---|
| `outpatientFollowup` (default) | Established outpatient f/u | CC, HPI, ROS, PMH, Meds, SH, FH, PE, A, P |
| `outpatientInitial` | New patient establishing care | Adds PSH, Allergies; comprehensive history |
| `erInitial` | ED encounter | Adds ED Course, MDM (differential), Disposition |
| `admissionHp` | Inpatient admission H&P | Adds PSH, Allergies, Admission Labs/Imaging |
| `inpatientSoap` | Daily hospital progress note | SOAP format, change-focused, skips static history |
| `consultSpecialty` | Specialty consultation | Reason for Consult, Relevant PMH/SH/FH/Meds, Impression, Recommendations |

### Multi-Day Encounters

For hospital patients across multiple days (and for outpatient follow-ups with a prior clinic note), the prior note is passed as `previousNote` to `NoteGenerationService.generateFromTranscript`. A prior-note-merge prompt then combines today's freshly-generated note with the prior note using section-aware precedence rules:

- **Subjective/Objective**: today wins entirely (interval content).
- **Assessment/Plan**: accumulate problems and plan items; today's assessment for each problem, combined plan items from today + prior unless today explicitly resolves or replaces.
- **Medications / PMH / PSH / SH / FH / Allergies**: accumulate (historical, only grow). Meds in prior but silent today are treated as ongoing.

This matches standard EHR "copy forward + edit" practice.

### User Interaction Flow

HomeScreen → pick Conversation or Dictation → EncounterScreen → Record (toggle) → [conversation only: Generate] → MDM → Save

Each step is a manual button press — no automatic chaining. The user controls progression through the pipeline.

## Pipeline (Technical)

```
Audio → VAD → ASR (dual-pass ROVER or single-pass MedASR)
  → Transcript
  → NoteGenerationService:
       - TranscriptChunker.needsMapReduce → route single-pass vs map-reduce
       - ClinicalPrompts.<noteType> or chunkNote + mergeChunks → today's note
       - (if previousNote given) ClinicalPrompts.mergeWithPrior → final current-state note
  → Clinical note (streamed token-by-token to the editor during the final stage)
  → MDM NER (BioClinical-ModernBERT + CRF, 21 labels)
  → MDM entities (PROBLEM/DATA/RISK with severity levels)
  → MDM billing level feedback (Straightforward/Low/Moderate/High)
```

### Full-Fidelity Debug Capture (demo builds store everything)

Every pipeline stage's complete output is captured — not just what the UI
shows — so any session can be debugged after the fact:

- **ASR**: each conversation segment keeps its raw per-model hypotheses
  (`TranscriptionSegment.rawHypotheses`: parakeet / medasr / paraformer-en)
  alongside the fused text; each dictation utterance keeps raw MedASR +
  post-processed text (`DictationUtteranceCapture`).
- **Note generation**: every run keeps the exact transcript, every prompt
  sent to Gemma (single-pass / chunk / merge / prior-merge), every
  intermediate chunk partial, the raw streamed output before repetition
  trimming, the final trimmed note, and NumberConsistencyGuard flags
  (`NoteGenerationCapture`, one per run — regenerations accumulate).
- **MDM**: every analysis keeps the exact note text analyzed and the full
  result — all entities with spans/severities and all pillar levels
  (`MdmAnalysisCapture`, one per run).

Persistence is two-layer (models in `lib/models/pipeline_capture.dart`):

1. **Incremental sidecar** — `PipelineCaptureLog` appends each event as a
   flushed JSON line to `<AppDocuments>/debug_captures/<encounterId>.jsonl`
   the moment it completes, so a crashed or unsaved session loses nothing
   already produced. Capture I/O failures never break the pipeline.
2. **Save bundle** — `NoteService.saveEncounter` persists the encounter JSON
   (`<AppDocuments>/encounters/<id>.json`) with the user-facing fields PLUS
   `segments` (incl. rawHypotheses), `noteGenerations`, `mdmAnalyses`,
   `mdmResult`, `dictationUtterances`, `speakerNames`, and `savedAt` —
   everything needed to replay the session, in one file.

Prompt content is a direct port of the `thalamus/prompt_iteration/` v6 prompts, which were iterated and validated on real VA outpatient transcripts (15–70 KB) and multi-day hospitalization test cases. See thalamus project memory for the iteration history.

---

## Stage 1: Conversation NER

**Input**: Plain text transcript (doctor-patient conversation)
**Output**: `List<ClinicalEntity>`

### Contract

```dart
// Input: raw text string
// Output: list of entities with type, assertion, offsets, confidence
class ClinicalEntity {
  final String text;           // e.g., "chest pain"
  final ClinicalEntityType type;  // symptom, medication, condition, etc.
  final String? assertion;     // present, absent, possible, historical, etc.
  final int startOffset;       // character offset in original text
  final int endOffset;
  final double confidence;
}
```

### Entity Types (10)
symptom, medication, condition, finding, allergy, familyHistory, procedure, test, planItem, socialHistory

### Assertions (8)
present, absent, possible, historical, hypothetical, family, ruled_out, working

### Model
- BioClinical-ModernBERT-base (149M params) + CRF head
- 152 BIO labels = 10 types × ~8 assertions × B/I + O
- Max sequence length: 512 tokens
- Model files: `model.onnx` + `model.onnx.data` + `tokenizer.json` + `id2label.json`
- Located at: `lens/ner_v2_model/`

### Inference Path
lens/dart `LensEntityExtractor` → `OrtBridge` (FFI to C wrapper) → ONNX Runtime

### Behaviors

```
Given a transcript containing "Patient denies chest pain"
When conversation NER runs
Then entities should include {text: "chest pain", type: symptom, assertion: "absent"}

Given a transcript containing "Started amoxicillin 500mg three times daily"
When conversation NER runs
Then entities should include {text: "amoxicillin 500mg three times daily", type: medication, assertion: "present"}

Given a transcript containing "Mother had diabetes"
When conversation NER runs
Then entities should include {text: "diabetes", type: familyHistory, assertion: "family"}

Given an empty transcript
When conversation NER runs
Then entities should be an empty list

Given a transcript exceeding 512 tokens
When conversation NER runs
Then it should truncate to 512 tokens without crashing
And still return entities for the truncated portion
```

---

## Stage 2: Entity Formatting

**Input**: `List<ClinicalEntity>`
**Output**: Formatted string grouped into SOAP-relevant buckets

### Contract

Entities are sorted into four buckets:
- **Patient Reports**: SYMPTOM, SOCIAL_HISTORY, ALLERGY, FAMILY_HISTORY
- **Clinical Data**: FINDING, TEST, PROCEDURE, MEDICATION (no change), other
- **Conditions**: CONDITION (excluding absent)
- **Plans/Actions**: PLAN_ITEM, MEDICATION (with change)

Assertions modify display:
- `absent` → "Denies {text}"
- `historical` → "(history of) {text}"
- `hypothetical` → "(hypothetical) {text}"

### Behaviors

```
Given entities [{text: "headache", type: symptom, assertion: "present"},
                {text: "chest pain", type: symptom, assertion: "absent"}]
When formatted for SOAP
Then output should contain "Patient Reports:"
And output should contain "- headache"
And output should contain "- Denies chest pain"

Given an empty entity list
When formatted for SOAP
Then output should be "(No entities extracted)"

Given entities with a CONDITION assertion "absent"
When formatted for SOAP
Then that entity should NOT appear in the Conditions section
```

### Current Location
`Encounter.formattedEntities` (basic version in `encounter.dart`)

---

## Stage 3: LLM Note Generation

**Input**: Raw rounding transcript + optional previous SOAP note + hospital day number
**Output**: SOAP note (plain text)

Pipeline is transcript → Gemma → SOAP note. Conversation NER for note generation
was tested and rejected (2026-03-26): direct transcript input beat the entity
pipeline. MDM NER runs on the generated note for billing feedback only, not for
note construction.

### Contract

```dart
// Prompt construction (transcript-based)
ClinicalPrompts.updateSoap(previousNote, conversation, hospitalDay: 3)
ClinicalPrompts.initialSoap(admissionNote, conversation, hospitalDay: 1)

// Inference
LlmService.generate(prompt) → String (SOAP note)
LlmService.generateStream(prompt) → Stream<String> (token by token)
```

### Model
- Gemma 4 E4B (base model, NOT fine-tuned — fine-tuning made it worse)
- Via flutter_gemma 0.13.0 (Google AI Edge SDK, LiteRT format)
- Pre-exported from `litert-community/gemma-4-E4B-it-litert-lm` (3.65GB)
- 8192 context window, GPU backend
- Generation params: temperature 0.7, topK 40, topP 0.95

### SOAP Sections
- **SUBJECTIVE**: What the patient reports in the conversation
- **OBJECTIVE**: Vitals (pending), physical exam, labs/imaging, medications
- **ASSESSMENT**: Numbered problem list, carry-forward from previous note
- **PLAN**: Numbered plan per problem, carry-forward from previous note

### Behaviors

```
Given a rounding transcript and no previous note
When LLM generates a note
Then output should contain SUBJECTIVE, OBJECTIVE, ASSESSMENT, PLAN sections
And output should NOT contain information not in the transcript or admission note

Given a rounding transcript and a previous note
When LLM generates a note
Then it should carry forward unchanged sections from the previous note
And update only sections discussed in the new conversation

Given the model detects repetition during generation
When repetition is detected
Then generation should stop silently (drain remaining tokens)
And the output should be trimmed to before the repetition started
```

---

## Stage 4: MDM NER

**Input**: Clinical SOAP note (plain text)
**Output**: `List<MdmEntity>`

### Contract

```dart
class MdmEntity {
  final String text;        // e.g., "pneumonia"
  final MdmEntityType type; // problemHigh, dataReview, riskModerate, etc.
  final int startOffset;
  final int endOffset;
  final double confidence;
}
```

### Entity Categories and Levels
- **PROBLEM**: MINIMAL, LOW, MODERATE, HIGH (4 severity levels)
- **DATA**: CAT1 (review/order), CAT2 (independent interpretation), CAT3 (external records)
- **RISK**: LOW, MODERATE, HIGH (3 levels)

### Model
- BioClinical-ModernBERT-base + CRF head
- 21 BIO labels
- Max sequence length: 4096 tokens
- Model files: `model.onnx` + `model.onnx.data` + `tokenizer.json`
- Located at: `lens/server/models/`

### Known Bug: Label Mapping Mismatch
The model outputs labels `DATA_CAT1`, `DATA_CAT2`, `DATA_CAT3` but `MdmEntity.typeFromBioLabel` expects `DATA_REVIEW`, `DATA_ORDER`, `DATA_INDEPENDENT`. Similarly, the model has no `RISK_MINIMAL` label (only LOW/MODERATE/HIGH). The `MdmEntityType` enum has `riskMinimal` which can never be produced.

**Fix required**: Either update `typeFromBioLabel` to accept the actual model labels (CAT1→dataReview, etc.) or update the enum to match the model.

### Behaviors

```
Given a SOAP note containing "Patient has pneumonia requiring hospitalization"
When MDM NER runs
Then entities should include a PROBLEM entity with HIGH severity

Given a SOAP note containing "Ordered CBC and BMP"
When MDM NER runs
Then entities should include DATA entities

Given a SOAP note containing "Continue current medications"
When MDM NER runs
Then entities should include a RISK entity

Given the label "B-DATA_CAT1" from the model
When converted to MdmEntity
Then it should map to a valid MdmEntityType (not fall through to default)
```

---

## Stage 5: MDM Billing Level

**Input**: `List<MdmEntity>`
**Output**: `MdmResult` with per-category and overall billing levels

### Contract

```dart
class MdmResult {
  final List<MdmEntity> entities;
  final MdmLevel problemLevel;   // max severity across PROBLEM entities
  final MdmLevel dataLevel;      // max category across DATA entities
  final MdmLevel riskLevel;      // max level across RISK entities
  final MdmLevel overallLevel;   // median of the three (2 of 3 rule)
}

enum MdmLevel { straightforward, low, moderate, high }
```

### CMS 2021 Rules
- Problem level = highest severity PROBLEM entity found
- Data level = highest category DATA entity found
- Risk level = highest level RISK entity found
- Overall = median of (problem, data, risk) — you need 2 of 3

### Behaviors

```
Given PROBLEM=high, DATA=low, RISK=moderate
When MDM level is computed
Then overall should be moderate (median of [low, moderate, high])

Given no entities at all
When MDM level is computed
Then all levels should be straightforward

Given PROBLEM=high, DATA=straightforward, RISK=high
When MDM level is computed
Then overall should be high (median of [straightforward, high, high])

Given entities from a well-documented note
When MDM result is displayed
Then feedback should identify the weakest category
And suggest what documentation would strengthen it
```

---

## Stage 6: MDM Feedback

**Input**: `MdmResult`
**Output**: Human-readable feedback identifying documentation gaps

### Contract

Feedback is educational only — it NEVER suggests changing the note. It tells the clinician what billing level their documentation supports and what's weak.

### Behaviors

```
Given an MdmResult with DATA level = straightforward
When feedback is generated
Then it should flag DATA as the weakest area
And suggest documenting tests ordered/reviewed or independent interpretation

Given an MdmResult with all categories at moderate or above
When feedback is generated
Then it should show the overall level without gap warnings
```

---

## Stage 7: Spot-Weld Edit (Optional)

**Input**: existing generated note + short dictation describing discrete edits
**Output**: edited note + per-hunk diff + scanner findings, surfaced for clinician review

Spot-weld is an **optional** edit layer that runs AFTER a note is generated (via any of the Stage 3 paths). It is not part of the canonical pipeline. The clinician invokes it explicitly when they want to apply a few targeted changes to an existing note — e.g., walking out of a patient room and dictating "Increase miralax to BID, change Zosyn to meropenem, need to speak to ID."

### Contract

```
Input:
  - priorNote: String (the existing note being edited)
  - dictation: String (the short dictation of edits, typically ≤200 chars)

Output: SpotWeldEditResult
  - editedNote: String (prior note with edits applied)
  - hunks: List<DiffHunk> (contiguous runs of changed lines, each with prior+edited content)
  - findings: List<ScannerFinding> (warnings from the 4 deterministic scanners)
```

### Scanner Findings (4 types)

Ported verbatim from `thalamus/prompt_iteration/spot_weld_scanner.py` (validated against all 15 ward_N_vN test fixtures, zero false positives):

1. **dropped_dictation** — a comma/and-separated chunk of the dictation is not reflected in the edited note's added content. Warning.
2. **dose_sanity** — the dictation directed a frequency change for an existing medication without giving a new numeric dose, but the edited bullet's dose number differs from the prior note's dose number. Warning.
3. **duplicate_service** — a consult service name (GI, ID, IR, cardiology, etc.) now appears in more distinct sections than in the prior note. Info.
4. **contradiction** — Code status / Allergies lines appear more than once, OR DNR/DNI coexists with "full code" anywhere in the note. Warning.

### Model & Prompt

Same Gemma 4 E4B via flutter_gemma as Stage 3. Prompt is `ClinicalPrompts.spotWeld(priorNote, dictation)`, ported unchanged from `thalamus/prompt_iteration/spot_weld.py` `SPOT_WELD_PROMPT_V4`. Includes rule blocks for medication changes, fact updates, problem linkage, and hardened preservation.

### Behaviors

```
Given a prior ward SOAP note and a dictation "Increase miralax to BID, change Zosyn to meropenem, need to speak to ID"
When spot-weld runs
Then the edited note has Miralax frequency changed to BID (dose unchanged)
And Zosyn is replaced with `Discontinue Zosyn.` + `Start meropenem.`
And a `Consult ID.` bullet is added (under the relevant problem or an Unassigned section)
And all other untouched sections are byte-identical to the prior note

Given a dictation with a frequency word but no new dose
When the edited note's medication bullet shows a different dose from the prior
Then the scanner flags dose_sanity with severity=warning
And the review UI surfaces the flag to the clinician

Given an edited note where "Code status: full code" AND "Code status: DNR/DNI" both appear
When the scanner runs
Then it flags contradiction with severity=warning

Given a dictation chunk like "transfuse one unit of packed cells"
When the edited note has no line containing "transfuse" in the added content
Then the scanner flags dropped_dictation with severity=warning
```

### Review UI Contract

- The clinician sees the diff as a list of hunks, each with BEFORE / AFTER content.
- Hunks flagged by the scanner display a severity-colored banner with the finding message.
- The clinician can accept or reject each hunk individually.
- Accepting all hunks commits the edited note to `NoteService`. Any rejected hunks are reverted to the prior-note content.
- Opting out of spot-weld entirely restores the prior note.

### Current Location

- `lib/services/note_editing/spot_weld_scanner.dart` — 4 deterministic scanners (Dart port)
- `lib/services/note_editing/spot_weld_service.dart` — composes Gemma call + scanner + diff
- `lib/services/note_editing/diff.dart` — simple line-based diff → hunks
- `lib/widgets/spot_weld_review_sheet.dart` — modal review UI with per-hunk accept/reject

### Non-Goals

- Voice-dictation capture integration. Initial version takes typed text; voice integration defers until the concurrent DictationAsrService refactor lands.
- Auto-apply. Spot-weld always routes through clinician review before committing.
- Multiple edit passes. Each spot-weld run is independent; no accumulation across dictations.

---

## Integration: Full Pipeline

### Behaviors

```
Given a multi-day hospital encounter with a Day 2 transcript and Day 1 SOAP note
When the full pipeline runs
Then conversation NER extracts entities from the Day 2 transcript
And entities are formatted into SOAP buckets
And Gemma generates an updated Day 2 SOAP note using entities + Day 1 note
And MDM NER annotates the Day 2 note with billing entities
And MDM feedback shows the billing level with gap analysis

Given a dictation encounter (no conversation NER)
When the pipeline runs
Then MDM NER runs directly on the dictated note
And MDM feedback is shown
```

---

## Architecture Constraints

- **All inference on-device**: No cloud API calls. ONNX Runtime for NER, flutter_gemma for LLM.
- **lens/dart package**: Shared between conversation NER and MDM NER. Provides OrtBridge (FFI), BpeTokenizer, BioDecoder, LensEntityExtractor.
- **Native library**: `liblens_ort.so` (C wrapper around ONNX Runtime C API). Reuses sherpa-onnx's bundled `libonnxruntime.so`.
- **Model sizes**: ~600MB per NER model, ~3.4GB for Gemma Q4. Total ~4.6GB on device.
- **No CRF in ONNX**: The ONNX export uses argmax (not Viterbi CRF decode). The BioDecoder fixes orphan I- tags post-hoc.

## Boundaries

### Always do
- Run `flutter test` before committing
- Keep test scopes tight: one behavior per test
- Use the actual inference path (lens/dart, flutter_gemma) — never mock the model

### Ask first
- Changes to model file paths or loading logic
- Changes to prompt templates
- Changes to MDM level computation rules

### Never do
- Use cloud APIs for inference
- Mock the ONNX Runtime in integration tests (unit tests may mock it)
- Change the NER label schemas without updating all consumers
- Suggest note modifications in MDM feedback (educational only)
