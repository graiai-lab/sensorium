# Dictation Partial Hypotheses — SPEC

## Problem
Current dictation mode only shows text after a VAD-detected pause or after a 10s force-flush. Physicians no longer tolerate multi-second blank gaps while speaking — the expectation set by modern dictation products (DAX, Abridge, Google voice typing, cloud Speech-to-Text) is that words appear ~1s after being spoken, even mid-sentence.

Naïvely shortening the 10s ceiling creates splice artifacts: MedASR is a non-streaming Conformer whose accuracy depends on seeing the full utterance. Committing text every 2-3s produces a measurably worse transcript than letting VAD segment naturally.

## Solution
Partial hypotheses with finalization. The model of every modern streaming ASR product:

- While an utterance is in flight, re-decode the accumulated audio every ~1.2s and display the result as **tentative** text (visually distinct — composing underline).
- When VAD fires end-of-speech, do one final decode on the complete utterance and **commit** — the tentative styling is dropped and the text becomes part of the note.
- A hard ceiling remains (20s) to bound decode latency, but it commits the current tentative text rather than splicing at an arbitrary sample boundary, then begins the next segment with overlap for context continuity.

MedASR is used for *both* preview and final — the preview is just the same model run on a shorter buffer. No second streaming model is introduced.

## Scope
**In scope:**
- Dictation mode only.
- MedASR-based preview re-decode on a periodic timer while in-utterance.
- Inline tentative/committed text distinction in `NoteEditor` via `TextEditingValue.composing`.
- Hard ceiling behavior change: commit tentative, overlap next segment.

