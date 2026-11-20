# Sensorium — Plan

## Current Status
Every note type generates by multipass turns on the phone, GPU float32 by default
with CPU as the checked fallback. Measured against hand-written reference facts,
40 cases each: inpatient SOAP 0.936, first visit 0.933, ER 0.927, admission H&P
0.894 (Linux) / 0.879 (phone, GPU), follow-up 0.847 (Linux) / 0.841 (phone, GPU).

Specialty consult ships on the same eight turns WITHOUT a measurement, because no
conversation data exists for it, so no reference facts can be written. Settled
2026-10-06; not an open item, do not re-raise.

Open: spot-weld on-device smoke test (9.6), the two Known Cleanup items below,
and Code/Sim integration (Phases 10–14 — whisper.cpp fork validated on-device at
sustained RTF 0.89).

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
- [x] **5.3** Integration test: Gemma via flutter_gemma. `integration_test/` holds
  the on-device suites (note latency, number fidelity, gemma_number); the harness
  arm screen runs whole 40-case arms through the production service.

### Phase 6: Full Pipeline Integration
**6.1 and 6.2 are withdrawn, not done.** Both described the pipeline as
transcript → conversation NER → entities → Gemma. That path was tested and
REJECTED on 2026-03-26: direct transcript → Gemma beats it. The pipeline is
transcript → Gemma → SOAP → MDM NER (billing, after note generation).

`test/integration/full_pipeline_test.dart` and `conversation_ner_test.dart`
encoded the rejected shape and were deleted on 2026-10-06. Their one assertion
not covered elsewhere — feedback built from a real MDM run rather than a
hand-built result — moved to `test/integration/mdm_ner_test.dart`.

### Phase 7: MDM Feedback
- [x] **7.1** Implement MDM feedback formatter (MdmFeedback class)
- [x] **7.2** Unit tests for feedback formatter — 9 tests

### Phase 8: UI Wiring
- [x] **8.1** Wire NER auto-init, MDM button in dictation layout
- [x] **8.2** MdmPanel shows MdmFeedback suggestions — 6 widget tests

### Phase 9: Spot-Weld Edit (in progress)
Bring the thalamus spot-weld experiment into sensorium as an optional edit layer on generated notes. Four deterministic scanners catch known Gemma failure modes; the clinician reviews each diff hunk before committing.

- [x] **9.1** Port `spot_weld_scanner.py` to Dart. Four scanners (dropped_dictation, dose_sanity, duplicate_service, contradiction). Pure string manipulation, no Flutter deps. Unit tests against all 15 ward_N_vN fixtures from thalamus; zero false positives required. (`456251a`)
- [x] **9.2** Add `ClinicalPrompts.spotWeld(priorNote, dictation)` with v4 prompt verbatim from thalamus. Shape tests. (`c83fd59`)
- [x] **9.3** Build `SpotWeldService` composing generator + scanner + diff. Service-level tests with fake generator. (`c83fd59`)
- [x] **9.4** Build `SpotWeldReviewSheet` widget: **clickable findings top-list** (tap scrolls to + highlights the affected hunk — UX decision 2026-07-06), per-hunk BEFORE/AFTER accept/reject. Widget tests for each of the 4 finding classes and the all-clean case, on ward fixtures.
- [x] **9.5** EncounterScreen integration: "Edit note" entry point (modal to type dictation), opens review sheet, commits accepted hunks to NoteService; bind `SpotWeldService.generator` to `LlmService.generate`. No voice capture yet — voice integration is a future phase.
- [ ] **9.6** On-device smoke test (may be blocked if no device connected; flag the result).
  STILL OPEN as of 2026-10-06. 9.4 is `lib/widgets/spot_weld_review_sheet.dart`
  with `test/widgets/spot_weld_review_sheet_test.dart`; 9.5 is wired at
  `encounter_screen.dart:1047` (`_spotWeldEdit`) and `:1117` (the sheet).
  Nothing has run it on a device. HELD until 9.7, since the prompt shape it
  would smoke-test is the one about to be replaced.
