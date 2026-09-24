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

/// The two things a number in a note can be flagged for.
enum NumberFlagKind {
  /// A digit-duplication lengthening of a value that IS in the transcript
  /// (the GPU corruption signature); `suggested` carries the source value.
  corruption,

  /// A number the transcript never states, in digits or in words. Measured
  /// 2026-09-08 on the eight-turn arm: 0 of 40 VA notes, 0 of 57 PriMock57
  /// notes and 6 of 120 ACI-Bench notes carried one (a blood pressure the
  /// doctor only called "a little high" written as 180/80, "spring of
  /// twenty twenty" written as 2022, "two ten" as 200). No prompt change
  /// cut it; the clinician is shown it instead. `suggested` is empty.
  untraceable,
}

/// A suspected numeric corruption in a generated note.
class NumberFlag {
  const NumberFlag({
    required this.noteValue,
    required this.suggested,
    required this.section,
    required this.context,
    this.kind = NumberFlagKind.corruption,
  });

  /// What the flag is: a digit-duplication corruption of a grounded value,
  /// or a number the transcript never states at all.
  final NumberFlagKind kind;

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
    kind: NumberFlagKind.values.firstWhere(
      (k) => k.name == (json['kind'] as String? ?? 'corruption'),
      orElse: () => NumberFlagKind.corruption,
    ),
  );

  Map<String, dynamic> toJson() => {
    'noteValue': noteValue,
    'suggested': suggested,
    'section': section,
    'context': context,
    'kind': kind.name,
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
    'zero': 0,
    'one': 1,
    'two': 2,
    'three': 3,
    'four': 4,
    'five': 5,
    'six': 6,
    'seven': 7,
    'eight': 8,
    'nine': 9,
    'ten': 10,
    'eleven': 11,
    'twelve': 12,
    'thirteen': 13,
    'fourteen': 14,
    'fifteen': 15,
    'sixteen': 16,
    'seventeen': 17,
    'eighteen': 18,
    'nineteen': 19,
  };
  static const Map<String, int> _tens = {
    'twenty': 20,
    'thirty': 30,
    'forty': 40,
    'fifty': 50,
    'sixty': 60,
    'seventy': 70,
    'eighty': 80,
    'ninety': 90,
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
        final source =
            _dupSource(dn, groundedDigits) ??
            _dupSource(dn, noteDigits.where((d) => d != dn));
        if (source != null) {
          flags.add(
            NumberFlag(
              noteValue: raw,
              suggested: source,
              section: currentSection,
              context: _snippet(line, m.start, raw),
            ),
          );
        }
      }
    }
    return flags;
  }

  /// Numbers in [note] that [transcript] never states, in digits or words.
  ///
  /// Ported from thalamus `harness/digit_traceability.py`, the screen that
  /// produced the 0/40, 0/57 and 6/120 figures, including every spoken form
  /// it had to learn from ACI-Bench's ASR-style dialogues: "ninety eight .
  /// one", "fifteen hundred", "a hundred and eighty", "seven and a half",
  /// "nine one one", "twenty twenty", "the one twenties", "a mile and a
  /// half", "point five". Names glued to numbers (COVID-19, B12), clock
  /// times, list numbering and redaction marks are not measurements.
  static List<NumberFlag> untraceable(String transcript, String note) {
    final t = transcript.toLowerCase();
    final grounded = _groundedDigitStrings(transcript)..addAll(_spokenForms(t));
    final flags = <NumberFlag>[];
    var currentSection = 'Note';
    for (final line in note.split('\n')) {
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('#')) {
        currentSection = trimmed.replaceAll('#', '').trim();
        continue;
      }
      final body = line
          .replaceAll(_redaction, ' ')
          .replaceAll(_listMarker, ' ')
          .replaceAll(_nameNumber, ' ')
          .replaceAll(_clock, ' ');
      for (final m in _number.allMatches(body)) {
        final raw = m[0]!;
        if (_traceable(raw, t, grounded)) continue;
        flags.add(
          NumberFlag(
            noteValue: raw,
            suggested: '',
            section: currentSection,
            context: _snippet(line, line.indexOf(raw), raw),
            kind: NumberFlagKind.untraceable,
          ),
        );
      }
    }
    return flags;
  }

  static final RegExp _redaction = RegExp('@+');
  static final RegExp _listMarker = RegExp(r'^\s*\d+[.)]\s', multiLine: true);
  // COVID-19, H1N1, B12, T2DM: a number glued to a name.
  static final RegExp _nameNumber = RegExp(r'\b[A-Za-z]+(?:-?\d+[A-Za-z]*)+\b');
  // 4:00 PM, 10:30.
  static final RegExp _clock = RegExp(r'\b\d{1,2}:\d{2}\b');

  static bool _traceable(String raw, String t, Set<String> grounded) {
    final bare = raw.replaceAll(',', '');
    if (t.contains(bare) || grounded.contains(bare)) return true;
    final dot = bare.indexOf('.');
    if (dot >= 0) {
      final whole = bare.substring(0, dot);
      final frac = bare.substring(dot + 1);
      // 4.0 said as "4" or "four"; 7.0 as "seven".
      if (frac.replaceAll('0', '').isEmpty) {
        if (t.contains(whole) || grounded.contains(whole)) return true;
      }
      // 2.5 said as "2 1/2", "two and a half", "a <unit> and a half".
      if (frac == '5') {
        final half = RegExp('(?<!\\d)${RegExp.escape(whole)}\\s*1/2');
        if (half.hasMatch(t)) {
          return true;
        }
        if (grounded.contains('$whole.5')) return true;
        if (whole == '1' && RegExp(r'\ba \w+ and a half\b').hasMatch(t)) {
          return true;
        }
      }
      return grounded.contains(bare);
    }
    final n = int.tryParse(bare);
    if (n == null) return false;
    // A year said two digits at a time: "'93", "back in 93".
    if (bare.length == 4 && (bare.startsWith('19') || bare.startsWith('20'))) {
      final two = bare.substring(2);
      if (RegExp("'$two\\b").hasMatch(t) ||
          RegExp(r'(?<!\d)' + two + r'(?!\d)').hasMatch(t)) {
        return true;
      }
    }
    return false;
  }

  /// Every number the transcript states in words, as digit strings:
  /// integers, decimals ("six point eight", "ninety eight . one",
  /// "point five"), halves ("seven and a half"), digit-by-digit runs
  /// ("nine one one"), decades ("the seventies", "the one twenties") and
  /// years ("twenty twenty two", "nineteen ninety eight").
  static Set<String> _spokenForms(String t) {
    final out = <String>{};
    final words = t
        .replaceAll(RegExp('[^a-z0-9. ]'), ' ')
        .replaceAll('.', ' . ')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    int? unit(String w) => _units[w];
    int? tens(String w) => _tens[w];
    // "a hundred", "a thousand" -> treat "a" as one before those words.
    for (var i = 0; i < words.length; i++) {
      if (words[i] == 'a' &&
          i + 1 < words.length &&
          (words[i + 1] == 'hundred' || words[i + 1] == 'thousand')) {
        words[i] = 'one';
      }
    }
    final spoken = _spokenNumbers(words.join(' '));
    for (final v in spoken) {
      out.add('$v');
    }
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      // decades as plurals: seventies -> 70, "one twenties" -> 120
      if (w.endsWith('ies')) {
        final base = '${w.substring(0, w.length - 3)}y';
        final d = tens(base);
        if (d != null) {
          out.add('$d');
          final prev = i > 0 ? unit(words[i - 1]) : null;
          if (prev != null && prev > 0) out.add('${prev * 100 + d}');
        }
      }
      // decimals: "<int words> point <digit words>" and ASR ". <digit>"
      if ((w == 'point' || w == '.') && i + 1 < words.length) {
        final frac = <String>[];
        var j = i + 1;
        while (j < words.length &&
            (unit(words[j]) != null && unit(words[j])! < 10 ||
                RegExp(r'^\d$').hasMatch(words[j]))) {
          final u = unit(words[j]);
          frac.add(u != null ? '$u' : words[j]);
          j++;
        }
        if (frac.isNotEmpty) {
          final f = frac.join();
          out.add('0.$f');
          // whole part: the longest spoken number ending right before i
          for (var k = i - 1; k >= 0 && k >= i - 4; k--) {
            final head = _spokenNumbers(words.sublist(k, i).join(' '));
            if (head.length == 1) out.add('${head.first}.$f');
            final d = int.tryParse(words[k]);
            if (d != null && k == i - 1) out.add('$d.$f');
          }
        }
      }
      // halves: "<number words> and a half" -> N.5
      if (w == 'half' &&
          i >= 3 &&
          words[i - 1] == 'a' &&
          words[i - 2] == 'and') {
        for (var k = i - 3; k >= 0 && k >= i - 6; k--) {
          final head = _spokenNumbers(words.sublist(k, i - 2).join(' '));
          if (head.length == 1) out.add('${head.first}.5');
        }
        final d = int.tryParse(words[i - 3]);
        if (d != null) out.add('$d.5');
      }
    }
    // digit-by-digit runs: "nine one one" -> 911; years "twenty twenty two"
    for (var i = 0; i < words.length; i++) {
      final digits = <int>[];
      var j = i;
      while (j < words.length &&
          unit(words[j]) != null &&
          unit(words[j])! < 10) {
        digits.add(unit(words[j])!);
        j++;
      }
      if (digits.length >= 3) out.add(digits.join());
      // "hi lo" pairs: "two ten" 210, "one forty two" 142, "one twenty
      // five" 125 (how blood pressures and lab values are said), and
      // years "twenty twenty two", "nineteen ninety eight".
      final hi = tens(words[i]) ?? unit(words[i]);
      if (hi != null &&
          ((hi >= 1 && hi <= 9) || hi == 19 || hi == 20) &&
          i + 1 < words.length) {
        final t1 = tens(words[i + 1]);
        final u1 = unit(words[i + 1]);
        if (t1 != null) {
          var lo = t1;
          if (i + 2 < words.length &&
              unit(words[i + 2]) != null &&
              unit(words[i + 2])! < 10) {
            lo += unit(words[i + 2])!;
          }
          out.add('${hi * 100 + lo}');
          if (t1 == 20 && hi == 20) out.add('2020');
        } else if (u1 != null && words[i + 1] != 'zero') {
          // "two ten" 210, "one nineteen" 119, "twenty oh two" handled below
          out.add('${hi * 100 + u1}');
        }
        if (words[i + 1] == 'oh' &&
            i + 2 < words.length &&
            unit(words[i + 2]) != null) {
          out.add('${hi * 100 + unit(words[i + 2])!}');
        }
      }
    }
    return out;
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
