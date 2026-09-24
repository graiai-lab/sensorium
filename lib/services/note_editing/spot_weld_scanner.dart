/// Deterministic post-processor for spot-weld edits.
///
/// Runs after Gemma produces an edited note and flags specific failure
/// classes that prompt engineering at the 4B model scale cannot reliably
/// avoid. Four scanners, all string manipulation, no model calls:
///
/// 1. [detectDroppedDictation]: each comma- or 'and'-separated chunk in
///    the dictation should surface somewhere in the content added to the
///    note (or, for removal verbs, should reduce the target's mention
///    count or surface it in a new Discontinue/Hold bullet).
///
/// 2. [detectDoseSanity]: if the dictation directs a frequency change for
///    an existing medication without giving any number (dose+unit or bare),
///    the edited note's bullet for that medication must preserve the prior
///    numeric dose.
///
/// 3. [detectDuplicateServices]: if a consult service name appears in more
///    distinct sections in the edited note than in the prior note, flag
///    as possible double-documentation.
///
/// 4. [detectContradictions]: single-value fields (Code status, Allergies)
///    must appear at most once; DNR/DNI must not coexist with "full code".
///
/// Ported verbatim from `thalamus/prompt_iteration/spot_weld_scanner.py`
/// at commit d04d10525. Validated against all 15 ward_N_vN test fixtures
/// with zero false positives.
library;

/// A single finding produced by one of the scanners.
class ScannerFinding {
  const ScannerFinding({
    required this.type,
    required this.severity,
    required this.message,
    required this.evidence,
  });

  /// One of `dropped_dictation`, `dose_sanity`, `duplicate_service`,
  /// `contradiction`.
  final String type;

  /// `warning` or `info`.
  final String severity;

  final String message;

  /// The chunk of dictation or edited-note content that triggered the flag.
  final String evidence;

  Map<String, Object?> toJson() => {
    'type': type,
    'severity': severity,
    'message': message,
    'evidence': evidence,
  };

  @override
  String toString() => 'ScannerFinding($type/$severity: $message)';
}

/// Consult service names (longer first so matches are specific).
const List<String> serviceNames = [
  'cardiothoracic surgery',
  'vascular surgery',
  'trauma surgery',
  'neurosurgery',
  'plastic surgery',
  'general surgery',
  'speech-language pathology',
  'critical care',
  'case management',
  'case mgmt',
  'social work',
  'palliative care',
  'palliative',
  'cardiology',
  'neurology',
  'nephrology',
  'rheumatology',
  'pulmonary',
  'hematology',
  'oncology',
  'psychiatry',
  'urology',
  'anesthesia',
  'ophthalmology',
  'orthopedics',
  'otolaryngology',
  'radiology',
  'pharmacy',
  'nutrition',
  'GI',
  'ID',
  'IR',
  'ENT',
  'OB',
  'GYN',
  'PT',
  'OT',
  'SLP',
  'MICU',
  'SICU',
];

const List<String> _freqPatterns = [
  r'\bBID\b',
  r'\bTID\b',
  r'\bQID\b',
  r'\bq\d+h\b',
  r'\bdaily\b',
  r'\bnightly\b',
  r'\bQHS\b',
  r'\bQAM\b',
  r'\bQPM\b',
  r'\bonce a day\b',
  r'\btwice a day\b',
  r'\bthree times a day\b',
  r'\bfour times a day\b',
  r'\bevery\s+\d+\s*(?:hours?|hrs?)\b',
];

const List<String> _removalVerbs = [
  'stop',
  'discontinue',
  'd/c',
  'dc',
  'hold',
  'cease',
  'off',
];

final RegExp _tokenRe = RegExp(r'\d+(?:\.\d+)?|[a-zA-Z][\w/-]*');

final RegExp _doseRe = RegExp(
  r'(\d+(?:\.\d+)?)\s*(mg|mcg|ug|g|mL|ml|L|units?|tabs?|caps?|puffs?)\b',
  caseSensitive: false,
);

const Set<String> _stopwords = {
  'the',
  'and',
  'to',
  'for',
  'of',
  'a',
  'an',
  'in',
  'on',
  'at',
  'is',
  'are',
  'was',
  'were',
  'this',
  'that',
  'with',
  'as',
  'by',
  'from',
  'be',
  'been',
  'being',
  'have',
  'has',
  'had',
  'do',
  'does',
  'did',
  'will',
  'would',
  'could',
  'should',
  'may',
  'might',
  'can',
  'him',
  'her',
  'them',
  'his',
  'hers',
  'their',
  'he',
  'she',
  'it',
  'we',
  'they',
  'i',
  'you',
  'my',
  'your',
  'our',
  'us',
  'one',
  'two',
  'three',
  'four',
  'five',
  'about',
  'just',
  'only',
  'also',
  'not',
  'no',
  'yes',
};

final Set<String> _serviceTokensLower = serviceNames
    .map((s) => s.toLowerCase())
    .toSet();

