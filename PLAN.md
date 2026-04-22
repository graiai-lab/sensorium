# Sensorium — Plan

## Current Status
Full pipeline proven on device (March 2026). All core phases complete. Remaining: Gemma integration test (needs model on device), full pipeline integration tests, and cleanup.

## Completed Phases

### Phase 1: Fix Known Bugs
- [x] **1.1** Fix MDM label mapping mismatch
- [x] **1.2** Unit tests for `MdmResult.fromEntities()` — 12 tests

### Phase 2: Entity Formatting
- [x] **2.1** Unit tests for `Encounter.formattedEntities` — 14 tests
- [x] **2.2** Upgrade entity formatting to SOAP-hints style

### Phase 3: Conversation NER Integration Tests
- [x] **3.1** Conversation NER integration tests — 5 tests via real ONNX model
- [x] **3.2** Fix ruled_out label parsing bug (lastIndexOf split)

### Phase 4: MDM NER Integration Tests
- [x] **4.1** MDM NER integration tests — 6 tests via real ONNX model
- [x] **4.2** Full MDM pipeline test (note → entities → MdmResult → billing level)

### Phase 5: LLM Note Generation
- [x] **5.1** Unit tests for `ClinicalPrompts` — 9 tests
- [x] **5.2** Unit tests for `LlmService.trimRepetition` — 5 tests
- [ ] **5.3** Integration test: Gemma via flutter_gemma (needs model on device)

### Phase 6: Full Pipeline Integration
- [ ] **6.1** End-to-end test: transcript → conversation NER → entity formatting → Gemma → SOAP note → MDM NER → MdmResult
- [ ] **6.2** Multi-day test: Day 1 transcript → note, then Day 2 transcript + Day 1 note → updated note

### Phase 7: MDM Feedback
- [x] **7.1** Implement MDM feedback formatter (MdmFeedback class)
- [x] **7.2** Unit tests for feedback formatter — 9 tests

### Phase 8: UI Wiring
- [x] **8.1** Wire NER auto-init, MDM button in dictation layout
- [x] **8.2** MdmPanel shows MdmFeedback suggestions — 6 widget tests

### Phase 9: Spot-Weld Edit (in progress)
Bring the thalamus spot-weld experiment into sensorium as an optional edit layer on generated notes. Four deterministic scanners catch known Gemma failure modes; the clinician reviews each diff hunk before committing.

- [ ] **9.1** Port `spot_weld_scanner.py` to Dart. Four scanners (dropped_dictation, dose_sanity, duplicate_service, contradiction). Pure string manipulation, no Flutter deps. Unit tests against all 15 ward_N_vN fixtures from thalamus; zero false positives required.
- [ ] **9.2** Add `ClinicalPrompts.spotWeld(priorNote, dictation)` with v4 prompt verbatim from thalamus. One unit test confirming the output shape (contains prior_note and dictation at the right markers).
- [ ] **9.3** Build `SpotWeldService` composing LlmService.generate + scanner + diff. Service-level test using a fake generator (constructor injection of a `Future<String> Function(String)`).
- [ ] **9.4** Build `SpotWeldReviewSheet` widget with per-hunk accept/reject + scanner-finding overlays. Widget tests for each of the 4 finding classes and the all-clean case.
- [ ] **9.5** EncounterScreen integration: text-dictation entry point (modal to type dictation), opens review sheet, commits accepted hunks to NoteService. No voice capture yet — voice integration is a future phase after DictationAsrService refactor lands.
- [ ] **9.6** On-device smoke test (may be blocked if no device connected; flag the result).

Gates: each subtask commits on green (flutter test + flutter analyze clean) before proceeding to the next. If a phase reveals a design issue, pause and update SPEC.md.

## Known Cleanup
- Gemma adds "Explanation of Changes" to notes — needs trimming
- Model activation on app restart — needs automatic re-initialization
- `lens/training/convert_to_onnx.py` needs fixing (wrong export class was used for conversation NER)

## Test Summary
77 tests across unit/integration/widget layers. Zero lint violations (very_good_analysis).
