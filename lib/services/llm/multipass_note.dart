/// Multipass note generation: the harness's winning shape, in the app.
///
/// One Gemma conversation per transcript. The transcript rides on the first
/// ask together with that section's instruction; every later ask is the
/// instruction alone, and the model answers from the history it already
/// holds. Headings are prepended in code, so the model writes bullets only.
///
/// Measured on the Linux LiteRT-LM server, 40 VA holdout, whole-record
/// anchored recall (`thalamus/harness/runs/linux_multipass_group.jsonl`):
/// eight turns 0.843 against the shipped single call's 0.768, and the same
/// 1387 facts as the ten-turn form it replaces. The turn order and the
/// instruction texts are the arm as measured; a change here is a new arm
/// and needs its own run.
///
/// Long transcripts: chunked at speaker turns, each chunk runs the eight
/// turns in its own conversation, and the sections are ADDED together in
/// code with no merge call (forced two-chunk split 0.863 vs 0.843,
/// `linux_multipass_group_split2.jsonl`). The shipped map-reduce's Gemma
/// merge shortened notes 35% on the same cases; summation loses nothing.
/// `sumChunks` and `renderMultipass` are line-for-line ports of
/// `thalamus/harness/split_sum.py`, held to it byte-for-byte by the
/// fixtures under `test/fixtures/multipass_split/`.
library;

import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';
import 'package:sensorium/services/llm/section_probes.dart';
import 'package:sensorium/services/llm/transcript_chunker.dart';

/// One ask: the section it produces and the probe variant that asks for it.
typedef MultipassTurn = ({String section, String variant});

/// The eight turns of `multipass_group`, in order. Interval History first
/// (the first turn dumps the whole visit whichever section it is, so it is
/// the one that can hold it), the three histories in one grouped ask,
/// Reason for Visit last and capped (generated first it ran to 855 chars
/// for three reference items).
const List<MultipassTurn> kMultipassTurns = [
  (section: 'Interval History', variant: 'h1'),
  (section: 'Histories', variant: 'g1'),
  (section: 'Medications', variant: 'm5'),
  (section: 'Review of Systems', variant: 'm8'),
  (section: 'Physical Exam', variant: 'm9'),
  (section: 'Data', variant: 'm10'),
  (section: 'Assessment and Plan', variant: 'm3'),
  (section: 'Reason for Visit', variant: 'm1c'),
];

/// The same eight turns for an admission H&P: two sections renamed
/// (History of Present Illness, Reason for Admission), everything else
/// identical, so the only variable against [kMultipassTurns] is the names.
/// Past surgical history stays inside the grouped Histories turn, where the
/// admission references also put it.
const List<MultipassTurn> kAdmissionMultipassTurns = [
  (section: 'History of Present Illness', variant: 'hp1'),
  (section: 'Histories', variant: 'g1'),
  (section: 'Medications', variant: 'm5'),
  (section: 'Review of Systems', variant: 'm8'),
  (section: 'Physical Exam', variant: 'm9'),
  (section: 'Data', variant: 'm10'),
  (section: 'Assessment and Plan', variant: 'm3'),
  (section: 'Reason for Admission', variant: 'm1c'),
];

/// The turns for [noteType]: admission H&P has its own names, every other
/// multipass note type uses [kMultipassTurns].
List<MultipassTurn> multipassTurnsFor(NoteType noteType) =>
    noteType == NoteType.admissionHp
    ? kAdmissionMultipassTurns
    : kMultipassTurns;

/// The probes of [multipassTurnsFor], resolved. Throws if one is renamed.
List<SectionProbe> multipassTurnProbesFor(NoteType noteType) => [
  for (final t in multipassTurnsFor(noteType))
    probeFor(t.section, t.variant) ??
        (throw StateError('no probe ${t.section}/${t.variant}')),
];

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

/// The eight probes, resolved from the single definition in
/// `section_probes.dart`. Throws if the arm's probes are ever renamed.
List<SectionProbe> multipassTurnProbes() => [
  for (final t in kMultipassTurns)
    probeFor(t.section, t.variant) ??
        (throw StateError('no probe ${t.section}/${t.variant}')),
];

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
String _stripHeading(String body) => body
    .split('\n')
    .where((l) => !_headingLine.hasMatch(l))
    .join('\n')
    .trim();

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

/// What one transcript produced: every chunk's own sections, the summed
/// sections, and the rendered note.
class MultipassResult {
  const MultipassResult({
    required this.chunks,
    required this.chunkSections,
    required this.sections,
    required this.note,
    required this.turns,
    required this.loops,
    required this.cancelled,
    this.error,
  });

  /// The transcript chunks as sent; one entry when it went whole.
  final List<String> chunks;

  /// Each chunk's sections, in turn order.
  final List<Map<String, String>> chunkSections;

  /// The summed sections (identical to `chunkSections.first` for one chunk).
  final Map<String, String> sections;
  final String note;
  final List<MultipassTurnRecord> turns;

  /// Sections whose turn looped and was trimmed; `chunk N Section` when the
  /// transcript was split, the bare section name otherwise, as the harness
  /// records them.
  final List<String> loops;
  final bool cancelled;

