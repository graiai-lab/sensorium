/// The pure half of multipass: what a turn is asked, how chunk sections
/// are added together, and how sections become a note.
///
/// Split out of multipass_note.dart on 2026-10-17, unchanged, so code that
/// cannot load Flutter (the `dart run` tools under tool/) can assemble a
/// note with the app's own functions. multipass_note.dart re-exports it.
library;

import 'package:sensorium/services/llm/transcript_chunker.dart';

/// Turns whose body carries its OWN sub-headings (`## Past Medical
/// History` and so on); the renderer must not prepend one.
const Set<String> kGroupedSections = {'Histories'};

/// What a turn answers when the visit had nothing for that section.
const String kNotMentioned = '[NOT MENTIONED]';

/// Chunk target for a multipass conversation. UNMEASURED for eight turns
/// sharing the 8192-token context: this is the single-call figure
/// (`TranscriptChunker.defaultTargetChunkChars`), and the forced-split
/// arm cut 8-14K transcripts in two without ever exercising it. The
/// multipass bench on device is where it gets a number.
const int kMultipassChunkChars = TranscriptChunker.defaultTargetChunkChars;

/// The user text of turn [index]: transcript plus instruction on the first
/// turn, instruction alone after.
String turnMessage({
  required int index,
  required String transcript,
  required String instruction,
}) => index == 0 ? '$transcript\n\n$instruction' : instruction;

/// The transcript whole, or split at speaker turns into chunks of roughly
/// [kMultipassChunkChars].
List<String> multipassChunks(String transcript) =>
    // The chunker's default IS kMultipassChunkChars; passing it is flagged
    // as redundant by the linter.
    TranscriptChunker.split(transcript);

final RegExp _headingLine = RegExp(r'^\s*#{1,6}\s');

/// Drop heading lines the model wrote itself for a non-grouped section.
/// The renderer prepends `## Section`; a chunk sometimes writes the same
/// heading again above its bullets, and concatenation would put it
/// mid-section.
String _stripHeading(String body) =>
    body.split('\n').where((l) => !_headingLine.hasMatch(l)).join('\n').trim();

/// Drops, as tokens stream, a heading line the model writes at the start
/// of a non-grouped turn.
///
/// The live view writes `## Section` itself before each turn; the asks name
/// that heading in quotes and the model often opens its answer with it
/// again (take12, 2026-10-15: 5 of 8 admission turns). [_stripHeading] does
/// this for the saved note; this does it for what is on screen while the
/// note is written, so the two agree.
class LeadingHeadingFilter {
  LeadingHeadingFilter({required this.active});

  /// False for a grouped turn, whose own sub-headings are the content.
  final bool active;

  final StringBuffer _pending = StringBuffer();
  bool _decided = false;
  bool _skipBlank = false;

  /// The text to show for [token], possibly empty while undecided.
  String add(String token) {
    if (!active) return token;
    if (_decided) {
      if (!_skipBlank) return token;
      final t = token.replaceFirst(RegExp(r'^\n+'), '');
      if (t.isNotEmpty) _skipBlank = false;
      return t;
    }
    _pending.write(token);
    final lead = _pending.toString().trimLeft();
    if (lead.isEmpty) return '';
    if (!_headingLine.hasMatch(lead) && !lead.startsWith('#')) {
      _decided = true;
      return _pending.toString();
    }
    final nl = lead.indexOf('\n');
    if (nl < 0) return '';
    _decided = true;
    if (!_headingLine.hasMatch(lead.substring(0, nl + 1))) {
      return _pending.toString();
    }
    final rest = lead.substring(nl + 1).replaceFirst(RegExp(r'^\n+'), '');
    _skipBlank = rest.isEmpty;
    return rest;
  }
}

bool _isEmpty(String body) {
  final s = _stripHeading(body);
  return s.isEmpty || s == kNotMentioned;
}

/// A grouped body as (heading, text) pairs in order; text before the first
/// heading gets heading ''.
List<(String, String)> _subblocks(String body) {
  final out = <(String, String)>[];
  var head = '';
  var buf = <String>[];
  for (final line in body.split('\n')) {
    if (_headingLine.hasMatch(line)) {
      if (buf.isNotEmpty || head.isNotEmpty) {
        out.add((head, buf.join('\n').trim()));
      }
      head = line.trim();
      buf = [];
    } else {
      buf.add(line);
    }
  }
  if (buf.isNotEmpty || head.isNotEmpty) out.add((head, buf.join('\n').trim()));
  return out;
}

/// One section's bodies from each chunk, in chunk order, added together.
///
/// A chunk that had nothing answers [kNotMentioned]; that body is dropped
/// when any other chunk has content and kept once otherwise. A grouped
/// body is merged by sub-heading so each history appears once.
String sumSection(List<String> bodies, {bool grouped = false}) {
  if (!grouped) {
    final keep = [
      for (final b in bodies)
        if (!_isEmpty(b)) _stripHeading(b),
    ];
    if (keep.isNotEmpty) return keep.join('\n');
    return bodies.isEmpty ? '' : _stripHeading(bodies.first);
  }
  final order = <String>[];
  final texts = <String, List<String>>{};
  for (final b in bodies) {
    for (final (head, text) in _subblocks(b)) {
      if (!texts.containsKey(head)) {
        order.add(head);
        texts[head] = [];
      }
      texts[head]!.add(text);
    }
  }
  final parts = <String>[];
  for (final head in order) {
    final merged = sumSection(texts[head]!);
    parts.add(head.isEmpty ? merged : '$head\n$merged'.trim());
  }
  return parts.where((p) => p.isNotEmpty).join('\n\n');
}

/// The sections of every chunk added together, in first-seen order.
///
/// A single chunk goes through [sumSection] too: that is where a heading
/// the model wrote itself is stripped, and the renderer prepends its own.
/// Both twins used to pass one chunk through untouched, so every note the
/// app produced carried each heading twice (38 of 40 rows in the
/// 2026-09-21 phone run and the Linux baseline; measured 2026-09-22).
Map<String, String> sumChunks(
  List<Map<String, String>> chunks, {
  Set<String> grouped = kGroupedSections,
}) {
  final order = <String>[];
  for (final c in chunks) {
    for (final s in c.keys) {
      if (!order.contains(s)) order.add(s);
    }
  }
  return {
    for (final s in order)
      s: sumSection(
        [
          for (final c in chunks)
            if (c.containsKey(s)) c[s]!,
        ],
        grouped: grouped.contains(s),
      ),
  };
}

/// The note: headings prepended in turn order, grouped sections bare.
String renderMultipass(
  Map<String, String> sections,
  List<String> order, {
  Set<String> grouped = kGroupedSections,
}) => [
  for (final s in order)
    if ((sections[s] ?? '').isNotEmpty)
      if (grouped.contains(s))
        sections[s]!.trim()
      else
        '## $s\n${sections[s]!.trim()}',
].join('\n\n');
