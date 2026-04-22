# ASR Worker-Isolate Refactor — SPEC

## Problem
`sherpa_onnx`'s offline recognizer runs decode work synchronously via FFI on the Dart main isolate. Flutter can't paint frames during the block:

- **Dictation commit decode**: 60–300ms for 2–20s buffers (measured on OnePlus 15)
- **Conversation segment decode**: similar range for Parakeet-TDT on VAD segments

For short segments this is imperceptible; for end-of-long-utterance commits during live dictation it produces a visible freeze of the tentative underline — exactly at the moment the user is looking at it. No static-UI workaround applies because the live-updating text *is* the indicator.

This is also a latent issue for every future ASR surface: larger ceilings, slower devices, and NNAPI fallbacks all make the block grow.

## Solution
Move sherpa decode onto a per-service worker isolate. The worker owns the recognizer pointer for its lifetime; the main isolate only ships audio in and strings out. The main isolate never blocks on decode.

Reference implementation: BrutalCoding/aub.ai uses the same pattern for llama.cpp FFI. sherpa_onnx issue #1140 has had this requested since 2024; nobody has delivered it upstream yet, so we build it locally.

## Scope

**In scope:**
- Shared `_IsolatedOfflineRecognizer` helper in `lib/services/asr/isolated_offline_recognizer.dart` encapsulating the isolate protocol
- `DictationAsrService` migrated to use it (MedASR on worker)
- `ConversationAsrService` migrated to use it (Parakeet-TDT on worker)
- Worker-crash detection and service re-init path
- Public service APIs unchanged — main-isolate consumers don't know anything moved
- Phase 3 edge-case tests for partial hypotheses, written against the post-refactor architecture (deferred from earlier session)

**Out of scope:**
- `SpeakerDiarizationService`: short per-call (~5–20ms), leaving on main
- Audio capture / VAD / NoteEditor / screens — no changes
- Worker pools for parallelism (sherpa is single-threaded; one worker per service is enough)
- Upstream contribution to sherpa_onnx (ship ours first, consider extracting later)
- Stable-prefix optimization for previews (separate future work)

## Contracts

### `_IsolatedOfflineRecognizer` (new)

Minimal generic wrapper around a sherpa `OfflineRecognizer` living on a worker isolate. Generic across model types — both MedASR and Parakeet configs are valid inputs.

```dart
class IsolatedOfflineRecognizer {
  IsolatedOfflineRecognizer({required this.configBuilder});

  /// Returns an initialized sherpa.OfflineRecognizer. Executed ON the
  /// worker isolate, so all closure state must be isolate-transferable
  /// (no Dart FFI pointers, no open file handles).
  final sherpa.OfflineRecognizer Function() configBuilder;

  Future<void> spawn();         // spawn + await init; throws on failure
  Future<String> decode(Float32List samples);  // one-shot decode
  Future<void> dispose();       // send dispose, await worker exit
  bool get isAlive;             // false after crash or dispose
}
```

**Isolate protocol** (internal, not exported):
- Main → worker: sealed `_Request { id, kind: init|decode|dispose, payload }`
- Worker → main: sealed `_Response { id, kind: ready|text|error, payload }`
- Requests correlated by monotonic `int id` → `Completer<String>` map on main

**Error surface:**
- `spawn()` throws if worker init fails; isAlive stays false
- `decode()` returns a Future that rejects if the worker dies mid-call or the recognizer throws
- If the worker crashes unexpectedly (`isolate.onExit` / `onError`), all pending completers reject with a clear message, `isAlive` flips to false, no further calls succeed until a new instance is constructed and spawned

### `DictationAsrService` (behavior preserved)

All public API unchanged:
- `Future<bool> initialize()` — now spawns a worker internally; idempotent via cached `_initFuture`
- `Future<void> processSegment(Float32List samples)` — forwards to worker, awaits, mutates `_text`, emits on `textStream`
- `Future<void> processPreview(Float32List samples)` — forwards to worker, awaits, emits on `partialTextStream`. `_previewInFlight` and `_isProcessing` guards still prevent queueing
- `clearPreview()`, `reset()`, `dispose()`, `consumeLastSegment()`, all getters, both streams — unchanged signatures

Internal change: `sherpa.OfflineRecognizer? _recognizer` → `IsolatedOfflineRecognizer? _worker`. The decode logic (post-processor call, text buffer accumulation, stream emission) stays on the main isolate.

### `ConversationAsrService` (behavior preserved)

Same shape as `DictationAsrService`: swap `_recognizer` → `_worker`, await the decode call.

Speaker diarization calls remain on main. Order within `processSegment`: await worker decode → receive text → run diarization → emit updated segment. Diarization stays synchronous on main (short work, no UX cost).

### Suppression / queueing policy
No change from current: single in-flight decode per service. Main-side flags (`_previewInFlight`, `_isProcessing`) reject overlapping requests before they reach the worker. The worker never needs to queue.