- [ ] **9.7** Spot-weld on multiple prompts. `SpotWeldService.applyDictation
  Edit` sends ONE prompt that rewrites the whole note
  (`spot_weld_service.dart:73`), so the model must reproduce every unchanged
  line verbatim to change one. That is the single-call shape multipass beat on
  every note type measured: admission H&P 0.894 multipass against 0.836
  single-call on the same 40 cases, and 0.842 against 0.884 on the phone.
  Grey, 2026-10-06: "we did it with one pass previously, and now we probably
  have to look again at multiple prompts given that's how we were most
  successful with the others." UNMEASURED for spot-weld: no spot-weld output
  is stored anywhere, so there is no baseline yet. First step is a baseline on
  the ward fixtures, not a rewrite.
  MEASURED 2026-10-15 (Linux LiteRT-LM, CPU, int4 E4B, prompt unchanged):
  the 15 fixtures are only 4 distinct prior+dictation inputs (vN = the old
  thalamus prompt version). 19/26 dictated requirements met; no input fully
  correct; untouched lines kept verbatim except 1 altered in ward_4; ward_4
  dropped 3 of 8 items (transfusion, TXA, CBC at 1800). Too small to rank a
  multipass rewrite: about 40 distinct pairs are needed first.
  `results/spot_weld_baseline/summary.txt`.
  2026-10-16/18: 170 ADD cases, three prompts (one call, everyFact, section by
  section); section by section placed 338/546 but made 25 hand-read errors
  (`results/spot_weld_adds/lost_verdicts_sections_2026-10-18.md`).
  2026-10-18: spot-weld testing moved to thalamus/harness as the `spot_weld`
  suite (`thalamus/harness/SPOT_WELD.md`): every approach an arm, any model,
  every corpus. `tool/spot_weld_baseline/spot_weld_io.dart` stays here: it is
  the app's own prompt building and apply, which the suite calls.
- [x] **9.8** `ClinicalPrompts.editSoap` deleted 2026-10-06. It was referenced
  nowhere in `lib/`, only by its own test; both are gone.

Gates: each subtask commits on green (flutter test + flutter analyze clean) before proceeding to the next. If a phase reveals a design issue, pause and update SPEC.md.

## Code/Sim Mode (Phases 10–14, planned 2026-07-06)

Fourth mode: record/import a code-sim session → on-device whisper.cpp batch transcription
(Stage 8) → Gemma E4B debrief feedback (Stage 9). Full design in the approved plan
(`~/.claude/plans/graceful-spinning-globe.md`) and SPEC.md Stages 8–9. Engine provenance:
Dokotela/whisper.cpp branch `dtw-seek`; validation record
`ossicles/scripts/whisper_investigation/DTW_SEEK_PORT_RECORD.md`.

### Phase 10: Whisper Native Layer
- [x] **10.1** `third_party/build_whisper.sh` — build fork (android arm64 shared + linux x64), vendor 4 `.so`s + pinned headers, write VENDORED_VERSION
- [x] **10.2** `third_party/whisper_android/` ffiPlugin package + pubspec path dep + `abiFilters arm64-v8a`
- [x] **10.3** C shim (`third_party/whisper_native/src/sensorium_whisper_shim.c`): sw_init/sw_last_error/sw_transcribe/sw_result_text/sw_cancel/sw_free; wire into `android/app/CMakeLists.txt` (guarded) + `linux/CMakeLists.txt`
- [x] **10.4** `lib/services/asr/whisper_bindings.dart` — leaf-first loader + FFI surface; typed load-failure error
- [x] **10.5** `lib/services/asr/isolated_whisper_transcriber.dart` — worker isolate with progress (NativeCallable.isolateLocal → SendPort) + cancel (ctxAddr → sw_cancel from main); fake-handle tests
- [x] **10.6** Model registry entry (ggml-large-v3-q8_0.bin — NO public HF hosting exists for a q8_0 large-v3, verified 404 2026-07-06: localSource dev path now, self-host before ship) + `AsrModelPaths`; Linux desktop integration test (30s OSCE fixture, real model + vendored libs through the worker isolate, near-verbatim transcript, skipped when absent). NOTE: the planned thin `whisper_transcription_service.dart` was folded into Phase 12's `SimAsrService` — a pass-through layer with no distinct responsibility.

### Phase 11: SimVadCompactor
- [x] **11.1** Dart port of fw silero hysteresis (enter .5 / exit 2000ms / pad 400ms) + collect_chunks concatenation
- [x] **11.2** Parity test vs fw sim1 boundaries — SAMPLE-EXACT (fw probabilities fixture through the ported hysteresis reproduces fw segments identically; stronger than the planned ±100ms) + 6 hysteresis edge unit tests

