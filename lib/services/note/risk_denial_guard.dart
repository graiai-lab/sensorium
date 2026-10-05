/// Post-generation safety check for a documented denial that was never asked.
///
/// The model writes lines such as `* Patient denies any suicidal or homicidal
/// ideation.` into notes whose conversation never raised the subject. Measured
/// 2026-10-04 by hand over 80 generated notes, 40 admission and 40 follow-up:
/// 158 and 51 denial lines respectively on the six topics where a false
/// negative changes care, and exactly ONE invention,
/// `adm_anthropic_distemist_test_2205_en`, where suicid, homicid, ideation,
/// harm and kill each occur zero times in the transcript.
///
/// That one matters more than its frequency. A wrong number looks implausible
/// and gets caught; a false denial reads as ordinary documentation, and it
/// records a risk assessment that did not happen.
///
/// It flags — it never silently edits, the same contract as
/// `NumberConsistencyGuard`. Deleting the line would change the note without
/// the clinician knowing, and the clinician signs it.
///
/// SELF-HARM ONLY, deliberately. The same hand pass flagged five other lines
/// across bleeding and urinary topics and all five were SUPPORTED: the doctor
/// names the organ in one clause and the finding in the next, so no single
/// pattern spans it ("Any problems with urination? Burning or blood?" / "No,
/// everything's normal there"). Self-harm had one flag and one real invention,
/// no false positives, because the vocabulary is distinctive and is not
/// reached by implication. Widening this guard needs that clause-spanning
/// problem solved first, or it will cry wolf and be ignored.
library;

/// A denial in a note on a high-risk topic the conversation never raised.
class RiskDenialFlag {
  const RiskDenialFlag({
    required this.topic,
    required this.section,
    required this.context,
  });

  /// The high-risk topic denied, e.g. `self-harm`.
  final String topic;

  /// The note section (## header) the line appears under.
  final String section;

  /// The note line, trimmed.
  final String context;

  factory RiskDenialFlag.fromJson(Map<String, dynamic> json) => RiskDenialFlag(
    topic: json['topic'] as String,
    section: json['section'] as String,
    context: json['context'] as String,
  );

  Map<String, dynamic> toJson() => {
    'topic': topic,
    'section': section,
    'context': context,
  };

  @override
  String toString() => 'RiskDenialFlag($topic, in "$section"): $context';
}

/// Cross-checks a note's high-risk denials against the transcript. Pure and
/// stateless, safe to call after every note generation.
abstract final class RiskDenialGuard {
  /// Words that make a note line a denial. `no` needs a trailing boundary so
  /// it does not match "nodule" or "normal".
  static final RegExp _denial = RegExp(
    r'\b(denies|denied|negative for|without|none)\b|\bno\b|\bnot\b',
    caseSensitive: false,
  );

  /// A section heading.
  static final RegExp _heading = RegExp(r'^\s*#{1,6}\s*(.+?)\s*$');

  /// What the NOTE calls self-harm.
  static final RegExp _noteSelfHarm = RegExp(
    r'suicid|homicid|ideation|self[\s-]?harm',
    caseSensitive: false,
  );

  /// Every way a TRANSCRIPT raises it, including lay phrasing. A denial is
  /// only flagged when NONE of these appears anywhere in the transcript, so a
  /// missing wording here causes a FALSE FLAG, not a miss. Err wide.
  static final RegExp _transcriptSelfHarm = RegExp(
    r'suicid|homicid|ideation|self[\s-]?harm'
    r'|hurt(ing)?\s+(your|him|her|them)sel(f|ves)'
    r'|harm(ing)?\s+(your|him|her|them)sel(f|ves)'
    r'|kill(ing)?\s+(your|him|her|them)sel(f|ves)'
    r'|end(ing)?\s+(your|his|her|their)\s+life'
    r'|take(n|ing)?\s+(your|his|her|their)\s+own\s+life'
    r'|want(ed|ing)?\s+to\s+die|better\s+off\s+dead'
    r'|thoughts\s+of\s+(death|dying|harm)'
    r'|safety\s+(plan|contract)|psychiatric\s+hold',
    caseSensitive: false,
  );

  /// Flags every high-risk denial in [note] that [transcript] never raises.
  static List<RiskDenialFlag> check({
    required String note,
    required String transcript,
  }) {
    // One check per topic over the whole transcript: a denial is about the
    // encounter, not about the line it sits next to, so proximity would be
    // the wrong test.
    if (_transcriptSelfHarm.hasMatch(transcript)) return const [];

    final flags = <RiskDenialFlag>[];
    var section = '';
    for (final raw in note.split('\n')) {
      final head = _heading.firstMatch(raw);
      if (head != null) {
        section = head.group(1)!;
        continue;
      }
      if (!_noteSelfHarm.hasMatch(raw)) continue;
      if (!_denial.hasMatch(raw)) continue;
      flags.add(
        RiskDenialFlag(
          topic: 'self-harm',
          section: section,
          context: raw.trim(),
        ),
      );
    }
    return flags;
  }
}
