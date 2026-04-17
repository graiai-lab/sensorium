# Dictation Voice Commands — Specification

## Problem

MedASR outputs raw text with structured tokens (`{comma}`, `{newline}`, `[SECTION HEADERS]`) that need post-processing. Beyond that, clinicians need hands-free control over formatting and editing while dictating. The specific phrases people use for commands vary — "new line" vs "next line" vs "line break" — so commands must be customizable per-user.

## Goals

1. Recognize spoken commands in dictated text and execute them (formatting, editing)
2. Let users customize which phrases trigger which commands
3. Track dictation segments for granular undo/redo
4. Never lose text — every destructive action must be undoable

## Non-Goals

- Voice-activated UI navigation (e.g., "go to settings")
- Real-time command feedback (visual flash on command execution is nice-to-have, not required)
- Speech-to-command via a separate model (we intercept commands in the transcribed text)

---

## Command Types

### Formatting Commands

| Command ID | Default Phrases | Action |
|------------|----------------|--------|
| `new_line` | "new line", "next line" | Insert `\n` |
| `new_paragraph` | "new paragraph", "next paragraph" | Insert `\n\n` |
| `bullet` | "bullet", "bullet point" | Insert `\n- ` |
| `period` | "period", "full stop" | Insert `.` |
| `comma` | "comma" | Insert `,` |
| `colon` | "colon" | Insert `:` |
| `semicolon` | "semicolon", "semi colon" | Insert `;` |

### Editing Commands

| Command ID | Default Phrases | Action |
|------------|----------------|--------|
| `backspace` | "backspace", "back space" | Delete last character |
| `delete_word` | "delete word", "scratch word" | Delete last word (back to previous space/newline) |
| `scratch_that` | "scratch that", "delete that" | Delete last transcript segment |
| `undo` | "undo" | Undo last action (restores deleted text) |
| `redo` | "redo" | Redo last undone action |

### How Commands Are Detected

Commands are detected **after** MedASR returns a segment. The entire segment text is scanned for exact phrase matches (case-insensitive). If a segment consists entirely of a command phrase (possibly with surrounding whitespace/punctuation), the command is executed instead of inserting the text.

If a segment contains a command phrase mixed with other content, the command phrase is replaced with its action output and the remaining text is inserted normally. Example: "history of chest pain period new line" becomes "history of chest pain.\n".

Commands are matched longest-first to avoid ambiguity ("bullet point" before "bullet", "new paragraph" before "new line" before "new").

---

## Segment Tracking & Undo

### Segment History

`DictationAsrService` maintains an ordered list of dictation actions:

```dart
class DictationAction {
  final DictationActionType type; // insert, delete, format
  final String text;              // what was inserted or deleted
  final int cursorOffset;         // where in the note it was applied
}
```

### Undo Stack

Two stacks: `_undoStack` and `_redoStack`, both `List<DictationAction>`.

- Every insert/delete/format pushes onto `_undoStack`
- "undo" command pops from `_undoStack`, reverses the action, pushes onto `_redoStack`
- "redo" command pops from `_redoStack`, re-applies, pushes onto `_undoStack`
- Any new non-undo action clears `_redoStack` (standard undo/redo behavior)

### "scratch that" behavior

Deletes the text inserted by the most recent `insert` action on the undo stack. This is segment-level granularity — one "scratch that" removes one transcript chunk, not the entire note.

---

## MedASR Post-Processing Pipeline

Processing order for each raw MedASR segment:

1. **Token replacement**: `{comma}` → `,`, `{period}` → `.`, `{colon}` → `:`, `{newline}` → `\n`, `{hyphen}` → `-`
2. **Bracket stripping**: Remove all `[` and `]` characters
3. **Remaining token cleanup**: Remove any `{...}` tokens not matched in step 1
4. **Filler removal**: Strip standalone "uh", "um"
5. **Unintelligible removal**: Strip "echo intelligible", "unintelligible", and similar
6. **Voice command detection**: Scan for command phrases, execute commands, remove command text
7. **Whitespace cleanup**: Collapse multiple spaces, trim
8. **Capitalization**: Capitalize first letter after sentence-ending punctuation or at note start

---

## Settings — Voice Command Customization

### Data Model

```dart
class VoiceCommandConfig {
  final String commandId;       // e.g., "new_line"
  final String displayName;     // e.g., "New Line"
  final String actionText;      // e.g., "\n" (what gets inserted)
  final List<String> phrases;   // trigger phrases, case-insensitive
  final bool enabled;           // can be toggled off
}
```

Stored in `settings.json` under a `voiceCommands` key. Only user-modified commands are persisted — defaults are hardcoded and merged at load time.

### Settings UI

A new section in the Settings screen: **"Dictation Voice Commands"**

For each command:
- Toggle switch (enabled/disabled)
- Display name (read-only)
- List of trigger phrases with add/remove
- "Reset to defaults" per command

### Default Persistence

On first launch, no `voiceCommands` key exists in settings.json. The app uses hardcoded defaults. When the user modifies any command, the full command config is written to settings.json. This way:
- App updates can add new default commands without overwriting user customizations
- Users who never touch settings get sensible defaults with zero configuration

---

## Behaviors

```
Given a dictation segment "chest pain new line"
When voice command processing runs
Then "chest pain\n" is inserted into the note

Given a dictation segment "new paragraph"
When voice command processing runs
Then "\n\n" is inserted at the cursor (no other text)

Given a dictation segment "bullet point assessment"
When voice command processing runs
Then "\n- assessment" is inserted

Given dictation segments ["chest pain", "worse with exertion"]
When the user says "scratch that"
Then "worse with exertion" is removed from the note
And "chest pain" remains

Given the user said "scratch that" (removing "worse with exertion")
When the user says "undo"
Then "worse with exertion" is restored

Given the user has customized "new line" phrases to ["next line", "line break"]
When the user says "new line"
Then the literal text "new line" is inserted (not a command)
When the user says "next line"
Then a newline character is inserted

Given a dictation segment "echo intelligible"
When post-processing runs
Then nothing is inserted (stripped as unintelligible)

Given a dictation segment "{colon} history of present illness"
When post-processing runs
Then ": History of present illness" is inserted
```

---

## Edge Cases

- **Command at segment boundary**: "chest pain" [segment break] "new line" — works because each segment is processed independently
- **Command as medical term**: "period" could be menstrual period — mitigated by context (if "period" is the entire segment, it's a command; if embedded in "missed her last period", it's not)
- **Multiple commands in one segment**: "new line bullet point" → `\n\n- ` — processed left-to-right, longest match first
- **Empty result after processing**: If all text in a segment is commands/fillers/unintelligible, nothing is inserted (no empty space added)
- **Undo stack size**: Cap at 100 actions to prevent unbounded memory growth
