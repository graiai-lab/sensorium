// Post-processes MedASR output into clean, readable text.
//
// MedASR outputs structured tokens for punctuation ({comma}, {period},
// {colon}, {newline}, {hyphen}), section headers in square brackets
// ([CHIEF COMPLAINT]), filler words (uh, um), and unintelligible
// markers. This class converts all of these into clean text.
class MedasrPostProcessor {
  const MedasrPostProcessor();

  // Pre-compiled regexes for performance (called per segment).
  // The newline token has three observed variants from MedASR output:
  // {newline}, {new_line}, and {new line} (with a space). Handle all.
  static final _punctuationTokens = {
    RegExp(r'\s*\{colon\}\s*'): ': ',
    RegExp(r'\s*\{comma\}\s*'): ', ',
    RegExp(r'\s*\{period\}\s*'): '. ',
    RegExp(r'\s*\{hyphen\}\s*'): '-',
    RegExp(r'\s*\{new[ _]?line\}\s*'): '\n',
  };
  // MedASR was trained on punctuated clinical text and auto-terminates
  // utterances with a period. Dictation requires clinician verbal control
  // over punctuation, so we strip trailing auto-periods; only {period}
  // tokens (spoken as "period") produce actual sentence-end periods.
  // Applies only to a trailing period — mid-string decimals ("5.5 mg")
  // and abbreviations ("Dr. Smith") are preserved.
  //
  // Handles two cases, preserving any trailing {period} token:
  //   "text."            → "text"            (auto-period only)
  //   "text. {period}"   → "text{period}"    (keep user's token)
  static final _trailingAutoPeriod = RegExp(r'\.\s*(\{period\})?\s*$');
  // Catches any unknown braced token. Includes spaces inside braces so
  // tokens like {new word} (which MedASR sometimes emits) are cleaned
  // rather than leaking into the note.
  static final _remainingTokens = RegExp(r'\{[a-z_ ]+\}');
  static final _fillers = RegExp(r'\buh\b|\bum\b');
  static final _unintelligible = RegExp(
    r'\b(echo intelligible|unintelligible|inaudible)\b',
    caseSensitive: false,
  );
  static final _multipleSpaces = RegExp('[ \t]{2,}');
  static final _spaceAfterNewline = RegExp(r'\n ');
  static final _capitalizeAfterSentenceEnd = RegExp(r'([.!?]\s+)([a-z])');

  /// Process a raw MedASR segment into clean text.
  ///
  /// [previousText] is the accumulated note text so far, used to
  /// decide whether to capitalize the first letter of this segment.
  String process(String raw, {String previousText = ''}) {
    if (raw.isEmpty) return raw;

    // Strip MedASR's auto-appended trailing period BEFORE token
    // replacement. The capture group preserves a trailing {period} token
    // if the clinician actually said "period" — the token is then
    // processed normally in step 1 below.
    var result = raw.replaceFirstMapped(
      _trailingAutoPeriod,
      (m) => m.group(1) ?? '',
    );

    // 1. Replace punctuation tokens
    for (final entry in _punctuationTokens.entries) {
      result = result.replaceAll(entry.key, entry.value);
    }

    // 2. Strip square brackets (split across VAD segments)
    result = result.replaceAll('[', '').replaceAll(']', '');

    // 3. Remove remaining curly-brace tokens
    result = result.replaceAll(_remainingTokens, '');

    // 4. Remove filler words
    result = result.replaceAll(_fillers, '');

    // 5. Remove unintelligible markers
    result = result.replaceAll(_unintelligible, '');

    // 6. Clean up whitespace (preserve newlines)
    result = result
        .replaceAll(_multipleSpaces, ' ')
        .replaceAll(_spaceAfterNewline, '\n')
        .trim();

    // 7. Capitalize after sentence-ending punctuation within segment
    result = result.replaceAllMapped(
      _capitalizeAfterSentenceEnd,
      (m) => '${m[1]}${m[2]!.toUpperCase()}',
    );

    // 8. Capitalize first letter if at note start or after sentence end
    if (result.isNotEmpty) {
      final shouldCapitalize =
          previousText.isEmpty ||
          previousText.endsWith('. ') ||
          previousText.endsWith('.\n') ||
          previousText.endsWith('? ') ||
          previousText.endsWith('?\n') ||
          previousText.endsWith('! ') ||
          previousText.endsWith('!\n') ||
          previousText.endsWith('\n') ||
          previousText.endsWith('.') ||
          previousText.endsWith('?') ||
          previousText.endsWith('!');
      if (shouldCapitalize) {
        result = result[0].toUpperCase() + result.substring(1);
      }
    }

    return result;
  }
}
