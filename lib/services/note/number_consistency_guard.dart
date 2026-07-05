/// Post-generation safety check for numeric corruption in clinical notes.
///
/// The on-device GPU LLM backend can silently corrupt numbers via digit
/// duplication (e.g. `152/94` -> `1520/94`, `600` -> `60000`, `30 days` ->
/// `300`), producing clinically dangerous x10/x100 magnitude errors. Even on
/// the CPU backend (the default), this guard is a model-independent safety net.
///
/// It flags — it never silently edits. Corrupted values are surfaced with the
/// grounded value they most likely corrupt, for clinician review.
///
/// Detection principle (validated against every corruption observed on-device):
/// a note number that is NOT grounded in the transcript but is a digit-
/// duplication *lengthening* of a value that IS grounded (in the transcript, or
/// stated cleanly elsewhere in the note) is a suspected corruption. Because the
/// corruption always lengthens the true number by duplicating existing digits,
/// the true value is always recoverable, and legitimate numbers (which are
/// grounded) are not flagged.
library;

/// A suspected numeric corruption in a generated note.
class NumberFlag {
  const NumberFlag({
    required this.noteValue,
    required this.suggested,
    required this.section,
    required this.context,
  });

  /// The number as written in the note, e.g. `1520`.
  final String noteValue;

  /// The grounded value it most likely corrupts, e.g. `152`.
  final String suggested;

  /// The note section (## header) the flagged number appears under.
  final String section;

  /// A short snippet of the note line containing the flagged number.
  final String context;

  factory NumberFlag.fromJson(Map<String, dynamic> json) => NumberFlag(
    noteValue: json['noteValue'] as String,
    suggested: json['suggested'] as String,
    section: json['section'] as String,
    context: json['context'] as String,
  );

  Map<String, dynamic> toJson() => {
    'noteValue': noteValue,
    'suggested': suggested,
    'section': section,
    'context': context,
  };

  @override
  String toString() =>
      'NumberFlag($noteValue -> likely $suggested, in "$section")';
}

/// Cross-checks generated-note numbers against the transcript to catch
/// digit-duplication corruption. Pure, stateless — safe to call after every
/// note generation.
abstract final class NumberConsistencyGuard {
  static final RegExp _number = RegExp(r'\d+(?:\.\d+)?');

  static const Map<String, int> _units = {
    'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5,
    'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11,
    'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15,
    'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19,
  };
  static const Map<String, int> _tens = {
    'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
    'seventy': 70, 'eighty': 80, 'ninety': 90,
  };

  /// Returns suspected number corruptions in [note] relative to [transcript].
  /// Empty list means nothing suspicious was found.
  static List<NumberFlag> check(String transcript, String note) {
    final groundedDigits = _groundedDigitStrings(transcript);
    final groundedValues = groundedDigits
        .map(num.tryParse)
        .whereType<num>()
        .toSet();

    final lines = note.split('\n');
    // Every distinct digit-string present in the note (potential clean source
    // of a duplication, e.g. a med-list dose restated wrongly in the Plan).
    final noteDigits = <String>{};
    for (final l in lines) {
      for (final m in _number.allMatches(l)) {
        noteDigits.add(_digits(m[0]!));
      }
    }

    final flags = <NumberFlag>[];
    var currentSection = 'Note';
    for (final line in lines) {
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('#')) {
        currentSection = trimmed.replaceAll('#', '').trim();
        continue;
      }
      for (final m in _number.allMatches(line)) {
        final raw = m[0]!;
        final dn = _digits(raw);
        final value = num.tryParse(raw);
        // Grounded: the exact value was actually said in the transcript.
        if (groundedDigits.contains(dn) ||
            (value != null && groundedValues.contains(value))) {
          continue;
        }
        // Ungrounded: is it a digit-duplication lengthening of a grounded
        // value (transcript) or a clean value stated elsewhere in the note?
        final source = _dupSource(dn, groundedDigits) ??
            _dupSource(dn, noteDigits.where((d) => d != dn));
        if (source != null) {
          flags.add(NumberFlag(
            noteValue: raw,
            suggested: source,
            section: currentSection,
            context: _snippet(line, m.start, raw),
          ));
        }
      }
    }
    return flags;
  }

  /// All numbers stated in the transcript, as canonical digit strings —
  /// covers digit forms and spoken word-numbers (e.g. "ten", "twenty five",
  /// "one hundred fifty two").
  static Set<String> _groundedDigitStrings(String transcript) {
    final out = <String>{};
    for (final m in _number.allMatches(transcript)) {
      out.add(_digits(m[0]!));
    }
    for (final v in _spokenNumbers(transcript)) {
      out.add(v.toString());
    }
    return out;
  }

  /// Parse runs of number-words in [text] into integer values.
  static List<int> _spokenNumbers(String text) {
    final tokens = text
        .toLowerCase()
        .replaceAll(RegExp('[^a-z ]'), ' ')
        .split(RegExp(r'\s+'));
    final out = <int>[];
    var result = 0;
    var current = 0;
    var saw = false;
    void flush() {
      if (saw) out.add(result + current);
      result = 0;
      current = 0;
      saw = false;
    }

    for (final t in tokens) {
      if (_units.containsKey(t)) {
        current += _units[t]!;
        saw = true;
      } else if (_tens.containsKey(t)) {
        current += _tens[t]!;
        saw = true;
      } else if (t == 'hundred') {
        current = (current == 0 ? 1 : current) * 100;
        saw = true;
      } else if (t == 'thousand') {
        result += (current == 0 ? 1 : current) * 1000;
        current = 0;
        saw = true;
      } else if (t == 'and' && saw) {
        // "one hundred and fifty" — keep accumulating.
      } else {
        flush();
      }
    }
    flush();
    return out;
  }

  /// If [dn] (digits of a note number) is a duplication-lengthening of some
  /// value in [candidates], returns that source's digit string; else null.
  static String? _dupSource(String dn, Iterable<String> candidates) {
    for (final dm in candidates) {
      if (_isDupVariant(dn, dm)) return dm;
    }
    return null;
  }

  /// True when [dn] is [dm] lengthened by duplicating existing digits (or
  /// appending zeros — the x10/x100 case). Covers every corruption seen:
  /// whole-number dup (10->1010), last-digit dup (142->1422), first-digit
  /// (20->202), and trailing zeros (30->300, 600->60000, 152->1520).
  static bool _isDupVariant(String dn, String dm) {
    if (dm.isEmpty || dn.length <= dm.length) return false;
    if (!dn.startsWith(dm)) return false;
    final extra = dn.substring(dm.length);
    if (extra.length > 3) return false;
    final dmChars = dm.split('').toSet();
    for (final ch in extra.split('')) {
      if (ch != '0' && !dmChars.contains(ch)) return false;
    }
    return true;
  }

  static String _digits(String token) => token.replaceAll('.', '');

  static String _snippet(String line, int at, String raw) {
    const pad = 30;
    final start = (at - pad).clamp(0, line.length);
    final end = (at + raw.length + pad).clamp(0, line.length);
    final s = line.substring(start, end).trim();
    return s.length > 80 ? s.substring(0, 80) : s;
  }
}
