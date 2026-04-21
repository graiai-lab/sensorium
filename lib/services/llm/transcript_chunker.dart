/// Splits a transcript into N chunks of roughly `targetChunkChars` each for
/// map-reduce note generation. Each chunk ends at a speaker-turn boundary
/// (blank line in VA transcripts). Short transcripts pass through unchanged.
///
/// Matches the behavior of the Python `split_transcript_n_ways` in
/// `thalamus/prompt_iteration/map_reduce_variants.py` which was validated
/// end-to-end on 22KB to 70KB transcripts.
library;

class TranscriptChunker {
  /// Default target chunk size. 15KB ≈ 5000 tokens; with ~500 token chunk
  /// prompt overhead leaves ~2500 tokens of decode budget under 8192 cap.
  static const int defaultTargetChunkChars = 15000;

  /// If a transcript is at or below this size, route to single-pass rather
  /// than map-reduce. Matches thalamus testing: single-pass `compact_v6` on
  /// 21KB+ transcripts risks decode-budget truncation.
  static const int singlePassThresholdChars = 17000;

  /// Split [text] into chunks of roughly [targetChunkChars] each, at speaker-
  /// turn boundaries (preferring blank lines, then single newlines).
  ///
  /// Returns `[text]` unchanged if [text] fits in one chunk. Returns `[]` for
  /// empty/whitespace-only input.
  static List<String> split(
    String text, {
    int targetChunkChars = defaultTargetChunkChars,
  }) {
    if (text.trim().isEmpty) return [];
    if (text.length <= targetChunkChars) return [text];

    final n = ((text.length + targetChunkChars - 1) ~/ targetChunkChars).clamp(
      2,
      1 << 20,
    );
    final idealSize = text.length ~/ n;

    final chunks = <String>[];
    var start = 0;

    for (var i = 0; i < n - 1; i++) {
      final ideal = start + idealSize;
      var split = text.indexOf('\n\n', ideal);
      if (split == -1) split = text.indexOf('\n', ideal);
      if (split == -1 || split <= start) split = ideal;

      chunks.add(text.substring(start, split).trimRight());
      start = split;
      while (start < text.length &&
          (text[start] == '\n' || text[start] == ' ' || text[start] == '\t')) {
        start++;
      }
    }
    chunks.add(text.substring(start).trim());

    return chunks.where((c) => c.trim().isNotEmpty).toList();
  }

  /// True when the transcript is long enough to require map-reduce.
  static bool needsMapReduce(String transcript) =>
      transcript.length > singlePassThresholdChars;
}
