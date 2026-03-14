# Sensorium — Plan

## Current Focus
Wire up the full pipeline end-to-end in Flutter, test-driven. Audio capture is out of scope — start from transcript text.

## Task Order

### Phase 1: Fix Known Bugs
- [x] **1.1** Fix MDM label mapping mismatch
- [x] **1.2** Unit tests for `MdmResult.fromEntities()`

### Phase 2: Entity Formatting
- [ ] **2.1** Write unit tests for `Encounter.formattedEntities` — verify SOAP bucketing, assertion display, empty list handling.
- [ ] **2.2** Upgrade entity formatting to use SOAP-hints style (subjective/objective/assessment/plan buckets from bench_entity_soap.py). Current implementation is a simple type-grouped list.

### Phase 3: Conversation NER Integration Tests
- [ ] **3.1** Write integration test: load conversation NER model via lens/dart, run on a fixture transcript, verify entity extraction produces non-empty results with correct types.
- [ ] **3.2** Write integration test: verify BioDecoder with 152-label conversation schema handles all entity types and assertions correctly.

### Phase 4: MDM NER Integration Tests
- [ ] **4.1** Write integration test: load MDM NER model via lens/dart, run on a fixture SOAP note, verify MDM entity extraction produces PROBLEM/DATA/RISK entities.
- [ ] **4.2** Write integration test: full MDM pipeline (note text → entities → MdmResult → billing level).

### Phase 5: LLM Note Generation
- [ ] **5.1** Write unit tests for `ClinicalPrompts` — verify prompt construction for entity-based, transcript-based, and edit modes.
- [ ] **5.2** Write unit tests for `LlmService.trimRepetition` — verify repetition detection and trimming.
- [ ] **5.3** Write integration test: load Gemma via flutter_gemma, generate a SOAP note from formatted entities, verify output contains SOAP sections.

### Phase 6: Full Pipeline
- [ ] **6.1** Write integration test: transcript → conversation NER → entity formatting → Gemma → SOAP note → MDM NER → MdmResult. Verify each stage produces valid output for the next.
- [ ] **6.2** Write integration test: multi-day pipeline — Day 1 transcript → note, then Day 2 transcript + Day 1 note → updated note. Verify carry-forward behavior.

### Phase 7: MDM Feedback
- [ ] **7.1** Implement MDM feedback formatter — takes MdmResult, identifies weakest category, generates actionable educational feedback.
- [ ] **7.2** Write unit tests for feedback formatter.

### Phase 8: UI Wiring
- [ ] **8.1** Wire pipeline into encounter_screen.dart — Extract/Generate/MDM buttons trigger the real pipeline stages.
- [ ] **8.2** Display MDM feedback panel in encounter screen.

## Done
- [x] **1.1** Fix MDM label mapping — updated enum to `dataCat1/2/3`, removed `riskMinimal`, fixed `typeFromBioLabel` switch and `_determineDataLevel`
- [x] **1.2** Unit tests for `MdmResult.fromEntities()` — 12 tests covering label mapping, CMS 2-of-3 rule, empty entities, highest-severity-wins, data category levels