### Phase 12: SimAsrService + Mode Plumbing
- [x] **12.1** `EncounterMode.sim`; convert mode branch sites to exhaustive switches (audio_capture_service `_flushCurrentSegment`, encounter_screen initState/_onAsrUpdate/_toggleRecording/build, home_screen history) — grep ALL `EncounterMode.` refs
- [x] **12.2** Raw-accumulate capture branch (sim mode bypasses VAD-segment dispatch)
- [x] **12.3** `SimAsrService`: buffer → compact → whisper worker → transcript with progress notifications; whisper worker disposed after transcript
- [x] **12.4** Capture kind `sim_transcription` + Encounter field + saveEncounter persistence round-trip tests
- [x] **12.5** Demo-fixture branch (bundled short sim transcript + canned feedback)

### Phase 13: Sim Screen UX
- [x] **13.1** Home card "Record Code/Sim"; sim layout (record + elapsed timer)
- [x] **13.2** Import path: file_picker dep, 16kHz mono WAV validation with clear errors
- [x] **13.3** Transcription progress UI + transcript view; keep-screen-on (wakelock) during transcription; foreground-service upgrade if wakelock insufficient on device
- [x] **13.4** Widget tests: sim layout extracted to presentational `SimModePanel` (EncounterScreen cannot be pumped — flutter_gemma plugin init; same reason MdmPanel is standalone) — 6 state tests (idle/transcribing+cancel/loading/error/cancelled/done+feedback); import validation covered by 6 WavReader unit tests

### Phase 14: Debrief Feedback
- [x] **14.1** `ClinicalPrompts.simDebrief(transcript)` — calyx six-section port, unattributed-transcript caveat, anti-fabrication rules; shape tests
- [x] **14.2** Feedback generation wiring (LlmService.generate streamed to feedback view; whisper-disposed-before-Gemma sequencing) + `sim_feedback` capture kind + bundle export
- [x] **14.3** On-device validation (CPH2749, 2026-07-06): import sim → transcript (sustained RTF 0.89, WER 38.4 vs verified sim1) → six-section debrief, zero fabricated drugs. Debug captures (`sim_transcription`/`sim_feedback` JSONL) + saved encounter bundles now both exportable off-device via the home export action (`CaptureExportService` copies `debug_captures/*.jsonl` and `encounters/*.json` to `/sdcard/Android/data/<pkg>/files/sensorium_debug/`).

## Phase 15: Multipass note generation (2026-09-10)
Port the harness's winning shape into the app: one Gemma conversation per
transcript, eight asks, one section each, headings prepended in code, greedy.
Measured on the Linux LiteRT-LM server, 40 VA holdout, whole-record anchored
recall: eight-turn `multipass_group` 0.843 vs the shipped single call 0.768
(`thalamus/harness/runs/linux_multipass_group.jsonl`). Long transcripts are
chunked at speaker turns, each chunk runs the eight turns in its own
conversation, and sections are added together in code with no merge call
(forced two-chunk split 0.863 vs 0.843, `linux_multipass_group_split2.jsonl`).
Sampler closed at greedy (three t0.6 draws spread 47 facts, greedy inside).

Applies to `NoteType.outpatientFollowup` only: that is the note type the
reference facts were written for. The other five note types keep the
single-call path, unmeasured under multipass.

- [x] **15.1** `LlmService.openConversation()` → `LlmConversation.ask(text)`: multi-turn on one `InferenceChat`, the app's sampler (temperature 0.1, topK 1), no system instruction. Loop guard v3 per turn: `hasRepetition` every 15 tokens → `chat.stopGeneration()`, drain to the end (never break the native stream), `trimRepetition` the turn. User stop drains the same way. Unit tests on a fake chat.
- [x] **15.2** `multipass_note.dart`: the eight turns as `(section, variant)` resolved through `probeFor` (one definition, in `section_probes.dart`); `MultipassRunner` drives a conversation per chunk (transcript + instruction on turn 1, instruction alone after); `sumChunks` / `renderMultipass` are line-for-line ports of `thalamus/harness/split_sum.py`. Parity tests: the Dart summation reproduces the harness `output` byte-for-byte on three `split2` rows carried as fixtures.
- [x] **15.3** `NoteGenerationService`: outpatient follow-up routes to the runner; single chunk streams each turn live under its heading, a split runs silently and emits the summed note; prior-merge unchanged after it. `NoteGenerationCapture` gains `usedMultipass`, per-turn rows (chunk, section, variant, instruction, output, ms, looped, error) and `chunkChars`, JSON round-trip. `finalNote` on the service so the encounter screen takes the trimmed assembly, not the token buffer.
- [x] **15.4** `note_renderer.dart`: the multipass headings (bare `Past Medical History`, `Social History`, `Family History`, `Review of Systems`) rank in canonical order; `[NOT MENTIONED]` is a placeholder body, so an empty section is dropped. Tests.
- [x] **15.5** The existing `/harness-arm` dev screen drives the production path, which is now multipass for its default note type; its rows carry the harness row shape (`output` before the renderer, `sections`, `chunks`, `loopTrimmed`, `perSectionSecs`, `turns`) plus `rendered`, written to `debug_captures/multipass_arm_*.jsonl`, resumable, so `harness/score_multipass_arm.sh` scores the phone against `linux_multipass_group`. The phone diff itself needs a device: NOT RUN yet.