/// Escape regex metacharacters in `s` for safe inclusion in a pattern.
String _escapeRe(String s) => s.replaceAllMapped(
  RegExp(r'[\\^$.|?*+()\[\]{}/]'),
  (m) => '\\${m.group(0)}',
);

/// Split a dictation on commas and ' and ' into discrete instructions.
///
/// Trailing periods stripped. Empty fragments discarded.
List<String> splitChunks(String dictation) {
  final s = dictation.replaceAll(RegExp(r'\.+$'), '').trim();
  final parts = s.split(RegExp(r',\s*|\s+and\s+', caseSensitive: false));
  return parts.map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
}

/// Lowercase tokens from a chunk.
///
/// Includes decimal numbers (7.9) and service acronyms (ID, GI) that
/// would otherwise be filtered by length. Filters stopwords and anything
/// else with length < 3.
List<String> distinctiveTokens(String chunk) {
  final toks = _tokenRe.allMatches(chunk).map((m) => m.group(0)!.toLowerCase());
  final out = <String>[];
  for (final t in toks) {
    if (_stopwords.contains(t)) continue;
    if (_serviceTokensLower.contains(t)) {
      out.add(t);
      continue;
    }
    if (t.length >= 3) out.add(t);
  }
  return out;
}

/// Lines in `edited` that are not identical to any line in `prior`.
String diffAdditions(String prior, String edited) {
  final priorLines = prior.split('\n').toSet();
  final added = <String>[];
  for (final line in edited.split('\n')) {
    if (line.trim().isEmpty) continue;
    if (!priorLines.contains(line)) added.add(line);
  }
  return added.join('\n');
}

String? _findRemovalTarget(String chunk) {
  final verbsPattern = _removalVerbs.map(_escapeRe).join('|');
  final re = RegExp(
    r'\b(?:' + verbsPattern + r')\b\s+(?:the\s+)?(\w[\w-]{2,})',
    caseSensitive: false,
  );
  return re.firstMatch(chunk)?.group(1)?.toLowerCase();
}

int _mentionCount(String text, String target) {
  final re = RegExp(r'\b' + _escapeRe(target) + r'\b', caseSensitive: false);
  return re.allMatches(text).length;
}

List<ScannerFinding> detectDroppedDictation({
  required String prior,
  required String dictation,
  required String edited,
}) {
  final additionsLower = diffAdditions(prior, edited).toLowerCase();
  final priorLower = prior.toLowerCase();
  final editedLower = edited.toLowerCase();
  final findings = <ScannerFinding>[];

  for (final chunk in splitChunks(dictation)) {
    final hasRemovalVerb = _removalVerbs.any(
      (v) => RegExp(
        r'\b' + _escapeRe(v) + r'\b',
        caseSensitive: false,
      ).hasMatch(chunk),
    );

    if (hasRemovalVerb) {
      final target = _findRemovalTarget(chunk);
      if (target != null) {
        final before = _mentionCount(priorLower, target);
        final after = _mentionCount(editedLower, target);
        if (after < before) continue; // drug removed
        final reInAdditions = RegExp(
          r'\b' + _escapeRe(target) + r'\b',
          caseSensitive: false,
        );
        if (reInAdditions.hasMatch(additionsLower)) {
          continue; // moved to a new Discontinue/Hold bullet
        }
        findings.add(
          ScannerFinding(
            type: 'dropped_dictation',
            severity: 'warning',
            message:
                'Dictation directed a removal of "$target" but edited note '
                'still mentions it and no new discontinue/hold bullet was added. Verify.',
            evidence: chunk,
          ),
        );
        continue;
      }
      // No target extracted — fall through to additive coverage check.
    }

    final toks = distinctiveTokens(chunk);
    if (toks.isEmpty) continue;
    final anyMatch = toks.any(additionsLower.contains);
    if (!anyMatch) {
      findings.add(
        ScannerFinding(
          type: 'dropped_dictation',
          severity: 'warning',
          message:
              'Dictation chunk may not have been applied — '
              'no matching content found in the lines added to the note.',
          evidence: chunk,
        ),
      );
    }
  }
  return findings;
}

String? _extractDrugFromFreqChunk(String chunk) {
  final re = RegExp(
    r'\b(?:increase|decrease|change|switch|make|move)\s+'
    r'(?:the\s+)?(\w[\w-]{2,})\s+to\b',
    caseSensitive: false,
  );
  return re.firstMatch(chunk)?.group(1);
}

({String value, String unit})? _doseInLineForDrug(String text, String drug) {
  final drugRe = RegExp(r'\b' + _escapeRe(drug) + r'\b', caseSensitive: false);
  for (final line in text.split('\n')) {
    if (!drugRe.hasMatch(line)) continue;
    final m = _doseRe.firstMatch(line);
    if (m != null) {
      return (value: m.group(1)!, unit: m.group(2)!.toLowerCase());
    }
  }
  return null;
}

bool _chunkHasBareNumber(String chunk, String? drug) {
  if (drug == null) return RegExp(r'\d').hasMatch(chunk);
  final idx = chunk.toLowerCase().indexOf(drug.toLowerCase());
  if (idx < 0) return RegExp(r'\d').hasMatch(chunk);
  return RegExp(r'\d').hasMatch(chunk.substring(idx));
}

