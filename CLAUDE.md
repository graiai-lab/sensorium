# Sensorium — CLAUDE.md

## What This Is
On-device Flutter app for clinical documentation. Captures doctor-patient conversations, extracts entities, generates SOAP notes, and provides MDM billing feedback. All inference runs locally via ONNX Runtime (NER) and flutter_gemma (LLM).

**Proven on device**: Full pipeline runs end-to-end — Transcript → NER (296ms) → Entities → Gemma (34s) → SOAP Note → MDM (1.5s) → Billing Feedback.

## Key Documents
- **SPEC.md** — Application workflow (two modes, step-by-step), pipeline contracts, Given/When/Then behaviors
- **PLAN.md** — Phased task breakdown with current status. Update as work progresses.

## Custom Commands
- `/review` — Pre-commit quality check (lint, tests, diff review)

## Development Methodology
- **TDD**: Write a failing test first, then implement to pass it. Commit on green.
- **One behavior per test**: Keep test scopes tight with descriptive names.
- **Small steps**: Complete one task, review, commit, then proceed.
- **No mocking models in integration tests**: Use the actual inference path.

## Build & Run
```bash
cd /home/grey/dev/graiai/sensorium
flutter pub get
flutter run -d linux        # Run on Linux desktop
flutter test                 # Run all tests
flutter test test/models/    # Run specific directory
flutter analyze              # Lint
```

## Project Structure
```
lib/
  models/          # Data models (ClinicalEntity, MdmResult, Encounter, etc.)
  services/
    asr/           # ASR services (conversation, dictation, ROVER fusion)
    audio/         # Audio capture and VAD
    ner/           # Conversation NER and MDM NER services
    llm/           # Gemma LLM service, model manager, prompt templates
    note/          # Note state management and merging
  screens/         # UI screens (home, encounter)
  widgets/         # Reusable UI components
test/              # Tests mirror lib/ structure
```

## Dependencies
- `sherpa_onnx` — ASR inference (published package ^1.12.28)
- `flutter_gemma` — On-device Gemma LLM
- `lens` — Local dart package (`../lens/dart/`) for NER via ONNX Runtime FFI

## Key Architecture Decisions
- **Base Gemma, not fine-tuned**: Fine-tuning made Gemma worse (hallucinations). Use base model with good prompts.
- **NER before LLM**: Extract entities first, then generate notes from structured entities. Validated: 70% entity recall, 81% section placement, 16% hallucination vs 63%/72%/19% from raw transcript.
- **MDM is educational**: Shows billing level the documentation supports. Never suggests note changes.
- **No CRF in ONNX**: ONNX model outputs raw logits, BioDecoder does argmax + BIO sequence fixing. CRF Viterbi decoding is not exportable to ONNX.

## Model Files
- Conversation NER: `lens/ner_v2_model/` (152 labels, 512 max tokens)
- MDM NER: `lens/server/models/` (21 labels, 4096 max tokens)
- Gemma: Downloaded at runtime via flutter_gemma

## Boundaries
- **Always**: Run tests before committing. Use actual inference path.
- **Ask first**: Changes to prompt templates, MDM computation rules, model paths.
- **Never**: Cloud API calls for inference. Mock models in integration tests. Suggest note changes in MDM feedback.
