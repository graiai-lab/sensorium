# Sensorium — CLAUDE.md

> **Universal rules are in `~/.claude/CLAUDE.md`** — it loads in every session, in
> every directory, so they are not repeated here. Full records: `~/.claude/rule-records/`.
> This file holds project facts only.

## What This Is
On-device Flutter app for clinical audio — one platform, four modes (SPEC.md "Four Modes"):
1. **Conversation** → transcript (parakeet fusion) → Gemma SOAP note → MDM billing feedback
2. **Dictation** → live MedASR text into the note editor → MDM feedback
3. **Note update (spot-weld)** → prior note + short dictation → clinician-reviewed diff
4. **Code/Sim** → record/import a resuscitation sim → whisper.cpp fork batch transcript → Gemma E4B debrief feedback (Phases 10–14, in progress)

All inference runs locally via sherpa-onnx + whisper.cpp fork (ASR), flutter_edge_ai (LLM, on CPU), and ONNX Runtime (MDM NER only).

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
- `sherpa_onnx` 2.0.3 (pub.dev, exact pin) — conversation/dictation ASR; ships the app's one ONNX Runtime (1.28.2), see `third_party/README.md`
- `flutter_edge_ai` 2.6.0 — On-device Gemma LLM, loaded on CPU (`LlmService.defaultBackend`); engine vendored as `third_party/flutter_edge_ai_litertlm/` (replaced the discontinued flutter_gemma 2026-11-21)
- `lens` — Local dart package (`../lens/dart/`) for NER via ONNX Runtime FFI
- whisper.cpp fork — sim-mode ASR (Dokotela/whisper.cpp branch `dtw-seek`; vendored prebuilts in `third_party/whisper_android/` + C shim in `third_party/whisper_native/`, built by `third_party/build_whisper.sh` — rerun it after any fork change)

## Key Architecture Decisions
- **Base Gemma, not fine-tuned**: Fine-tuning made Gemma worse (hallucinations). Use base model with good prompts.
- **NO conversation NER — transcript goes DIRECTLY to Gemma**: Entity extraction pipeline was tested (2026-03-26) and found WORSE than direct transcript→Gemma. NER is NOT used for note generation. Period.
- **MDM NER is the ONLY NER**: Runs AFTER note generation for billing annotation only. Educational — never suggests note changes.
- **CRF Viterbi, not argmax**: the ONNX graph emits only the CRF's *emission* scores; the transition matrix ships alongside it as `crf_transitions.json` (pushed by `tool/push_models.sh` as `mdm-ner-crf.json`), and `MdmNerService` loads it into `BioDecoder`, which runs Viterbi. Decoding those emissions with argmax instead costs ~12 strict-entity F1 points — measured, n=500, `lens/results/mdm_decode_study/README.md`. If `crf_transitions.json` is ever missing, `BioDecoder` silently falls back to argmax; that fallback is a bug trigger, not a supported mode.
- **Known device gap**: `lens/dart/lib/src/tokenizer.dart` does not implement the tokenizer's 23 whitespace `added_tokens` (runs of 2–24 spaces) or its NFC normalizer, so it disagrees with the reference tokenizer on ~5% of tokens. Only 1 of 37 real Gemma SOAP notes tokenizes identically; it fires on every indented markdown bullet. Costs ~2 F1.

## Model Files
- Conversation NER: `lens/ner_v2_model/` (152 labels, 512 max tokens)
- MDM NER: `lens/server/models/` (21 labels, 4096 max tokens)
- Gemma: Downloaded at runtime via flutter_edge_ai

## Boundaries
- **Always**: Run tests before committing. Use actual inference path.
- **Ask first**: Changes to prompt templates, MDM computation rules, model paths.
- **Never**: Cloud API calls for inference. Mock models in integration tests. Suggest note changes in MDM feedback.
