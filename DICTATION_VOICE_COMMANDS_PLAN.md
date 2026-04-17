# Dictation Voice Commands — Implementation Plan

## Phase 1: MedASR Post-Processing Cleanup

**Goal**: Clean, readable dictated text with no artifacts.

### Tasks
- [ ] 1.1 Move `_formatSegment` logic from `DictationAsrService` into a dedicated `MedasrPostProcessor` class (pure function, easily testable)
- [ ] 1.2 Add unintelligible stripping ("echo intelligible", "unintelligible", etc.)
- [ ] 1.3 Add capitalization after `.`, `?`, `!` and at segment start (not just note start)
- [ ] 1.4 Write unit tests for all post-processing rules (token replacement, bracket stripping, filler removal, unintelligible removal, capitalization)
- [ ] 1.5 Verify on device — dictate a full HPI, confirm clean output

**Files touched**: `lib/services/asr/medasr_post_processor.dart` (new), `lib/services/asr/dictation_asr_service.dart`, `test/services/asr/medasr_post_processor_test.dart` (new)

---

## Phase 2: Voice Command Engine

**Goal**: Detect and execute voice commands in post-processed text.

### Tasks
- [ ] 2.1 Create `VoiceCommandConfig` model with `commandId`, `displayName`, `actionText`, `phrases`, `enabled`
- [ ] 2.2 Create `VoiceCommandProcessor` class:
  - Takes a segment string + list of active commands
  - Returns `VoiceCommandResult` containing: text to insert (with commands replaced by their actions), list of editing commands to execute
  - Matches longest phrase first, case-insensitive
  - Handles pure-command segments (returns only the action, no text)
  - Handles mixed segments ("chest pain new line" → "chest pain\n")
- [ ] 2.3 Define hardcoded default commands (formatting: new_line, new_paragraph, bullet, period, comma, colon, semicolon)
- [ ] 2.4 Wire `VoiceCommandProcessor` into `DictationAsrService` — runs after `MedasrPostProcessor`
- [ ] 2.5 Unit tests: pure command, mixed command, multiple commands, no command, disabled command, unknown phrase

**Files touched**: `lib/services/asr/voice_command_processor.dart` (new), `lib/models/voice_command_config.dart` (new), `lib/services/asr/dictation_asr_service.dart`, `test/services/asr/voice_command_processor_test.dart` (new)

---

## Phase 3: Segment Tracking & Undo/Redo

**Goal**: Every dictation action is tracked and reversible.

### Tasks
- [ ] 3.1 Create `DictationAction` model (`type`, `text`, `cursorOffset`)
- [ ] 3.2 Add `_undoStack` and `_redoStack` to the dictation flow (in `EncounterScreen` or a new `DictationEditController`)
- [ ] 3.3 Every insert (text or formatting command) pushes onto undo stack
- [ ] 3.4 Implement editing commands in `VoiceCommandProcessor`:
  - `backspace` — delete last character at cursor
  - `delete_word` — delete back to previous space/newline
  - `scratch_that` — pop last insert action from undo stack, remove that text
  - `undo` — reverse last action, push to redo stack
  - `redo` — re-apply last undone action
- [ ] 3.5 Cap undo stack at 100 entries
- [ ] 3.6 Wire undo/redo into `NoteEditorState.insertAtCursor` — editing commands manipulate the controller directly
- [ ] 3.7 Unit tests: insert → scratch_that → undo → redo cycle, backspace, delete_word, stack overflow at 100

**Files touched**: `lib/models/dictation_action.dart` (new), `lib/screens/encounter_screen.dart`, `lib/widgets/note_editor.dart`, `test/models/dictation_action_test.dart` (new)

---

## Phase 4: Settings Persistence & UI

**Goal**: Users can customize voice command phrases in Settings.

### Tasks
- [ ] 4.1 Add `voiceCommands` field to `SettingsService` — load/save/merge with defaults
- [ ] 4.2 Build voice commands settings section in `SettingsScreen`:
  - List of commands with enable/disable toggle
  - Tap to expand → show/edit/add/remove trigger phrases
  - "Reset to defaults" button per command
- [ ] 4.3 Wire `SettingsService.voiceCommands` into `VoiceCommandProcessor` on encounter start
- [ ] 4.4 Unit tests for settings persistence (load defaults, save custom, merge on upgrade)
- [ ] 4.5 On-device test: customize a phrase, dictate with it, verify it works

**Files touched**: `lib/services/settings_service.dart`, `lib/screens/settings_screen.dart`, `test/services/settings_service_test.dart`

---

## Phase 5: Polish & Edge Cases

### Tasks
- [ ] 5.1 Handle "period" ambiguity — if embedded in a longer medical phrase, don't treat as command
- [ ] 5.2 Visual feedback when a command is executed (brief highlight or toast, non-blocking)
- [ ] 5.3 Remove debug `MEDASR RAW/FORMATTED/ACCUMULATED` log lines
- [ ] 5.4 Full on-device test: dictate a complete HPI with commands (new line, bullet, scratch that, undo), verify note quality
- [ ] 5.5 Run full test suite, ensure 0 lint issues

---

## Dependency Order

```
Phase 1 (post-processing) → Phase 2 (commands) → Phase 3 (undo) → Phase 4 (settings) → Phase 5 (polish)
```

Each phase is independently shippable. Phase 1 alone improves dictation quality. Phase 2 adds the core feature. Phase 3 makes it safe. Phase 4 makes it customizable. Phase 5 makes it production-ready.

## Estimated Scope

- ~5 new files, ~3 modified files
- ~400 lines of production code, ~300 lines of tests
- No new dependencies
