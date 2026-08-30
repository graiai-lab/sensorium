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

  /// If the FULL PROMPT is at or below this size, route to single-pass rather
  /// than map-reduce.
  ///
  /// Measured on device, 40 VA encounters, `d4b` prompt, int4 Gemma 4 E4B,
  /// 8192 context (`thalamus/reports/truncation_vs_length.tsv`): every note
  /// built from a prompt of 25,459 chars or more had a broken Assessment and
  /// Plan (6/6), two of them producing almost no note at all. The lowest
  /// observed break was 24,700. 24,000 leaves ~700 chars of margin.
  ///
  /// ⚠️ This is measured on the PROMPT, not the transcript. The earlier
  /// 17,000-char transcript threshold missed every one of those seven,
  /// because the prompt boilerplate is 11,735 chars and shares the same
  /// context window. `usedMapReduce` was false in all 40 runs.
  static const int singlePassThresholdChars = 24000;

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

  /// True when [prompt] — the FULL built prompt, not the bare transcript —
  /// is long enough to require map-reduce. See [singlePassThresholdChars].
  static bool needsMapReduce(String prompt) =>
      prompt.length > singlePassThresholdChars;
}
