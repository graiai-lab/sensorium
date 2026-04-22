# ASR Worker-Isolate Refactor — PLAN

Reference: `DICTATION_ISOLATE_REFACTOR_SPEC.md`.

Four phases, each green-committable. Don't start phase N+1 before N passes tests + analyze.

## Phase 1 — `_IsolatedOfflineRecognizer` helper

**Goal:** Build and unit-test the isolate protocol in isolation from either service.

### Tasks

1.1 Create `lib/services/asr/isolated_offline_recognizer.dart`:

- Top-level `_workerEntrypoint(_WorkerInit init)` function (must be top-level, not a closure — Dart isolate constraint).
- Sealed request/response types with monotonic `int id` for correlation:
  - `_InitRequest`, `_DecodeRequest`, `_DisposeRequest`
  - `_InitResponse(id, success, error?)`, `_DecodeResponse(id, text)`, `_ErrorResponse(id, message)`
- Public class `IsolatedOfflineRecognizer`:
  - Constructor with a `configBuilder` (top-level function reference) and a display name for error messages
  - `Future<void> spawn()` — `Isolate.spawn(_workerEntrypoint, _WorkerInit(sendPort, configBuilder))`, await `_InitResponse`
  - `Future<String> decode(Float32List samples)` — allocate id, register `Completer<String>`, send `_DecodeRequest`, return the completer's future
  - `Future<void> dispose()` — send `_DisposeRequest`, wait for exit signal, close receive port
  - `_pending: Map<int, Completer<String>>`, `_nextId: int`
  - `bool get isAlive`
- Handle `Isolate.onError` / `Isolate.onExit`: complete all `_pending` completers with descriptive errors, set `_isAlive = false`

1.2 Tests (`test/services/asr/isolated_offline_recognizer_test.dart`):

Parameterize the helper with a `configBuilder` — for tests, pass a factory that builds a **fake recognizer** with deterministic output. This lets us exercise the isolate protocol without a real model.

Testable behaviors:
- `spawn()` completes; `isAlive` is true
- `decode()` returns expected text from the fake
- Two concurrent `decode()` calls return correct text each (id correlation works)
- `dispose()` kills the worker; `isAlive` flips to false
- Post-dispose `decode()` throws immediately
- Simulated worker crash (fake factory throws after N calls) → in-flight decode rejects, subsequent calls reject, `isAlive` false
- Fresh instance can spawn after a previous one was disposed or crashed

**Green criterion:** new tests pass, `flutter analyze` clean, existing tests green.

## Phase 2 — `DictationAsrService` adopts the helper

**Goal:** MedASR decode runs on a worker isolate. Public API unchanged.

### Tasks

2.1 In `dictation_asr_service.dart`:
- Replace `sherpa.OfflineRecognizer? _recognizer` with `IsolatedOfflineRecognizer? _worker`
- Define a top-level `_buildMedasrRecognizer(ModelPaths paths)` helper (the `configBuilder` passed to `IsolatedOfflineRecognizer`). Takes model + tokens paths as plain strings, returns a constructed `sherpa.OfflineRecognizer`.
- `_initializeOnce()`: resolve paths on main, build `_IsolatedOfflineRecognizer` with the paths closure, `await _worker!.spawn()`, handle failure → set `_initFuture = null` for retry
- `processSegment()`: `final text = await _worker!.decode(samples);` — rest of logic (post-processor, text buffer, `_textController.add`) unchanged
- `processPreview()`: `final text = await _worker!.decode(samples);` — rest of logic (post-processor, partial emit) unchanged. Preserves `_previewInFlight` + `_isProcessing` guards.
- `dispose()`: `await _worker?.dispose()` then `super.dispose()`

2.2 Tests (`test/services/asr/dictation_asr_service_test.dart`):
- Existing tests (uninitialized no-op, short-sample no-op, stream plumbing, `clearPreview`, dispose safety) should still pass — verify
- Adjust assertions for any subtle timing shifts (`await Future<void>.delayed(Duration.zero)` may need a longer tick)
- No new integration test here — real-model decode is covered in Phase 4 on-device