Open, decided in code and reported: a split produces one Reason for Visit
and one A&P per chunk and sums them (measured, +0 / -1 facts); the chunk
target for a multipass conversation is 15,000 chars, the single-call figure,
unmeasured for eight turns sharing the 8192 context.

### Phase 15 on the phone (2026-09-13 → 09-17)
- [x] **15.6** Phone diff run: `phone_multipass_group` 0.819 vs Linux 0.843 (1348 vs 1387 of 1645). Digits 0 of 343 untraceable. 19 of the 39 missing facts were 15.7.
- [x] **15.7** A loop stop killed the conversation: after `stopGeneration()` mid-turn every later turn returned 0 tokens, no error (va_P829 kept 1 section of 8). Reproduced with `/cancel-probe`; fixed by `openChat` plus a one-patch vendored `flutter_gemma_litertlm` 1.6.1 (`third_party/README.md`). Rerun `phone_multipass_group_openchat` in progress.
- [x] **15.8** Repetition guard replaced: a loop is three contiguous exact copies of a 10-200 char unit. The old rule fired on bullets sharing a stem (378 of 10,013 stored multipass sections vs 8, all 8 genuine). Shared fixtures with `thalamus/harness/guards.py`; end-of-turn check; `rawText` / `rawOutput` keep the text as generated. Linux baseline re-run on it in progress (`linux_multipass_group_pguard`).
- [x] **15.8b** (2026-11-19) Longest looped unit raised from 200 to 1000 chars: va_N685 on flutter_edge_ai 2.5.0/2.6.0 looped on a 769-char unit until the context filled (note kept 1 of 8 sections). At 1000 the guard trips on 4 of 14,784 stored multipass sections, all true loops (thalamus `harness/guard_max_period_census.py`); 500 misses N685. Fixture case added; ~0.3 ms per check on Linux at 4,000-15,000 chars (phone not measured).
- [x] **15.9** Phone run on the new guard: `phone_multipass_group` 0.829 against
  the Linux baseline 0.845 (both on the 2026-09-23 anchor scale). Re-run on GPU
  float32 2026-10-06: 0.841, 97.3 s a note against CPU's 197.2 s, 0 wrong numbers
  in 388.

## Phase 16: Survive being backgrounded (planned 2026-09-17)
Measured 2026-09-17 09:35-09:39 on the OnePlus: the app was backgrounded
mid-generation and OxygenOS killed it 3.5 min later (`am_kill ... o-kill(79)
... with abnormal memory java process`, ~9 GB). The manifest has no service
of ours, `wakelock_plus` is only `KEEP_SCREEN_ON`, and the `record` plugin's
own `doc/bg_recording.md` says background recording "is not supported by the
plugin itself". A clinician who switches apps during a 2-5 min note loses it.

