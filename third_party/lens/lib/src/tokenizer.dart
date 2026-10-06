import 'dart:convert';
import 'dart:io';

/// Result of tokenizing a text string.
class TokenizedOutput {
  /// Token IDs including `[CLS]` and `[SEP]`.
  final List<int> inputIds;

  /// Attention mask (1 for real tokens, 0 for padding).
  final List<int> attentionMask;

  /// Character offsets for each token: (start, end) in the
  /// original text. Special tokens (`[CLS]`, `[SEP]`) have null
  /// offsets.
  final List<(int, int)?> offsets;

  TokenizedOutput({
    required this.inputIds,
    required this.attentionMask,
    required this.offsets,
  });
}

/// ByteLevel BPE tokenizer compatible with HuggingFace
/// tokenizer.json format.
/// This is the same tokenizer type used by RoBERTa/ModernBERT.
class BpeTokenizer {
  final Map<String, int> _vocab;

  /// Added tokens indexed by their first UTF-16 code unit, each bucket
  /// sorted longest-first.
  ///
  /// HuggingFace matches `added_tokens` against the raw text BEFORE
  /// normalization and pre-tokenization, so they never reach the BPE
  /// merges. Skipping this step is not cosmetic: the vocabulary holds 23
  /// whitespace runs (2–24 spaces, ids 50254–50276), and without them a
  /// markdown bullet like "*   Assessment:" byte-encodes to
  /// `'*' 'ĠĠ' 'ĠAssessment'` instead of `'*' '   ' 'Ass' 'essment'` —
  /// different ids AND a different split of the clinical word itself. It
  /// fired on every indented bullet Gemma writes: only 1 of 37 real SOAP
  /// notes tokenized identically to the reference before this was added.
  final Map<int, List<_AddedToken>> _addedByFirstUnit;

  // ignore: unused_field — populated for future BPE decode support
  final Map<int, String> _reverseVocab;

  // ignore: unused_field — stored for future BPE merge introspection
  final List<(String, String)> _merges;

  final Map<(String, String), int> _mergeRanks;
  final int _clsId;
  final int _sepId;

  // ignore: unused_field — needed for padded batch inference
  final int _padId;

  final int _unkId;
  final int _maxLength;

  // Byte-to-unicode mapping (same as GPT-2 tokenizer)
  static final Map<int, String> _byteToUnicode = _buildByteToUnicode();

  // ignore: unused_field — inverse map for future byte-level decode
  static final Map<String, int> _unicodeToByte = {
    for (final e in _byteToUnicode.entries) e.value: e.key,
  };

  BpeTokenizer._({
    required Map<String, int> vocab,
    required List<(String, String)> merges,
    required Map<int, List<_AddedToken>> addedByFirstUnit,
    required int clsId,
    required int sepId,
    required int padId,
    required int unkId,
    int maxLength = 8192,
  }) : _vocab = vocab,
       _addedByFirstUnit = addedByFirstUnit,
       _reverseVocab = {
         for (final e in vocab.entries) e.value: e.key,
       },
       _merges = merges,
       _mergeRanks = {
         for (var i = 0; i < merges.length; i++) merges[i]: i,
       },
       _clsId = clsId,
       _sepId = sepId,
       _padId = padId,
       _unkId = unkId,
       _maxLength = maxLength;

  /// Load tokenizer from a HuggingFace tokenizer.json file.
  factory BpeTokenizer.fromFile(String path) {
    final json =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    return BpeTokenizer.fromJson(json);
  }

  /// Load tokenizer from parsed JSON.
  factory BpeTokenizer.fromJson(Map<String, dynamic> json) {
    final model = json['model'] as Map<String, dynamic>;
    final vocabMap = (model['vocab'] as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, v as int),
    );

    final mergesList = (model['merges'] as List<dynamic>).map((m) {
      if (m is List) {
        return (m[0] as String, m[1] as String);
      }
      // String format: "token1 token2"
      final parts = (m as String).split(' ');
      return (parts[0], parts[1]);
    }).toList();