### Lifecycle
- `initialize()` spawns worker if not alive; subsequent calls return the cached future
- If `_worker!.isAlive` is false at call time (previous crash), `initialize()` constructs a new one
- `dispose()` awaits `_worker?.dispose()` before super.dispose()

### Timing characteristics (public stream emissions)
Current: `textStream.add(text)` fires in the same microtask as the blocking decode completes.
Post-refactor: fires after the worker response crosses the port — ~1ms port round-trip added to the decode time. Imperceptible, does not change subscriber semantics.

## Given / When / Then

### G/W/T 1 — Long commit no longer freezes UI
- **Given** dictation recording, user has spoken ~18s continuously, tentative preview is visible
- **When** VAD fires end-of-speech and commit decode begins (~300ms)
- **Then** main isolate stays unblocked for the entire decode duration
- **And** the tentative underline does NOT visibly freeze
- **And** when the worker response arrives, tentative is replaced with final text (existing behavior)

### G/W/T 2 — Preview + commit still serialize
- **Given** a preview decode is in flight on the worker
- **When** VAD end fires and `processSegment` is called
- **Then** main-side `_previewInFlight`/`_isProcessing` guard drops the overlap (current behavior)
- **And** no request is queued on the worker

### G/W/T 3 — Worker crash, graceful recovery
- **Given** dictation running with an alive worker
- **When** the worker isolate dies (simulated in test by worker-side throw / real SIGSEGV)
- **Then** any in-flight `Future` completes with an error
- **And** `_worker.isAlive` flips to false
- **And** `_isInitialized` on the service flips to false; status message indicates crash
- **And** calling `initialize()` again spawns a fresh worker successfully
- **And** previously committed `currentText` is preserved

### G/W/T 4 — Clean dispose
- **Given** service mid-encounter with an alive worker
- **When** `dispose()` is called
- **Then** worker receives dispose, frees recognizer, exits cleanly
- **And** main-side broadcast streams close
- **And** no orphaned isolate after GC (manual verification on device)

### G/W/T 5 — Conversation + diarization ordering preserved
- **Given** conversation recording, segment decoded
- **When** `processSegment` completes on worker
- **Then** transcript text is received, then diarization runs on main, then the segment is emitted with speakerId — same sequence as today

### G/W/T 6 — Tests can exercise decode logic without real model
- **Given** unit test construction of `DictationAsrService`
- **When** a test invokes decode paths
- **Then** existing tests that do not require a loaded model still pass as before (they verify early-return paths, stream plumbing, no-op behavior)

## Non-goals / explicit rejections
- **Don't use `compute()`**. It spawns a fresh isolate per call, reloading the model every time. Fatal for ASR latency.
- **Don't pool workers**. sherpa_onnx is single-threaded; one worker per service is enough.
- **Don't move diarization to a worker**. Short per-call, adds protocol complexity.
- **Don't split segments into smaller chunks to parallelize decode**. Quality drops at splice points; nothing solved.
- **Don't redesign the audio pipeline, ceiling, preview timer, or any UI surface.** Those are already right.

## Risk register
- **Isolate-transferable closure**: Dart forbids `Isolate.spawn` with a closure that captures state. Workaround: pass init parameters (model paths, config) as plain data in the init request; worker constructs the recognizer locally. Covered in Phase 1.
- **Native pointer never crosses**: sherpa_onnx's recognizer pointer lives on the worker for its whole lifetime. Verified OK: we never send it through a port.
- **First decode warmup**: model load happens on first `decode` (or better, on `spawn`). Pre-warm pattern from `initState` still works — call `initialize()` on non-UI-blocking path.
- **Android background isolates and platform channels**: background isolates don't have default access to platform channels, but we don't invoke any from the worker (only FFI). Confirm on-device in Phase 4.
- **Hot-reload memory leak (sherpa issue #2638)**: known development-only. Native memory isn't freed on hot restart. Document in helper's doc comment; irrelevant to production.
- **Float32List copy cost**: ~320KB per 20s buffer, ~1ms copy. Acceptable. If profiling shows pressure, switch to `TransferableTypedData`.
- **Debug ergonomics**: cross-isolate stack traces are less readable. Error responses from the worker MUST include the exception toString + a descriptive context tag so main-side consumers can diagnose without needing the worker trace.

## Files touched

**New:**
- `lib/services/asr/isolated_offline_recognizer.dart`
- `test/services/asr/isolated_offline_recognizer_test.dart`

**Modified:**
- `lib/services/asr/dictation_asr_service.dart`
- `lib/services/asr/conversation_asr_service.dart`
- `test/services/asr/dictation_asr_service_test.dart` (update existing tests; may need async adjustments)

**No change:**
- `lib/services/audio/audio_capture_service.dart`
- `lib/services/asr/speaker_diarization_service.dart`
- `lib/widgets/*`, `lib/screens/*`
- Model files, sherpa_onnx config