- [x] **16.1** RESULT 2026-09-17 18:20: with the service the app was alive after 18 min not visible (phone dozing, lock screen up), 5 cases generated, process state `FGS`; without it, dead at 3.5 and ~5 min. One run, one device. The experiment as planned: whether a foreground service exempts a ~9 GB process from the OEM kill is untested. Smallest service that answers it: a Kotlin `Service` in `android/app`, type `dataSync` (Android lists "Local file processing" under it; 6 h per 24 h, reset when the user opens the app), started and stopped over a MethodChannel around the `/harness-arm` run. Background the app mid-note, watch `am_kill` for 10 min. Control: the 3.5 min kill already measured without one.
- [x] **16.2** `NoteGenerationService` holds the service for every generation (injectable hold/release, released in finally, a failed hold never stops the note); three tests. OPEN: the app does not yet request `POST_NOTIFICATIONS`, so the ongoing notification may be hidden; not yet exercised on the phone through the encounter screen.
- [x] **16.3** Recording: a `microphone`-type service (needs `RECORD_AUDIO`, must start while the app is visible). First measure whether recording survives backgrounding today: UNTESTED. Protocol: start a conversation recording, send the app to the background over adb (`input keyevent KEYCODE_HOME`) for 5 min with speech playing, bring it back, and read `AudioCaptureService`'s own counters from the log (`raw bytes`, `segments`): at 16 kHz mono PCM16 a live microphone yields 32,000 bytes/s, so 5 min is ~9.6 MB; short of that, or segments that stop, means the capture was cut or silenced. Then the same with the service declared `dataSync|microphone` and started with the microphone type, one variable. Look up Android's documented background-microphone behaviour before interpreting the first number.
  - RESULT 2026-09-19, no service (control). Android documents, read whole from developer.android.com /media/platform/sharing-audio-input: an app without a foreground service or foreground UI "continued running but received silence"; and RECORD_AUDIO is a while-in-use permission (/develop/background-work/services/fgs/restrictions-bg-start). Measured with a debug level meter (RMS, peak, exact-zero share per 5 s; commit `AudioCaptureService: debug-only input level meter`): conversation recording, 30 s foreground, HOME for 5 min, foreground again. Foreground RMS 61-649, 0.1-2.7% zeros. From ~5 s after HOME: RMS 0.0, peak 0, 100.0% zeros, 57 consecutive windows (4 min 50 s), while bytes kept arriving at 32,017/s (11,622,400 over the run) and the process stayed alive (same pid, state LAST). Live again within 5 s of returning. So backgrounding does not stop or kill the recording; it SILENTLY records nothing, and a byte count cannot see it. Logs: thalamus `harness/runs/phone_mic_background_{levels,protocol}.log`. NEXT, one variable: start a `microphone`-type foreground service when recording starts (app visible, as required), repeat the same protocol.
  - RESULT 2026-09-19, WITH the service (the one variable): `RecordingService.kt`, type `microphone` (FOREGROUND_SERVICE_MICROPHONE; the constant is API 30 per platform api-versions.xml), started from `AudioCaptureService.startRecording` (the Rec tap, app visible) and stopped with the recorder. Same protocol, now `tool/phone_mic_background_test.sh <label>`. Service started ("foreground started"), process state FGS through all 5 min of HOME, same pid. **72 of 72 windows live, 0 silenced**; worst window 4.5% zeros; backgrounded RMS 43-420. 11,627,520 bytes, 37 VAD segments (19 in the control, which heard nothing for 5 min). Logs: thalamus `harness/runs/phone_mic_background_recording_service_{levels,protocol}.log`. LIMITS: phone on USB power. Unplugged, OxygenOS o-kill(79) took even a dataSync-FGS process (16.4), untested for this one. One run, one device.
- [x] **16.4** UNPLUGGED, THE SERVICE IS NOT ENOUGH. Exit record 2026-09-17 19:46:26: `o-kill(79)` at importance 125 (foreground service), 37 s after the USB cable was pulled; on USB power the same process had lived 105 min not visible. dontkillmyapp.com/oneplus, read whole 2026-09-18: "Solution for devs: No known solution on the developer end"; user-side, lock the app in Recents, turn off battery optimisation for it, and turn off "Deep optimization / Adaptive Battery" ("This is the main app killer"). Measured now: sensorium is NOT on the battery-optimisation whitelist (`dumpsys deviceidle whitelist`, 75 entries), phone is Android 16, OxygenOS CPH2749_16.0.9.400. Next experiment, one variable: `adb shell dumpsys deviceidle whitelist +ai.graiai.sensorium`, start a run under the service, unplug for 10 min, replug, read `tool/phone_multipass_arm.sh why`. If it survives, the app asks for `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` on first generation; if not, the Recents lock is the remaining documented lever and it is the user's to set.
  - RESULT 2026-09-20. `dumpsys deviceidle whitelist +ai.graiai.sensorium` (75 entries before, app absent), harness build under the generation foreground service, generating. Battery history: unplugged 19:34:07 at 89%, replugged 19:47:48 at 88%, 13 min 41 s on battery. **No kill record** (newest exit-info is my own force-stop at 18:52:41); same pid throughout; five notes finished while unplugged (19:34:23, 19:38:30, 19:41:33, 19:44:47, 19:46:49), each 2-4 min. Control 2026-09-17: same service, no whitelist, `o-kill(79)` 37 s after the cable came out. So the exemption is what stops the OEM kill. One run, one device, one unplug.
  - **16.4a DONE**: `BatteryExemption.askOnce()` (lib/services/platform), asked once per process when a recording or a generation starts and the app is not already exempt, through permission_handler's `ignoreBatteryOptimizations`; manifest gains REQUEST_IGNORE_BATTERY_OPTIMIZATIONS. Verified on the phone with the manual whitelist REMOVED: tapping Generate raised "Let app always run in background?", Allow put the app on the list. Four tests. 524 tests.