    // Find special token IDs from added_tokens
    var clsId = 50281;
    var sepId = 50282;
    var padId = 50283;
    var unkId = 50280;
    final addedByFirstUnit = <int, List<_AddedToken>>{};
    final addedTokens = json['added_tokens'] as List<dynamic>?;
    if (addedTokens != null) {
      for (final token in addedTokens) {
        final t = token as Map<String, dynamic>;
        final content = t['content'] as String;
        switch (content) {
          case '[CLS]':
            clsId = t['id'] as int;
          case '[SEP]':
            sepId = t['id'] as int;
          case '[PAD]':
            padId = t['id'] as int;
          case '[UNK]':
            unkId = t['id'] as int;
        }
        // Empty content would not advance the scanner; every token in this
        // vocabulary is a plain literal (no lstrip/rstrip/single_word), so
        // literal longest-first matching reproduces the reference exactly.
        if (content.isEmpty) continue;
        addedByFirstUnit
            .putIfAbsent(content.codeUnitAt(0), () => <_AddedToken>[])
            .add(_AddedToken(content, t['id'] as int));
      }
    }
    for (final bucket in addedByFirstUnit.values) {
      bucket.sort((a, b) => b.content.length.compareTo(a.content.length));
    }

    return BpeTokenizer._(
      vocab: vocabMap,
      merges: mergesList,
      addedByFirstUnit: addedByFirstUnit,
      clsId: clsId,
      sepId: sepId,
      padId: padId,
      unkId: unkId,
    );
  }

  /// Encode text to token IDs with `[CLS]` and `[SEP]` tokens.
  TokenizedOutput encode(String text, {int? maxLength}) {
    final max = maxLength ?? _maxLength;

    // Track character offsets
    final allIds = <int>[];
    final allOffsets = <(int, int)?>[];

    // [CLS]
    allIds.add(_clsId);
    allOffsets.add(null);

    // Added tokens are carved out first, exactly as HuggingFace does, and
    // only the text between them reaches the pre-tokenizer and BPE merges.
    //
    // The NFC normalizer declared in tokenizer.json is deliberately NOT
    // implemented: it changes 0 of 37 real clinical notes, Dart has no
    // stdlib NFC, and this package takes no external dependencies. If
    // non-NFC input ever becomes real, that trade has to be revisited.
    outer:
    for (final segment in _splitOnAddedTokens(text)) {
      if (segment.addedId != null) {
        allIds.add(segment.addedId!);
        allOffsets.add((segment.start, segment.end));
        if (allIds.length >= max - 1) break;
        continue;
      }

      final words = _preTokenize(text.substring(segment.start, segment.end));
      for (final word in words) {
        final byteEncoded = _byteLevelEncode(word.text);
        final tokens = _bpe(byteEncoded);

        for (final token in tokens) {
          final id = _vocab[token] ?? _unkId;
          allIds.add(id);
          // Map back to character offsets in the original text
          allOffsets.add(
            (segment.start + word.start, segment.start + word.end),
          );
        }

        // Stop if we're getting too long (leave room for [SEP])
        if (allIds.length >= max - 1) break outer;
      }
    }

    // [SEP]
    allIds.add(_sepId);
    allOffsets.add(null);

    // Truncate if needed
    final ids = allIds.length > max ? allIds.sublist(0, max) : allIds;
    final offsets = allOffsets.length > max
        ? allOffsets.sublist(0, max)
        : allOffsets;

    // Attention mask: all 1s (no padding for single inference)
    final mask = List.filled(ids.length, 1);

    return TokenizedOutput(
      inputIds: ids,
      attentionMask: mask,
      offsets: offsets,
    );
  }

  /// Split [text] into added-token hits and the plain runs between them.
  ///
  /// Longest match wins at each position, which is what makes a run of three
  /// spaces resolve to the single three-space token rather than the two-space
  /// token followed by a stray space.
  List<_Segment> _splitOnAddedTokens(String text) {
    final segments = <_Segment>[];
    var runStart = 0;
    var i = 0;

    while (i < text.length) {
      final candidates = _addedByFirstUnit[text.codeUnitAt(i)];
      _AddedToken? hit;
      if (candidates != null) {
        for (final candidate in candidates) {
          if (candidate.content.length <= text.length - i &&
              text.startsWith(candidate.content, i)) {
            hit = candidate;
            break; // buckets are sorted longest-first
          }
        }
      }

      if (hit == null) {
        i++;
        continue;
      }

      if (i > runStart) {
        segments.add(_Segment.text(runStart, i));
      }
      segments.add(_Segment.added(hit.id, i, i + hit.content.length));
      i += hit.content.length;
      runStart = i;
    }

    if (runStart < text.length) {
      segments.add(_Segment.text(runStart, text.length));
    }
    return segments;
  }

  /// Pre-tokenize using GPT-2 regex pattern
  /// (ByteLevel pre-tokenizer).
  List<_PreToken> _preTokenize(String text) {
    // Canonical GPT-2 / ByteLevel pre-tokenizer pattern (matches the
    // HuggingFace `tokenizers` ByteLevel split exactly). The trailing
    // `\s+(?!\S)|\s+` alternatives are REQUIRED: without them whitespace
    // runs (notably newlines) are dropped entirely instead of being
    // emitted as their own byte tokens (e.g. `\n` -> `Ċ`). Dropping them
    // shifts the token stream away from what the model was trained on and
    // silently degrades NER — it was the cause of MDM PROBLEM entities
    // collapsing to zero on markdown-structured notes.
    final pattern = RegExp(
      "'s|'t|'re|'ve|'m|'ll|'d"
      r'| ?\p{L}+'
      r'| ?\p{N}+'
      r'| ?[^\s\p{L}\p{N}]+'
      r'|\s+(?!\S)'
      r'|\s+',
      unicode: true,
    );

    final tokens = <_PreToken>[];
    for (final match in pattern.allMatches(text)) {
      tokens.add(
        _PreToken(match.group(0)!, match.start, match.end),
      );
    }
    return tokens;
  }

  /// Convert a string to its byte-level unicode representation.
  String _byteLevelEncode(String text) {
    final buffer = StringBuffer();
    for (final byte in utf8.encode(text)) {
      buffer.write(_byteToUnicode[byte] ?? '?');
    }
    return buffer.toString();
  }

  /// Apply BPE merges to a byte-encoded word.
  List<String> _bpe(String word) {
    if (word.isEmpty) return [];
    if (word.length == 1) return [word];

    var symbols = word.split('');

    while (symbols.length > 1) {
      // Find the highest-priority merge pair
      (String, String)? bestPair;
      var bestRank = -1;

      for (var i = 0; i < symbols.length - 1; i++) {
        final pair = (symbols[i], symbols[i + 1]);
        final rank = _mergeRanks[pair];
        if (rank != null && (bestRank == -1 || rank < bestRank)) {
          bestPair = pair;
          bestRank = rank;
        }
      }

      if (bestPair == null) break; // No more merges possible

      // Apply the merge
      final newSymbols = <String>[];
      var i = 0;
      while (i < symbols.length) {
        if (i < symbols.length - 1 &&
            symbols[i] == bestPair.$1 &&
            symbols[i + 1] == bestPair.$2) {
          newSymbols.add(bestPair.$1 + bestPair.$2);
          i += 2;
        } else {
          newSymbols.add(symbols[i]);
          i++;
        }
      }
      symbols = newSymbols;
    }

    return symbols;
  }

  /// Build the byte-to-unicode mapping used by
  /// GPT-2/RoBERTa tokenizers.
  static Map<int, String> _buildByteToUnicode() {
    // Printable ASCII + Latin-1 supplement characters
    // get mapped to themselves
    final bs = <int>[];
    final cs = <int>[];

    // Range: ! to ~ (33-126)
    for (var b = 33; b <= 126; b++) {
      bs.add(b);
      cs.add(b);
    }
    // Range: inverted-! to logical-not (161-172)
    for (var b = 161; b <= 172; b++) {
      bs.add(b);
      cs.add(b);
    }
    // Range: registered to y-umlaut (174-255)
    for (var b = 174; b <= 255; b++) {
      bs.add(b);
      cs.add(b);
    }

    // All other bytes get mapped to unicode codepoints
    // starting at 256
    var n = 0;
    for (var b = 0; b < 256; b++) {
      if (!bs.contains(b)) {
        bs.add(b);
        cs.add(256 + n);
        n++;
      }
    }

    return {
      for (var i = 0; i < bs.length; i++) bs[i]: String.fromCharCode(cs[i]),
    };
  }
}

class _PreToken {
  final String text;
  final int start;
  final int end;
  _PreToken(this.text, this.start, this.end);
}

/// An entry from the tokenizer's `added_tokens`, matched literally.
class _AddedToken {
  final String content;
  final int id;
  const _AddedToken(this.content, this.id);
}

/// A stretch of the input: either one added token, or plain text for BPE.
class _Segment {
  /// Vocabulary id when this segment IS an added token, else null.
  final int? addedId;
  final int start;
  final int end;

  const _Segment.added(this.addedId, this.start, this.end);
  const _Segment.text(this.start, this.end) : addedId = null;
}
