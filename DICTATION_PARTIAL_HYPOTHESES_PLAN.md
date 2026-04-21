# Dictation Partial Hypotheses — PLAN

Reference: `DICTATION_PARTIAL_HYPOTHESES_SPEC.md`.

Four phases. Each phase has tests and is committable on its own. Do not start Phase N+1 until Phase N is green.

## Phase 1 — Preview decode pipeline (no UI)

**Goal:** Produce preview decodes on a periodic timer and expose them on a stream. No UI changes — verified purely by tests + logs.

### Tasks
1.1 Add to `DictationAsrService`:
- `_partialTextController = StreamController<String>.broadcast()`
- `Stream<String> get partialTextStream`
- `bool _previewInFlight = false`
- `Future<void> processPreview(Float32List samples)`:
  - Early-return if not initialized, samples < `_minSamples`, `_previewInFlight`, or `_isProcessing` (commit decode in progress).
  - Set `_previewInFlight = true`.
  - Run sherpa decode identically to `processSegment` but **do not** mutate `_text` / `_lastSegmentText`.
  - Post-process with `MedasrPostProcessor` using `previousText: _text.toString()` (so it dedupes against already-committed content).
  - Emit result on `_partialTextController`.
  - Always clear `_previewInFlight` in `finally`.
- `void clearPreview()`:
  - Resets `_previewInFlight` flag (decode itself can't be cancelled — flag just lets the next tick through).
  - Emits empty string on `_partialTextController` so subscribers clear their UI state.
- Close `_partialTextController` in `dispose`.

1.2 Add to `AudioCaptureService`:
- `static const int _previewIntervalMs = 1200;`
- `static const int _maxSegmentSeconds = 20;` (raised from 10)
- `static const int _overlapSamples = _sampleRate * 3 ~/ 2;` (1.5s context overlap on force-flush)
- `Timer? _previewTimer;`
- Start timer in `_handleSpeechStart` (dictation mode only):
  - `_previewTimer = Timer.periodic(Duration(milliseconds: _previewIntervalMs), _emitPreview);`
- `void _emitPreview(Timer _)`:
  - Skip if `!_isInUtterance`, `_currentSegmentAudio.length < _minSegmentSamples`, or `_dictationAsr == null`.
  - Snapshot: `final snapshot = Float32List.fromList(_currentSegmentAudio);`
  - `unawaited(_dictationAsr!.processPreview(snapshot));`
- Cancel timer in `_handleSpeechEnd`, in `stopRecording`, and at the start of `_flushCurrentSegment` for the force-flush path.
- Force-flush modification: instead of `_currentSegmentAudio.clear()`, retain last `_overlapSamples` samples as the start of the next segment.

1.3 Tests (`test/services/asr/dictation_asr_service_test.dart`):
- `processPreview` emits on `partialTextStream` without mutating `currentText`.
- Second concurrent `processPreview` call is dropped (verify only one emission for two rapid calls in same microtask).
- `clearPreview` allows the next preview through.
- Preview below `_minSamples` is no-op and emits nothing.

1.4 Tests (`test/services/audio/audio_capture_service_test.dart`):
- **Deferred.** The existing codebase has no unit tests for `AudioCaptureService` — its `startRecording` path constructs real `AudioRecorder` + `VadHandler` instances, so driving the state machine from tests requires `@visibleForTesting` surface that doesn't exist today. The preview timer lifecycle and overlap-retention behavior are straightforward (timer on a flag, sublist retention) and are exercised end-to-end by Phase 4 on-device testing. If a regression surfaces later, we'll add `@visibleForTesting` hooks then.

**Green criterion:** all new tests pass, existing tests still green, `flutter analyze` clean.

## Phase 2 — NoteEditor tentative/commit via composing range

**Goal:** Visual tentative/commit distinction in the editor. Wire preview stream.

### Tasks
2.1 Add to `NoteEditorState`:
- `int? _tentativeStart; int? _tentativeEnd;` (null when no tentative range)
- `void setTentative(String text)`:
  - If `_tentativeStart != null`, first remove the old tentative range from the controller text.
  - Insert `text` at the current cursor position.
  - Set `_controller.value = TextEditingValue(text: ..., selection: ..., composing: TextRange(start: insertStart, end: insertStart + text.length))`.
  - Do NOT call `widget.onChanged` (tentative is not committed content).
  - Guard with the existing `_userEditing` flag — skip if user is actively editing.
- `void commitTentative(String text)`:
  - Replace tentative range (if any) with `text` in the controller.
  - Clear composing: `composing: TextRange.empty`.
  - Call `widget.onChanged(newText)`.
  - Move cursor to end of inserted text.
  - `_tentativeStart = _tentativeEnd = null`.
- `void clearTentative()`:
  - If `_tentativeStart != null`, remove that range from controller text.
  - Clear composing, clear markers.
  - Does NOT fire onChanged (we're undoing tentative, not editing content).

2.2 Update `EncounterScreen`:
- Add `_partialSub` and subscribe in `initState` (non-demo, dictation mode) to `_dictationAsr.partialTextStream`.
- Handler calls `editorState.setTentative(' $text')` with the same prefix-space logic as commit.
- `_onAsrUpdate` commit branch changes `insertAtCursor('$prefix$segment')` to `commitTentative('$prefix$segment')`.
- On editor focus change to user-editing: `dictationAsr.clearPreview()` + `editorState.clearTentative()`.
- Cancel `_partialSub` in `dispose`.

2.3 Tests (`test/widgets/note_editor_test.dart`):
- `setTentative` inserts at cursor with composing range, does not fire onChanged.
- Consecutive `setTentative` calls replace previous tentative (not append).
- `commitTentative` replaces tentative with final text, clears composing, fires onChanged.
- `clearTentative` removes tentative text entirely.
- `setTentative` is a no-op while `_userEditing` is true.

**Green criterion:** widget tests pass, existing tests still green, a Linux-desktop smoke run of dictation mode shows underlined tentative → committed text.

## Phase 3 — Edge cases

**Goal:** Harden behavior against real user flows.

### Tasks
3.1 `stopRecording` mid-utterance:
- Existing `_flushCurrentSegment` in `stopRecording` produces a final commit via `processSegment` → `textStream`. Verify `_onAsrUpdate` commit branch replaces tentative correctly.
- Test: start utterance → preview tick → stopRecording → assert tentative is replaced by final text.

3.2 Stop with no in-flight content:
- Test: start recording → stop before any speech → assert no tentative text left in editor.

3.3 User focus handling (already sketched in Phase 2, validate end-to-end):
- Test (widget test): preview tentative in place → simulate focus → tentative cleared + preview cancelled.

3.4 Hard-ceiling commit interleaves cleanly:
- Test (unit on `AudioCaptureService` with mock dictation service): simulated 25s of audio → force-flush at 20s → next segment's first 1.5s of samples equals the last 1.5s of the flushed segment.
- Test (integration, if feasible in test harness): preview during long utterance → force-flush commits tentative → next preview continues.

3.5 Concurrent `processSegment` and `processPreview`:
- Preview is suppressed while `_isProcessing == true`. Add assertion / test.

**Green criterion:** all new edge-case tests pass, no regressions.

## Phase 4 — On-device validation + interval tuning

**Goal:** Confirm the feature actually feels live on real hardware, tune constants.

### Tasks
4.1 Add one-off instrumentation (guarded by `kDebugMode`):
- Log preview decode duration per call (start ts, end ts, samples, duration ms).
- Log hard-ceiling events with utterance-so-far duration.

4.2 Measure on OnePlus 15:
- Dictate three utterances: 5s, 12s, 25s.
- Record preview decode times, preview-to-display latency, total frame stutter (any > 16ms main-thread blocks).
- Confirm preview timer does not get starved (decode should not exceed interval).

4.3 Tune if needed:
- If any decode > 1100ms, raise `_previewIntervalMs` to 1500 or 2000.
- If long-utterance decode > 2500ms, consider sliding preview window (last 8s only) — adds complexity, only do if measured necessary.
- Lower `_maxSegmentSeconds` if decode time at ceiling is painful on target devices.

4.4 Remove instrumentation, commit final constants with a comment citing measured numbers.

**Green criterion:** live dictation on device — physician reading a paragraph sees words appear within ~1.2s, no visible hang, no backlog of previews, final committed text matches ezDI-baseline accuracy (preview text may be rougher — acceptable).

## Non-trivial risks to watch during implementation
- `sherpa_onnx` offline recognizer: is it thread-safe for concurrent streams (preview + commit)? If not, serialize through a single queue.
- Android main-thread jank: preview decode must happen off the UI isolate (sherpa_onnx Dart FFI — check whether the existing `processSegment` is already off-isolate, match that).
- `TextEditingValue.composing` behavior on Flutter Android: confirm the composing underline actually renders (it does on Material, but confirm on our theme).