## Phase 16.5: A kill costs one turn, not the note (planned 2026-09-18)
Grey, 2026-09-18: come back to the whitelist experiment; the OnePlus record
says no developer-side fix exists for the unplugged kill, so make the kill
cheap instead. Multipass already produces the note one turn at a time, and
the harness already resumes a run by its rows.

- [x] **16.5a** `MultipassJournal`: after every finished turn, append `(chunk, section, text)` to `<docs>/generation_journal/<key>.jsonl`, flushed, where `key` = sha256 of (note type, transcript, previous note). A journal for a different transcript can never resume the wrong note. Tests on a temp dir.
- [x] **16.5b** `LlmConversation.seedHistory(turns)`: seed a fresh conversation with completed user/assistant turns, role-preserving, so the model sees exactly the history an uninterrupted run would have. Vendored `flutter_gemma_litertlm` gains a small API on the virtual session (`_history` is the same list the cancel patch rebuilds from); the app's `openChat` path exposes it. Unit tests on the Dart side.
- [x] **16.5c** `MultipassRunner.run(resume: journal)`: journaled turns are not asked again (recorded with `resumed: true`, 0 tokens); the conversation is seeded with them; generation continues at the first missing turn. Tests with the fake conversation, including a resume that starts mid-chunk of a split transcript.
- [x] **16.5d** The app: `NoteGenerationService` journals every multipass run; on relaunch the encounter list marks an encounter whose journal is incomplete, and opening it resumes generation. The journal is deleted when the note is saved. Encounter transcript must already be on disk at generation start (check `NoteService.saveEncounter` timing).
- [x] **16.5e** RESULT 2026-09-19, all seven kill points covered. Byte identity is NOT the criterion: resumed notes diverge from the uninterrupted note in some sections after the resume point (cause unverified: re-tokenised journal text, the native template rendering a seeded preface, or the seed). The check is content. `tool/phone_kill_resume_arm.sh` force-stops the app after K journaled turns and relaunches; three runs (thalamus `phone_multipass_group_session_kill4`, `_kill_pass2`, `_kill_k5`): 12 killed cases, every point 1-7 at least once; 108 of 108 unkilled rows byte-identical to `phone_multipass_group_pguard`. Anchor recall on the killed cases: 354 found uninterrupted, 353 resumed (`reports/kill_resume_by_kill_point.tsv`). Read line by line, the two losses are paraphrase, not missing content, except one: va_H017 (killed after turn 1) no longer names the painful shoulder movements ("overhead reach, abduction"), still records stiffness and mild pain on movement. Whole-run scores 0.832 and 0.827 vs 0.829. No loops, no untraceable digits, contradictions unchanged. The poll must be 1 s: at 5 s one kill landed a turn late. Not measured: the resume cost per kill as a number.
- [x] **16.5f** Encounter-list resume on the phone, 2026-09-19, demo transcript, normal debug build. Generate, force-stop at 3 journaled turns (28 s), relaunch: the list shows "Note interrupted. Tap to resume." BUG FOUND: tapping it reopened the transcript and generated NOTHING for 10 min. The resume auto-start ran `_generateNote` on the first frame while `checkModelExists()` (started unawaited in initState) had not finished, so the status read notDownloaded and it returned. A manual Generate on the same screen resumed at turn 4 (3 -> 5 turns in 25 s), which isolated the cause. FIX: the auto-start waits for that check. Re-run on the fixed build: tap -> turns 4-8 generated unaided in 40 s; Save wrote the note and emptied the journal directory. Log: thalamus `harness/runs/phone_encounter_resume_demo.log`. CLOSED 2026-09-20: `test/screens/encounter_screen_resume_test.dart` pumps EncounterScreen with a stand-in ModelManager (new `modelManagerOverride`, the only service a widget test needs; path_provider mocked) whose check takes 50 ms and which records any read of `status` before it finishes. Seen to fail on the pre-fix line ("generation started before the model check finished") and pass after. 525 tests. The ongoing notification during generation was not checked in this run (POST_NOTIFICATIONS shows granted, USER_SET).

