# Sensorium — Plan

## Current Focus
Wire up the full pipeline end-to-end in Flutter, test-driven. Audio capture is out of scope — start from transcript text.

## Task Order

### Phase 1: Fix Known Bugs
- [x] **1.1** Fix MDM label mapping mismatch
- [x] **1.2** Unit tests for `MdmResult.fromEntities()`

### Phase 2: Entity Formatting
- [x] **2.1** Unit tests for `Encounter.formattedEntities`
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

### Phase 6: Full Pipeline
- [ ] **6.1** Write integration test: transcript → conversation NER → entity formatting → Gemma → SOAP note → MDM NER → MdmResult. Verify each stage produces valid output for the next.
- [ ] **6.2** Write integration test: multi-day pipeline — Day 1 transcript → note, then Day 2 transcript + Day 1 note → updated note. Verify carry-forward behavior.

### Phase 7: MDM Feedback
- [x] **7.1** Implement MDM feedback formatter (MdmFeedback class)
- [x] **7.2** Unit tests for feedback formatter — 9 tests

### Phase 8: UI Wiring
- [x] **8.1** Wire NER auto-init, MDM button in dictation layout
- [x] **8.2** MdmPanel shows MdmFeedback suggestions — 6 widget tests

## Done
- [x] **1.1** Fix MDM label mapping — updated enum to `dataCat1/2/3`, removed `riskMinimal`, fixed `typeFromBioLabel` switch and `_determineDataLevel`
- [x] **1.2** Unit tests for `MdmResult.fromEntities()` — 12 tests covering label mapping, CMS 2-of-3 rule, empty entities, highest-severity-wins, data category levels
- [x] **2.1** Unit tests for `Encounter.formattedEntities` — 14 tests covering SOAP bucketing, assertion display, condition exclusion
- [x] **2.2** Upgrade entity formatting to SOAP-hints style — Patient Reports / Clinical Data / Conditions / Plans buckets with assertion modifiers
- [x] **3.1** Conversation NER integration tests — 5 tests, found+fixed ruled_out label parsing bug
- [x] **4.1** MDM NER integration tests — 6 tests, full pipeline to MdmResult billing level
- [x] **5.1** Unit tests for ClinicalPrompts — 9 tests
- [x] **5.2** Unit tests for LlmService.trimRepetition — 5 tests
- [x] **7.1** MDM feedback formatter — MdmFeedback class with gap analysis
- [x] **7.2** Unit tests for feedback — 9 tests
- [x] **8.1** Wire NER auto-init, MDM button in dictation
- [x] **8.2** MdmPanel shows MdmFeedback suggestions — 6 widget tests
