/// Post-generation guard against duplicated note sections.
///
/// On-device decoding occasionally emits the same section heading twice
/// (first observed 2026-07-23: `## Medications` duplicated verbatim on the
/// demo-script take; see thalamus harness/runs/ondevice_prompt_ab_20260723).
/// Prompt fixes reduce the odds but cannot guarantee absence — greedy decode
/// paths shift with any prompt, transcript, or quantization change. This
/// guard makes the failure class safe deterministically:
///
///  - A later section whose heading AND content are identical to an earlier
///    one is dropped. Provably lossless: an exact copy cannot contain
///    information the original does not.
///  - A repeated heading with DIFFERENT content is NEVER touched — deciding
///    what is redundant is clinical judgment. The conflict is reported so
///    the UI can ask the clinician to reconcile.
class SectionDedupResult {
  const SectionDedupResult({
    required this.note,
    required this.collapsed,
    required this.conflicts,
  });

  /// The note with identical duplicate sections removed (unchanged when
  /// nothing was collapsed).
  final String note;

  /// Headings whose identical later copy was removed.
  final List<String> collapsed;

  /// Headings that appear more than once with differing content — the note
  /// is left untouched for these; the clinician must reconcile.
  final List<String> conflicts;

  bool get changed => collapsed.isNotEmpty;
}

class _Block {
  _Block(this.title);

  /// Normalized heading title (null for the preamble before any heading).
  final String? title;
  final List<String> lines = [];

  /// Content below the heading line, for identity comparison.
  String get content =>
      (title == null ? lines : lines.skip(1)).join('\n').trim();
}

abstract final class SectionDedupGuard {
  static final RegExp _heading = RegExp(r'^##+\s+(.+?)\s*$');

  /// Splits [note] into heading-delimited blocks, drops later blocks that
  /// are byte-identical (modulo surrounding whitespace) to an earlier block
  /// with the same heading, and reports non-identical repeats as conflicts.
  static SectionDedupResult apply(String note) {
    final blocks = <_Block>[];
    var current = _Block(null);
    blocks.add(current);
    for (final line in note.split('\n')) {
      final m = _heading.firstMatch(line);
      if (m != null) {
        current = _Block(m.group(1));
        blocks.add(current);
      }
      current.lines.add(line);
    }

    final firstByTitle = <String, _Block>{};
    final collapsed = <String>[];
    final conflicts = <String>[];
    final kept = <_Block>[];
    for (final block in blocks) {
      final title = block.title;
      if (title == null) {
        kept.add(block);
        continue;
      }
      final first = firstByTitle[title];
      if (first == null) {
        firstByTitle[title] = block;
        kept.add(block);
      } else if (first.content == block.content) {
        collapsed.add(title);
      } else {
        if (!conflicts.contains(title)) conflicts.add(title);
        kept.add(block);
      }
    }

    if (collapsed.isEmpty) {
      return SectionDedupResult(
        note: note,
        collapsed: collapsed,
        conflicts: conflicts,
      );
    }

    // Rebuild from kept blocks, collapsing the blank-line seams the removed
    // blocks leave behind.
    final rebuilt = kept
        .map((b) => b.lines.join('\n').trim())
        .where((s) => s.isNotEmpty)
        .join('\n\n');
    return SectionDedupResult(
      note: rebuilt,
      collapsed: collapsed,
      conflicts: conflicts,
    );
  }
}