  /// `Section: reason` for the first turn that failed, `chunk N` prefixed
  /// when split. The chunk keeps the sections it had produced.
  final String? error;
}

/// Drives the eight turns over a transcript, one conversation per chunk.
class MultipassRunner {
  MultipassRunner({
    required this.open,
    List<SectionProbe>? probes,
    List<String> Function(String transcript)? split,
  }) : probes = probes ?? multipassTurnProbes(),
       split = split ?? multipassChunks;

  /// Opens a conversation on the loaded model; null when it cannot.
  final Future<LlmConversation?> Function() open;
  final List<SectionProbe> probes;
  final List<String> Function(String transcript) split;

  /// Run every turn over every chunk of [transcript].
  ///
  /// [onTurnStart] fires before each ask; [onToken] sees the tokens of that
  /// turn as they arrive (chunk index first, so a caller can stream only
  /// the single-chunk case live); [stopRequested] is polled per turn.
  ///
  /// With a [journal], every finished turn is appended to it as it lands,
  /// and turns already in it are not asked again: they are recorded as
  /// resumed, their text goes into the note, and the conversation for that
  /// chunk is seeded with them (raw text where a turn was loop-trimmed, the
  /// history the model itself would have held) before the first missing
  /// turn is asked. A chunk whose turns are all journaled opens no
  /// conversation. PLAN.md 16.5.
  Future<MultipassResult> run(
    String transcript, {
    void Function(int chunk, int chunkCount, String section)? onTurnStart,
    void Function(int chunk, String section, String token)? onToken,
    bool Function()? stopRequested,
    MultipassJournal? journal,
  }) async {
    final chunks = split(transcript);
    final chunkSections = <Map<String, String>>[];
    final turns = <MultipassTurnRecord>[];
    final loops = <String>[];
    final errors = <String>[];
    var cancelled = false;
    final many = chunks.length > 1;

    final journaled = <(int, String), JournaledTurn>{};
    if (journal != null) {
      for (final j in await journal.load()) {
        journaled[(j.chunk, j.section)] = j;
      }
    }

    for (var k = 0; k < chunks.length && !cancelled; k++) {
      final sections = <String, String>{};
      chunkSections.add(sections);
      final tag = many ? 'chunk ${k + 1} ' : '';

      // Turns already done for this chunk, in order, up to the first missing.
      final seed = <({String role, String text})>[];
      var j = 0;
      for (; j < probes.length; j++) {
        final p = probes[j];
        final done = journaled[(k, p.section)];
        if (done == null) break;
        turns.add(
          MultipassTurnRecord(
            chunk: k,
            section: p.section,
            variant: p.variant,
            instruction: p.instruction,
            output: done.text,
            rawOutput: done.raw,
            tokens: 0,
            elapsedMs: 0,
            looped: done.raw != null,
            cancelled: false,
            resumed: true,
          ),
        );
        if (done.raw != null) loops.add('$tag${p.section}');
        sections[p.section] = done.text;
        seed
          ..add((
            role: 'user',
            text: turnMessage(
              index: j,
              transcript: chunks[k],
              instruction: p.instruction,
            ),
          ))
          ..add((role: 'assistant', text: done.raw ?? done.text));
      }
      if (j == probes.length) continue;

      final conv = await open();
      if (conv == null) {
        errors.add('${tag}model not loaded');
        break;
      }
      try {
        if (seed.isNotEmpty) {
          final ok = await conv.seedHistory(seed);
          if (!ok) {
            errors.add('${tag}conversation cannot be seeded to resume');
            break;
          }
        }
        for (; j < probes.length; j++) {
          final p = probes[j];
          onTurnStart?.call(k, chunks.length, p.section);
          final r = await conv.ask(
            turnMessage(
              index: j,
              transcript: chunks[k],
              instruction: p.instruction,
            ),
            onToken: onToken == null
                ? null
                : (t) => onToken(k, p.section, t),
          );
          turns.add(
            MultipassTurnRecord(
              chunk: k,
              section: p.section,
              variant: p.variant,
              instruction: p.instruction,
              output: r.text,
              rawOutput: r.rawText,
              tokens: r.tokens,
              elapsedMs: r.elapsedMs,
              looped: r.looped,
              cancelled: r.cancelled,
              error: r.error,
            ),
          );
          if (r.looped) loops.add('$tag${p.section}');
          sections[p.section] = r.text;
          if (r.error != null) {
            errors.add('$tag${p.section}: ${r.error}');
            break;
          }
          if (r.cancelled || (stopRequested?.call() ?? false)) {
            cancelled = true;
            break;
          }
          if (journal != null) {
            await journal.append(
              chunk: k,
              section: p.section,
              text: r.text,
              raw: r.rawText,
            );
          }
        }
      } finally {
        await conv.close();
      }
    }

    final order = <String>[];
    for (final p in probes) {
      if (!order.contains(p.section)) order.add(p.section);
    }
    final summed = chunkSections.isEmpty
        ? <String, String>{}
        : sumChunks(chunkSections);
    return MultipassResult(
      chunks: chunks,
      chunkSections: chunkSections,
      sections: summed,
      note: renderMultipass(summed, order),
      turns: turns,
      loops: loops,
      cancelled: cancelled,
      error: errors.isEmpty ? null : errors.join('; '),
    );
  }
}