List<ScannerFinding> detectDoseSanity({
  required String prior,
  required String dictation,
  required String edited,
}) {
  final findings = <ScannerFinding>[];
  for (final chunk in splitChunks(dictation)) {
    final hasFreq = _freqPatterns.any(
      (p) => RegExp(p, caseSensitive: false).hasMatch(chunk),
    );
    if (!hasFreq) continue;
    final drug = _extractDrugFromFreqChunk(chunk);
    if (_doseRe.hasMatch(chunk) || _chunkHasBareNumber(chunk, drug)) {
      continue;
    }
    if (drug == null) continue;
    final priorDose = _doseInLineForDrug(prior, drug);
    final editedDose = _doseInLineForDrug(edited, drug);
    if (priorDose == null || editedDose == null) continue;
    if (priorDose.value != editedDose.value ||
        priorDose.unit != editedDose.unit) {
      findings.add(
        ScannerFinding(
          type: 'dose_sanity',
          severity: 'warning',
          message:
              'Dictation directed a frequency change for "$drug" with '
              'no new numeric dose, but the edited note changed the dose '
              'from ${priorDose.value} ${priorDose.unit} to '
              '${editedDose.value} ${editedDose.unit}. '
              'Verify this is intended.',
          evidence: chunk,
        ),
      );
    }
  }
  return findings;
}

int _countSectionMentions(String note, String service) {
  final sections = '\n$note'.split(RegExp(r'\n## |\n\*\*\d+\.\s'));
  final pat = RegExp(r'\b' + _escapeRe(service) + r'\b', caseSensitive: false);
  return sections.where(pat.hasMatch).length;
}

List<ScannerFinding> detectDuplicateServices({
  required String prior,
  required String edited,
}) {
  final findings = <ScannerFinding>[];
  for (final service in serviceNames) {
    final priorCount = _countSectionMentions(prior, service);
    final editedCount = _countSectionMentions(edited, service);
    if (editedCount > priorCount && editedCount >= 2) {
      findings.add(
        ScannerFinding(
          type: 'duplicate_service',
          severity: 'info',
          message:
              'Service "$service" now appears in $editedCount sections '
              '(was in $priorCount). Possible duplicate — verify these refer '
              'to the same consult.',
          evidence: service,
        ),
      );
    }
  }
  return findings;
}

List<ScannerFinding> detectContradictions({required String edited}) {
  final findings = <ScannerFinding>[];

  final codeStatusRe = RegExp(
    r'^\s*[-*]?\s*\**Code status\s*:',
    caseSensitive: false,
    multiLine: true,
  );
  final csLines = codeStatusRe.allMatches(edited).map((m) {
    final start = m.start;
    final end = edited.indexOf('\n', start);
    return edited.substring(start, end < 0 ? edited.length : end).trim();
  }).toList();
  if (csLines.length > 1) {
    findings.add(
      ScannerFinding(
        type: 'contradiction',
        severity: 'warning',
        message:
            'Multiple "Code status:" lines found (${csLines.length}) — '
            'single-value field; must be unique.',
        evidence: csLines.join(' | '),
      ),
    );
  }

  final hasDnr = RegExp(r'\bDNR\b|\bDNI\b').hasMatch(edited);
  final hasFullCode = RegExp(
    r'\bfull code\b',
    caseSensitive: false,
  ).hasMatch(edited);
  if (hasDnr && hasFullCode) {
    findings.add(
      const ScannerFinding(
        type: 'contradiction',
        severity: 'warning',
        message:
            'Edited note contains both DNR/DNI and "full code" — '
            'code status is ambiguous. One value must win.',
        evidence: 'DNR/DNI and "full code" both present',
      ),
    );
  }

  final allergyRe = RegExp(
    r'^\s*[-*]?\s*\**Allergies\s*:',
    caseSensitive: false,
    multiLine: true,
  );
  final alLines = allergyRe.allMatches(edited).map((m) {
    final start = m.start;
    final end = edited.indexOf('\n', start);
    return edited.substring(start, end < 0 ? edited.length : end).trim();
  }).toList();
  if (alLines.length > 1) {
    findings.add(
      ScannerFinding(
        type: 'contradiction',
        severity: 'warning',
        message:
            'Multiple "Allergies:" lines found (${alLines.length}) — '
            'single-value field; must be unique.',
        evidence: alLines.join(' | '),
      ),
    );
  }

  return findings;
}

/// Run all four scanners and return every finding in order.
List<ScannerFinding> scanSpotWeldEdit({
  required String prior,
  required String dictation,
  required String edited,
}) {
  return [
    ...detectDroppedDictation(
      prior: prior,
      dictation: dictation,
      edited: edited,
    ),
    ...detectDoseSanity(
      prior: prior,
      dictation: dictation,
      edited: edited,
    ),
    ...detectDuplicateServices(prior: prior, edited: edited),
    ...detectContradictions(edited: edited),
  ];
}