**Out of scope:**
- Conversation mode (Parakeet path unchanged — conversations don't have this UX).
- Stable-prefix optimization (compare consecutive re-decodes, commit tokens that stopped changing). Worth doing later; not V1.
- Word-level confidence, N-best, or alternatives UI.
- Any MedASR model change, re-export, or tokenizer change.

## Contracts

### `DictationAsrService` (new public surface)
- `Stream<String> get partialTextStream` — broadcast stream emitting preview text each time a preview decode completes. Includes the full current utterance decode (not a delta). Empty string permitted (preview produced nothing).
- `Future<void> processPreview(Float32List samples)` — decode a preview. Never mutates `_text`, `currentText`, or `_lastSegmentText`. Emits on `partialTextStream`.
- Suppression: if a preview is already in flight, subsequent calls are dropped (no queuing).
- `void clearPreview()` — cancel any in-flight preview flag, reset preview-facing state. Idempotent.
- `processSegment` behavior unchanged (still the authoritative commit path).

### `AudioCaptureService` (timer owner)
- While `_isInUtterance == true` and mode is dictation, fire a preview tick every `_previewIntervalMs` (default 1200ms).
- Each tick snapshots `_currentSegmentAudio` to a new `Float32List` and calls `dictationAsr.processPreview`. Never mutates the live buffer.
- Timer is cancelled on speech-end, on force-flush (hard ceiling), and on `stopRecording`.
- First tick fires after one interval — not immediately on speech-start (prevents wasted decode on 300ms of audio).
- Audio below `_minSegmentSamples` is not previewed (same floor as commit path).

### Hard ceiling change
- Current: at 10s in-utterance, commit and continue in same utterance with no overlap.
- New: at 20s (raised — preview is doing the live-feel job, ceiling exists only to bound decode time), commit tentative as final, then continue in same utterance. Next segment starts with the last ~1.5s of audio prepended for context continuity.

### `NoteEditor` (UI)
- New methods on `NoteEditorState`:
  - `setTentative(String text)` — place `text` at the cursor position (replacing any existing tentative range), mark it as `TextEditingValue.composing`. Does NOT fire `onChanged` (tentative is not committed content).
  - `commitTentative(String text)` — replace the current tentative range with `text` as normal (non-composing) content. Fires `onChanged`. Moves cursor to end of inserted text.
  - `clearTentative()` — remove tentative range entirely (used when user starts editing manually, or when recording is stopped before any commit).
- Existing `insertAtCursor` is kept for compatibility (demo mode still uses it) but the live dictation path switches to the tentative/commit API.

### `EncounterScreen` (wiring)
- Subscribes to `dictationAsr.partialTextStream` in `initState` (non-demo only).
- On partial text: calls `editorState.setTentative(text)` with the preview (with the same leading-space prefix logic as commit).
- On commit (existing `_onAsrUpdate` path): calls `editorState.commitTentative(segment)` instead of `insertAtCursor(segment)`.
- On user focus change (editor gains focus): calls `editorState.clearTentative()` and `dictationAsr.clearPreview()`.

## Given / When / Then

### G/W/T 1: Short utterance, natural pause
- **Given** dictation is recording and MedASR is loaded
- **When** the user says "chief complaint shortness of breath" (≈3s) and pauses
- **Then** at ~1.2s a preview appears underlined (e.g. "chief complaint")
- **And** at ~2.4s the preview updates (e.g. "chief complaint shortness of")
- **And** on VAD end-of-speech, the preview is replaced by the final decode (underline cleared), text is part of the note

### G/W/T 2: Long utterance without pauses
- **Given** dictation is recording
- **When** the user speaks continuously for 25s
- **Then** previews tick roughly every 1.2s (or longer if decode lags)
- **And** at the 20s ceiling, the current tentative text is committed as final, the underline clears, and the timer continues the next preview cycle with ≈1.5s of overlap
- **And** on eventual VAD end, the remaining tail is committed as a new segment

### G/W/T 3: User edits manually mid-preview
- **Given** a preview is currently showing as tentative underlined text at the cursor
- **When** the user taps into the editor to edit manually
- **Then** the tentative text is cleared (underline disappears, no preview content remains in the editor)
- **And** `clearPreview()` is called so no in-flight preview commits into the edit

### G/W/T 4: Stop recording mid-utterance
- **Given** an utterance is in flight with tentative text showing
- **When** the user presses Stop
- **Then** `stopRecording` runs its existing final-flush path, which produces a final commit
- **And** the final commit replaces the tentative text (same path as VAD end-of-speech)
- **And** if the in-flight audio is below `_minSegmentSamples`, the tentative is cleared with no commit

### G/W/T 5: Preview decode lags
- **Given** the device is slow and a preview decode is still running when the next timer tick fires
- **When** the next tick arrives
- **Then** it is dropped (suppression flag still set) — no queue builds up
- **And** the in-flight decode completes normally and emits its (now slightly stale) result

### G/W/T 6: User consumes demo mode
- **Given** `widget.isDemo == true`
- **When** dictation runs
- **Then** no preview stream subscription is created, no preview UI state exists — demo path is bit-identical to current behavior

## Non-goals / explicit rejections
- **Don't introduce a second streaming ASR model for preview.** MedASR is the model; it's fast enough on modern hardware for previews. Running two models doubles memory and introduces a quality divergence between preview and commit.
- **Don't ship a stable-prefix optimization in V1.** It's a real improvement but requires token-timestamp logic and consecutive-decode comparison. Ship tentative/commit first, then add stability as a second pass.
- **Don't redesign NoteEditor to RichText.** `TextEditingValue.composing` is the platform primitive for exactly this. Use it.

## Risk register
- **Preview decode is too slow on target devices.** Mitigation: Phase 4 measures real RTF on OnePlus hardware; if MedASR-on-NNAPI is RTF > 0.15 for 15s audio, raise preview interval (1500-2000ms) and/or lower hard ceiling so buffer stays small. If still too slow, fallback is to shrink the preview buffer to a sliding window (last 8s, not the full utterance) — explicitly a Phase 4 decision, not V1 default.
- **Composing range interferes with IME / software keyboard.** Mitigation: on-device Android text field already handles IME composing natively. Our composing range is set while editor is not focused (during recording). If user focuses during preview, we clear composing before IME can see it.
- **Preview text flickers distractingly.** Mitigation: composing underline is subtle; users perceive it as "the system is still thinking." If field testing shows jitter is still disruptive, stable-prefix becomes high priority.

## Files touched
- `lib/services/asr/dictation_asr_service.dart` — add preview stream, `processPreview`, suppression, `clearPreview`
- `lib/services/audio/audio_capture_service.dart` — add preview timer, speech-start/end/force-flush cancellation, hard ceiling change (10s → 20s with overlap)
- `lib/widgets/note_editor.dart` — add `setTentative` / `commitTentative` / `clearTentative` using `TextEditingValue.composing`
- `lib/screens/encounter_screen.dart` — subscribe to `partialTextStream`, switch commit path to `commitTentative`, clear-on-focus
- `test/services/asr/dictation_asr_service_test.dart` — preview emission, suppression, clear
- `test/services/audio/audio_capture_service_test.dart` — timer lifecycle, hard ceiling with overlap
- `test/widgets/note_editor_test.dart` — tentative/commit/clear behavior

No changes to model files, sherpa_onnx configuration, or commit-path decoding.
