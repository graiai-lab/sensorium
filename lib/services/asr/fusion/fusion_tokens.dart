/// Closed token sets for structural (negation/numeric) fusion, ported verbatim
/// from `ossicles/fusion/scripts/mine_actual_error_patterns.py`.
///
/// Laterality is intentionally absent: it is symmetric and needs a third voting
/// model (nemotron) that the model-set decision dropped, so it stays disabled.
library;

/// Negation tokens (27). A surgical insert fires when a secondary supplies one
/// of these in an anchored insert chunk that Parakeet lacks.
const Set<String> negationTokens = {
  'no',
  'not',
  'none',
  'never',
  'neither',
  'nor',
  'nothing',
  'nobody',
  'nowhere',
  'cannot',
  "can't",
  "don't",
  "doesn't",
  "didn't",
  "won't",
  "wouldn't",
  "shouldn't",
  "couldn't",
  "haven't",
  "hasn't",
  "hadn't",
  "isn't",
  "aren't",
  "wasn't",
  "weren't",
  'nope',
  'nah',
};

/// Spelled-out number tokens. Combined with [numericDigit], these define the
/// numeric tokens eligible for surgical insertion.
const Set<String> spelledNumberTokens = {
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'ten',
  'eleven',
  'twelve',
  'thirteen',
  'fourteen',
  'fifteen',
  'sixteen',
  'seventeen',
  'eighteen',
  'nineteen',
  'twenty',
  'thirty',
  'forty',
  'fifty',
  'sixty',
  'seventy',
  'eighty',
  'ninety',
  'hundred',
  'thousand',
  'million',
  'first',
  'second',
  'third',
  'fourth',
  'fifth',
  'sixth',
  'seventh',
  'eighth',
  'ninth',
  'tenth',
  'half',
  'quarter',
  'double',
  'triple',
};

/// Matches any token containing a digit (the digit-form numeric path).
final RegExp numericDigit = RegExp(r'\d');

/// True if [token] is a numeric token (digit-form or spelled-form).
bool isNumericToken(String token) =>
    numericDigit.hasMatch(token) || spelledNumberTokens.contains(token);