## Phase 17: The note reads as a note (Grey, 2026-10-21)
Watching the take-14 cut, Grey: the admission note streams with Reason for
Admission at the BOTTOM, then on completion the view lands on Physical
Exam and Data; and the markdown asterisks look strange to anyone who does
not read markdown. Cause of the first (code + frames, 2026-10-21): the
stream is generation order (Reason for Admission is the last turn); at the
end `renderNote` reorders to `displayOrder` but the scroll offset stays,
now over the last two display sections. A new demo take follows this phase.

- [x] **17a** `lib/services/note/note_markdown.dart`: markdown <-> Quill Delta for the shapes generated notes use (census of 360: headings, `* ` bullets at indent 0/4/8, plain and blank lines, `**bold**`, `*italic*`); anything else kept as text. markdown_quill failed 360/360 (`*`->`-`, `\.` escapes), so it is not used. `test/widgets/note_markdown_roundtrip_test.dart`: all 360 notes (`tool/build_note_fixtures.py`, five types; consultSpecialty has no saved run) byte-identical through Quill's own Document; seen failing (italic as `_x_`: 10 of 360).
- [x] **17b** `NoteEditor` on flutter_quill 11.6.0, same public API (onChanged gives markdown; insertAtCursor; setTentative/commitTentative/clearTentative, preview shown underlined; undo; shrinkWrap). Dictated text is inserted plain (seen failing without it: text typed after `**Assessment:**` joined the bold). `note_editor_test.dart` ported, 14 tests; 569 total. NOT yet seen on a screen: no phone attached and no Xvfb on this machine; 17d checks the look.
- [x] **17c** Stream in display order: each paint renders the partial note with `renderNote(order: displayOrder)`; the view follows the section being written (`NoteEditorState.revealSection`, the last heading in the stream) until the clinician drags the page, and shows the note's top when generation ends (`revealTop`). Widget tests for both reveals in a page scroll, seen failing with the scroll disabled; 572 tests. The screen's stream loop itself has no widget test (the note generation service is not injectable); 17d watches it on the phone.
- [ ] **17d** Phone: one admission generation filmed; then the demo re-take.

## Known Cleanup
Both of these were written before the multipass rewrite and NEITHER has been
re-checked since. Each needs a measurement before it needs a fix.
- ~~Gemma adds "Explanation of Changes" to notes~~ — MEASURED 2026-10-06 and
  gone: **0 of 2,521 stored notes** carry any commentary tell, across every
  `thalamus/harness/runs/*.jsonl`. The probe was proved first — it catches all
  five planted positives ("Explanation of Changes", "Note:", "Here is the SOAP
  note", "I have added", "As an AI") and passes two clean notes. Re-check with
  `thalamus/harness/commentary_check.py --self-check`.
  CAVEAT: all 2,521 are transcript→note runs. No spot-weld output is stored
  anywhere, so the spot-weld prompt is UNMEASURED for commentary, and it is the
  one carrying a rewrite instruction.
- (lens, not sensorium) `lens/training/convert_to_onnx.py` used the wrong export
  class for conversation NER. Conversation NER is not in the pipeline.

"Model activation on app restart" was dropped from this list on 2026-10-06. It
had no reproduction, no measurement and no owner; `encounter_screen` already
re-activates before every generation. If it recurs, write it down with the
steps that produce it.

## Test Summary
527 tests green as of 2026-10-06. The count fell from 535 because
`full_pipeline_test.dart` and `conversation_ner_test.dart` were deleted (see
Phase 6); one assertion from them moved to `mdm_ner_test.dart` and the
spot-weld load test was added.
Zero lint violations (very_good_analysis).
