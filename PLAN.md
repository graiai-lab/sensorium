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

## Known Cleanup
- Gemma adds "Explanation of Changes" to notes — needs trimming
- Model activation on app restart — needs automatic re-initialization
- `lens/training/convert_to_onnx.py` needs fixing (wrong export class was used for conversation NER)

## Test Summary
77 tests across unit/integration/widget layers. Zero lint violations (very_good_analysis).
