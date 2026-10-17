/// Spot-weld service: compose Gemma edit generation + diff + scanner.
///
/// Takes a prior note + a short dictation of discrete changes. Invokes
/// Gemma via an injected generator function, runs the four deterministic
/// scanners on the edited output, computes a per-line diff, and packages
/// the result for the review UI.
///
/// The generator is injected as `Future<String> Function(String)` for
/// testability — production code binds it to `LlmService.generate`,
/// tests pass a fixed-response fake. This matches sensorium's "unit
/// tests may mock, integration tests never mock" policy (CLAUDE.md).
library;

import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/note_editing/diff.dart';
import 'package:sensorium/services/note_editing/spot_weld_scanner.dart';

/// Complete output of one spot-weld edit pass.
class SpotWeldEditResult {
  const SpotWeldEditResult({
    required this.priorNote,
    required this.dictation,
    required this.editedNote,
    required this.hunks,
    required this.findings,
  });

  /// The note that was handed to the service.
  final String priorNote;

  /// The dictation that was applied.
  final String dictation;

  /// The full edited note Gemma produced, with cosmetic wrapping stripped
  /// (code fences / leading "Here is the edited note:" style preambles).
  final String editedNote;

  /// Line-level diff hunks between [priorNote] and [editedNote]. Intended
  /// for per-hunk tap-to-accept review.
  final List<DiffHunk> hunks;

  /// Deterministic scanner findings. Intended to overlay severity-colored
  /// banners on the review UI.
  final List<ScannerFinding> findings;

  /// True if there are zero hunks — no change was produced. Usually an
  /// error condition (model refused, dictation unparseable).
  bool get isNoop => hunks.isEmpty;
}

/// Spot-weld orchestrator.
///
/// `generator` is the prompt-in / response-out Gemma callable. In
/// production, bind to `LlmService.generate`. In tests, pass a fake
/// that returns a canned edited note.
class SpotWeldService {
  /// One call: [generator] answers the whole spot-weld prompt
  /// (ClinicalPrompts.spotWeld). The shipped path.
  SpotWeldService({required Future<String> Function(String prompt) generator})
    : _edit = ((prior, dictation) => generator(
        ClinicalPrompts.spotWeld(priorNote: prior, dictation: dictation),
      ));

  /// Any other way of producing the edited note from (prior, dictation),
  /// such as the note type's turns asked as edits (spot_weld_sections.dart).
  /// The diff, the scanners and the review are the same either way.
  SpotWeldService.editor({
    required Future<String> Function(String priorNote, String dictation) edit,
  }) : _edit = edit;

  final Future<String> Function(String priorNote, String dictation) _edit;

  /// Produce an edit result from a prior note + dictation. Never throws
  /// on an empty or trivial edit; those land as a [SpotWeldEditResult]
  /// with `isNoop == true` and zero findings.
  Future<SpotWeldEditResult> applyDictationEdit({
    required String priorNote,
    required String dictation,
  }) async {
    final normalizedPrior = priorNote.trim();
    final raw = await _edit(normalizedPrior, dictation);
    final edited = _stripWrapping(raw);
    final hunks = computeDiffHunks(normalizedPrior, edited);
    final findings = scanSpotWeldEdit(
      prior: normalizedPrior,
      dictation: dictation,
      edited: edited,
    );
    return SpotWeldEditResult(
      priorNote: normalizedPrior,
      dictation: dictation,
      editedNote: edited,
      hunks: hunks,
      findings: findings,
    );
  }

  /// Strip cosmetic wrapping Gemma sometimes adds around the note:
  /// leading "Here is the edited note:" / "Edited note:" prefaces,
  /// and opening/closing ``` code fences.
  ///
  /// The prompt forbids change-list commentary, but Gemma occasionally
  /// still emits a one-line preface. Scan the first few lines; if one
  /// matches a known preface pattern, drop it. If output is wrapped in
  /// a ``` fence, peel the fence.
  String _stripWrapping(String raw) {
    var s = raw.trim();

    // Peel leading/trailing ``` fence if present.
    final fenceOpen = RegExp(r'^```[a-zA-Z]*\s*\n');
    final fenceClose = RegExp(r'\n```\s*$');
    if (fenceOpen.hasMatch(s)) {
      s = s.replaceFirst(fenceOpen, '');
    }
    if (fenceClose.hasMatch(s)) {
      s = s.replaceFirst(fenceClose, '');
    }

    // Drop a single-line preface like "Here is the edited note:" if it
    // precedes the first real content line.
    final prefaceRe = RegExp(
      r'^(?:Here(?:\s+is)?(?:\s+the)?(?:\s+(?:edited|updated|revised))?'
      r'(?:\s+note)?|Edited note|Updated note|Revised note|Output)\s*:\s*\n',
      caseSensitive: false,
    );
    if (prefaceRe.hasMatch(s)) {
      s = s.replaceFirst(prefaceRe, '');
    }

    return s.trim();
  }
}
