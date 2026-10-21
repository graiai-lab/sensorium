// Converts a note between its stored form, markdown, and the rich-text
// editor's document (a Quill Delta), and back.
//
// Markdown stays the stored form: billing NER, spot-weld, the guards and
// export all read it. The editor only changes how the note looks, so the
// conversion must give back every note byte for byte
// (test/widgets/note_markdown_roundtrip_test.dart, 360 generated notes).
// markdown_quill was tried first and failed all 360: it rewrites `*`
// bullets as `-` and escapes every full stop (`\.`).
//
// The shapes handled are the ones generated notes use (census of the 360,
// 2026-10-21): `#`-headings, `* ` bullets indented in steps of four
// spaces, plain lines, blank lines, and inline `**bold**` and `*italic*`.
// Any other line is kept as plain text, characters unchanged, so nothing
// outside that list can be lost, only shown unstyled.
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill/quill_delta.dart';

final _heading = RegExp(r'^(#{1,6}) (.*)$');
final _bullet = RegExp(r'^((?: {4})*)\* (.*)$');
// Bold first, then italic; a marker run that does not close stays text.
final _inline = RegExp(
  r'\*\*([^*\n]+?)\*\*|(?<![*\w])\*([^*\s][^*\n]*?)\*(?![*\w])',
);

const _maxIndent = 5;

/// The editor document for [markdown].
Delta markdownToDelta(String markdown) {
  final delta = Delta();
  for (final line in markdown.split('\n')) {
    final h = _heading.firstMatch(line);
    final b = h == null ? _bullet.firstMatch(line) : null;
    final indent = b == null ? 0 : b.group(1)!.length ~/ 4;
    if (h != null && h.group(2)!.isNotEmpty) {
      _insertInline(delta, h.group(2)!);
      delta.insert('\n', {'header': h.group(1)!.length});
    } else if (b != null && b.group(2)!.isNotEmpty && indent <= _maxIndent) {
      _insertInline(delta, b.group(2)!);
      delta.insert('\n', {
        'list': 'bullet',
        if (indent > 0) 'indent': indent,
      });
    } else {
      // Plain text, or a line whose markers this file does not model:
      // kept character for character.
      _insertInline(delta, line);
      delta.insert('\n');
    }
  }
  return delta;
}

void _insertInline(Delta delta, String text) {
  var at = 0;
  for (final m in _inline.allMatches(text)) {
    if (m.start > at) delta.insert(text.substring(at, m.start));
    final bold = m.group(1);
    final italic = m.group(2);
    if (bold != null) {
      delta.insert(bold, {'bold': true});
    } else if (italic != null) {
      delta.insert(italic, {'italic': true});
    }
    at = m.end;
  }
  if (at < text.length) delta.insert(text.substring(at));
}

/// The markdown for an editor [document].
String documentToMarkdown(Document document) =>
    deltaToMarkdown(document.toDelta());

/// The markdown for a [delta] built by [markdownToDelta] or by editing it.
String deltaToMarkdown(Delta delta) {
  final lines = <String>[];
  final buf = StringBuffer();
  for (final op in delta.toList()) {
    final data = op.data;
    if (data is! String) continue; // embeds never enter a note
    final attrs = op.attributes ?? const <String, dynamic>{};
    final parts = data.split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isNotEmpty) buf.write(_wrap(parts[i], attrs));
      if (i < parts.length - 1) {
        // A newline: its attributes are the line's block format.
        lines.add(_block(buf.toString(), attrs));
        buf.clear();
      }
    }
  }
  if (buf.isNotEmpty) lines.add(buf.toString());
  return lines.join('\n');
}

String _wrap(String text, Map<String, dynamic> attrs) {
  if (attrs['bold'] == true) return '**$text**';
  if (attrs['italic'] == true) return '*$text*';
  return text;
}

String _block(String text, Map<String, dynamic> attrs) {
  final header = attrs['header'];
  if (header is int) return '${'#' * header} $text';
  if (attrs['list'] == 'bullet') {
    final indent = attrs['indent'] is int ? attrs['indent'] as int : 0;
    return '${' ' * (4 * indent)}* $text';
  }
  return text;
}
