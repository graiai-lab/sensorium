# Sensorium — CLAUDE.md

## 🔴 ABSOLUTE TOP RULE: Never Offer Shortcuts Alongside The Correct Fix
**When a problem has a correct root-cause solution, JUST DO THAT SOLUTION.** Do not present a menu ("Option A / Option B", "Tier 1 / Tier 2", "quick test first / proper fix after", "5-minute diagnostic", "tactical vs strategic"). Do not offer to "try the cheap thing first". If research reveals the correct fix, do it. The user has been furious about this rule violation repeatedly. State the problem, state the one correct fix, state what you're about to do, and do it.

## ABSOLUTE RULE: Quality Over Speed
**NEVER propose "the fastest fix", "the cheapest fix", or any speed/cost tradeoff.** Always propose the correct, root-cause, quality solution. The user wants to ship a product they're proud of. Hacks break tomorrow and embarrass them later. Update build/training/export scripts so bugs can't recur. "For the demo" does NOT mean "ship a hack". Do NOT mention faster alternatives — let the user ask if they want one.

## ABSOLUTE RULE: Incremental Output
**NEVER buffer output to the end.** ALL scripts, ALL processes, ALL results MUST be written incrementally — per-file, per-model, per-pair, per-step. Write each result to disk as it completes. If a script takes more than 30 seconds, it MUST write progress incrementally. Before running ANY existing script, check if it buffers output and FIX IT FIRST.

## What This Is
On-device Flutter app for clinical documentation. Captures doctor-patient conversations, generates SOAP notes directly from transcripts, and provides MDM billing feedback. All inference runs locally via flutter_gemma (LLM) and ONNX Runtime (MDM NER only).

**CRITICAL: NO conversation NER in the pipeline. Transcript goes DIRECTLY to Gemma. Entity extraction was tested and rejected (2026-03-26).**

**Proven on device**: Full pipeline runs end-to-end — Transcript → Gemma → SOAP Note → MDM NER (1.5s) → Billing Feedback.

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
- **NO conversation NER — transcript goes DIRECTLY to Gemma**: Entity extraction pipeline was tested (2026-03-26) and found WORSE than direct transcript→Gemma. NER is NOT used for note generation. Period.
- **MDM NER is the ONLY NER**: Runs AFTER note generation for billing annotation only. Educational — never suggests note changes.
- **No CRF in ONNX**: ONNX model outputs raw logits, BioDecoder does argmax + BIO sequence fixing. CRF Viterbi decoding is not exportable to ONNX.

## Model Files
- Conversation NER: `lens/ner_v2_model/` (152 labels, 512 max tokens)
- MDM NER: `lens/server/models/` (21 labels, 4096 max tokens)
- Gemma: Downloaded at runtime via flutter_gemma

## Boundaries
- **Always**: Run tests before committing. Use actual inference path.
- **Ask first**: Changes to prompt templates, MDM computation rules, model paths.
- **Never**: Cloud API calls for inference. Mock models in integration tests. Suggest note changes in MDM feedback.
