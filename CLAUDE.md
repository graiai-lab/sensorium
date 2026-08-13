# Sensorium — CLAUDE.md

# 🛑🛑🛑 ABSOLUTE RULE #1 — INCREMENTAL OUTPUT — NO EXCEPTIONS — READ THIS FIRST 🛑🛑🛑

## **EVERY SCRIPT WRITES RESULTS TO DISK INCREMENTALLY. EVERY ITERATION. NO EXCEPTIONS. NEVER.**

This rule has been violated multiple times and **the user has been furious every single time**. The rule applies to EVERY script — regardless of expected runtime, regardless of how "throwaway" it feels, regardless of whether you are "just verifying something quickly". No exceptions. None.

### IF YOU CATCH YOURSELF THINKING ANY OF THESE, THE THOUGHT IS THE VIOLATION:
- "This is just a quick diagnostic, I don't need to write it incrementally"
- "This script will only take 30 seconds"
- "I'll just print at the end, the results fit on screen"
- "I'm just importing an existing script, no need to check it"
- "It's a sanity check, not real work"
- "This is throwaway code, doesn't need to be production quality"

**STOP. Open the file. Write incrementally. NOW.**

### MANDATORY PATTERN — every script:
```python
out_path = Path('results/something.tsv')
out_path.parent.mkdir(parents=True, exist_ok=True)
fh = open(out_path, 'w')
fh.write('header\n')
for item in items:
    result = compute(item)
    fh.write(f'{result}\n')
    fh.flush()                              # ← MANDATORY. Every iteration.
    print(f'{item}: {result}', flush=True)  # ← flush=True is MANDATORY.
fh.close()
```

### FORBIDDEN — any of these is a violation:
- `results = []` accumulator + final `json.dumps(results)` after the loop
- `print(...)` without `flush=True`
- Bash pipes that buffer stdout: `python3 script.py | head`, `| tail`, `| tee`, `| grep`, `| less`
- Single `>` redirect with no per-iteration disk writes
- `concurrent.futures` with `as_completed` final-collection pattern
- Importing/running ANY existing script WITHOUT first opening it to check for buffering
- "Throwaway" / "verification" / "diagnostic" scripts that print to stdout only

### BEFORE RUNNING ANY EXISTING SCRIPT:
1. Open it. Read it. Check for accumulators.
2. If it buffers, FIX IT FIRST. No exceptions.

### WHY THIS RULE EXISTS:
The user has been burned by scripts that ran for 11+ minutes, crashed near the end, and left zero usable output. **Buffered output is data loss waiting to happen.** Apply this rule every time, every script, no exceptions.

---

## 🔴 ABSOLUTE TOP RULE: Never Offer Shortcuts Alongside The Correct Fix
**When a problem has a correct root-cause solution, JUST DO THAT SOLUTION.** Do not present a menu ("Option A / Option B", "Tier 1 / Tier 2", "quick test first / proper fix after", "5-minute diagnostic", "tactical vs strategic"). Do not offer to "try the cheap thing first". If research reveals the correct fix, do it. The user has been furious about this rule violation repeatedly. State the problem, state the one correct fix, state what you're about to do, and do it.

## ABSOLUTE RULE: Quality Over Speed
**NEVER propose "the fastest fix", "the cheapest fix", or any speed/cost tradeoff.** Always propose the correct, root-cause, quality solution. The user wants to ship a product they're proud of. Hacks break tomorrow and embarrass them later. Update build/training/export scripts so bugs can't recur. "For the demo" does NOT mean "ship a hack". Do NOT mention faster alternatives — let the user ask if they want one.

## What This Is
On-device Flutter app for clinical audio — one platform, four modes (SPEC.md "Four Modes"):
1. **Conversation** → transcript (parakeet fusion) → Gemma SOAP note → MDM billing feedback
2. **Dictation** → live MedASR text into the note editor → MDM feedback
3. **Note update (spot-weld)** → prior note + short dictation → clinician-reviewed diff
4. **Code/Sim** → record/import a resuscitation sim → whisper.cpp fork batch transcript → Gemma E4B debrief feedback (Phases 10–14, in progress)

All inference runs locally via sherpa-onnx + whisper.cpp fork (ASR), flutter_gemma (LLM), and ONNX Runtime (MDM NER only).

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
- `sherpa_onnx` — conversation/dictation ASR (path-vendored in `third_party/`, see its README)
- `flutter_gemma` — On-device Gemma LLM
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
- Gemma: Downloaded at runtime via flutter_gemma

## Boundaries
- **Always**: Run tests before committing. Use actual inference path.
- **Ask first**: Changes to prompt templates, MDM computation rules, model paths.
- **Never**: Cloud API calls for inference. Mock models in integration tests. Suggest note changes in MDM feedback.