**Green criterion:** all existing sensorium tests pass (166 + any new), `flutter analyze` clean, `dart format` clean.

## Phase 3 — `ConversationAsrService` adopts the helper

Same pattern as Phase 2, for the conversation path.

### Tasks

3.1 Top-level `_buildParakeetRecognizer(ModelPaths paths)` function.

3.2 Replace `_recognizer` with `_worker`, plumb through `initialize`, `processSegment`, `reset`, `dispose`. Diarization call stays on main — after awaiting worker decode, run the diarization step synchronously and emit the enriched segment.

3.3 Verify existing conversation tests still pass; adjust if timing shifts.

**Green criterion:** all sensorium tests pass, `flutter analyze` clean.

## Phase 4 — Error recovery + on-device validation + deferred Phase 3 edge-case tests

### Tasks

4.1 Worker-crash surface in both services:
- `_initializeOnce()` checks `_worker?.isAlive` before returning — if false, spawns a fresh one
- Decode call paths: if `_worker == null` or `!_worker!.isAlive`, emit an error status and return without throwing (current behavior for uninitialized)
- `isInitialized` getter reflects `_worker?.isAlive ?? false` so UI can react

4.2 Tests for crash recovery:
- In a test, spawn a helper with a factory that builds a "fake" whose decode throws after N calls (or whose constructor throws on second spawn)
- Verify: first decode succeeds, next decode rejects with error, re-init works

4.3 On-device validation on OnePlus 15:
- Reproduce the 4 dictation scenarios from the partial-hypotheses session: short (~5s), medium (~15s), long (~25s with sustained speech), manual-edit-during-preview
- Explicit confirmation: end-of-long-utterance has NO visible tentative-underline freeze (vs. the observable freeze before the refactor)
- Measure decode time: should match previous RTF of 0.013–0.035 (worker overhead ~1ms port round-trip, imperceptible)
- Kill + restart the app several times to verify no isolate leak in production runs

4.4 Phase 3 edge-case tests for partial hypotheses (deferred from earlier session, written against post-refactor architecture):
- `stopRecording` mid-utterance → tentative is replaced by final commit
- Stop with no in-flight content → tentative cleared without commit
- User focus during preview → tentative cleared + `clearPreview` called
- Hard-ceiling force-flush retains overlap, next segment's head equals flushed tail's last 1.5s
- Concurrent `processSegment` + `processPreview` suppression holds on the new code path

**Green criterion:** on-device run passes all 4 dictation scenarios without visible freeze, error-recovery tests pass, all Phase 3 edge-case tests pass, `flutter analyze` clean, full test suite green.

## Non-trivial risks to watch during implementation

- **Worker entrypoint must be top-level.** `Isolate.spawn` doesn't accept closures that capture state. All init data goes in the `_WorkerInit` message payload as plain serializable data.
- **configBuilder must also be top-level.** When the helper is generic, the builder function itself is passed as a reference — Dart only allows this if it's a top-level function, not a method or closure.
- **Model paths resolve on main.** Building paths (via `path_provider`) requires platform channels, which background isolates may not have. Resolve paths on main, send them as strings to the worker.
- **First decode is post-spawn, not post-model-load.** If we want init to actually load the model, the `_InitRequest` handler on the worker must construct the recognizer (not just register the factory). Confirm the recognizer construction actually loads weights (it does for sherpa offline models).
- **Android adb break mid-decode**: if debug VM service loses its connection during a worker decode, we've seen the tool kill the app. Not a real issue, but a repro source during development. Mitigate by using `adb` logcat + intent-launch for on-device verification rather than `flutter run`.
- **Listener isolate safety**: `notifyListeners()` on a `ChangeNotifier` only works on the isolate that owns the Flutter engine. All `notifyListeners` calls stay on main — we never call them from the worker (worker doesn't have the service object).

## Rollback plan
If Phase 2 or 3 introduces a regression that can't be diagnosed in the session, revert just those service files — `IsolatedOfflineRecognizer` is pure addition and can stay in place with no effect. The revert is a single commit.
