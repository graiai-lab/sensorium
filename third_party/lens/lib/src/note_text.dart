import 'package:lens/src/bio_decoder.dart';

/// A note with the markdown removed that the MDM model's training text never
/// had, and the way back to the note as written.
///
/// The training text went through `annotate/clean_notes.py` `clean_markdown`,
/// which deletes every `**`, then every `### `, then every `## ` (three
/// `str.replace` calls, in that order). Gemma writes both, so a note sent as
/// written is out of distribution: on 600 test notes the shipped model scored
/// strict F1 0.629 with the markdown and 0.656 without
/// (lens/training/results/markdown_mismatch_2026-10-18). Strip exactly what
/// training stripped, run the model on [text], and map its spans back with
/// [toOriginal] so they land on the note the clinician sees.
class StrippedNote {
  StrippedNote._(this.original, this.text, this._origin);

  /// The note as written.
  final String original;

  /// The note as the model was trained to read it.
  final String text;

  /// For each code unit of [text], its index in [original].
  final List<int> _origin;

  /// The span [start, end) of [text] as a span of [original]. Markdown
  /// inside the span is kept (the clinician's text between the two ends);
  /// markdown just outside either end is not.
  ({int start, int end}) toOriginal(int start, int end) {
    if (start < 0 || end > text.length || start >= end) {
      throw RangeError('span [$start, $end) outside 0..${text.length}');
    }
    return (start: _origin[start], end: _origin[end - 1] + 1);
  }

  /// [entity], found in [text], placed on [original].
  ///
  /// The decoder's offsets can include the whitespace before a word (a BPE
  /// token's offset starts at its leading space) while its text is trimmed.
  /// The offsets keep that convention; the text is the trimmed span mapped
  /// back, so markdown between the space and the word stays out of it.
  AnnotatedEntity entityToOriginal(AnnotatedEntity entity) {
    // the decoder clamps a span's text, not its endChar, to the note
    final end = entity.endChar.clamp(0, text.length);
    final span = toOriginal(entity.startChar, end);
    // the decoder's own trim, so the two agree on what is whitespace
    final raw = text.substring(entity.startChar, end);
    final s = entity.startChar + raw.length - raw.trimLeft().length;
    final e = end - (raw.length - raw.trimRight().length);
    final trimmed = s < e ? toOriginal(s, e) : null;
    return AnnotatedEntity(
      text: trimmed == null
          ? ''
          : original.substring(trimmed.start, trimmed.end),
      type: entity.type,
      subtype: entity.subtype,
      startChar: span.start,
      endChar: span.end,
    );
  }
}

/// The deletions of `clean_markdown`, in its order.
const List<String> trainingMarkdown = ['**', '### ', '## '];

/// [note] with [trainingMarkdown] removed exactly as `str.replace` removes
/// it: each pattern in turn, left to right, non-overlapping, on the result
/// of the one before.
StrippedNote stripMarkdown(String note) {
  var text = note;
  var origin = List<int>.generate(note.length, (i) => i);
  for (final pattern in trainingMarkdown) {
    final out = StringBuffer();
    final kept = <int>[];
    var i = 0;
    while (i < text.length) {
      if (text.startsWith(pattern, i)) {
        i += pattern.length;
        continue;
      }
      out.writeCharCode(text.codeUnitAt(i));
      kept.add(origin[i]);
      i++;
    }
    text = out.toString();
    origin = kept;
  }
  return StrippedNote._(note, text, origin);
}
