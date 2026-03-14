import 'dart:math';

/// Post-processes ASR output for medical accuracy and safety.
class MedicalPostProcessor {
  static const Map<String, String> medicalAbbreviations = {
    'bid': 'twice daily',
    'tid': 'three times daily',
    'qid': 'four times daily',
    'qd': 'once daily',
    'qod': 'every other day',
    'qhs': 'at bedtime',
    'qam': 'every morning',
    'ac': 'before meals',
    'pc': 'after meals',
    'prn': 'as needed',
    'po': 'by mouth',
    'iv': 'intravenously',
    'im': 'intramuscularly',
    'sq': 'subcutaneously',
    'sl': 'sublingual',
    'top': 'topically',
    'inh': 'inhaled',
    'pr': 'per rectum',
    'ou': 'both eyes',
    'od': 'right eye',
    'os': 'left eye',
    'au': 'both ears',
    'ad': 'right ear',
    'as': 'left ear',
  };

  static const Set<String> commonDrugs = {
    'acetaminophen', 'ibuprofen', 'aspirin', 'amoxicillin', 'lisinopril',
    'metformin', 'atorvastatin', 'levothyroxine', 'amlodipine', 'metoprolol',
    'omeprazole', 'losartan', 'gabapentin', 'hydrochlorothiazide', 'sertraline',
    'simvastatin', 'pravastatin', 'rosuvastatin', 'pantoprazole', 'escitalopram',
    'furosemide', 'tamsulosin', 'meloxicam', 'citalopram', 'alprazolam',
    'clonazepam', 'lorazepam', 'diazepam', 'prednisone', 'methylprednisolone',
    'dexamethasone', 'hydrocortisone', 'warfarin', 'apixaban', 'rivaroxaban',
    'clopidogrel', 'insulin', 'glargine', 'lispro', 'aspart', 'albuterol',
    'budesonide', 'fluticasone', 'montelukast', 'cetirizine', 'loratadine',
    'diphenhydramine', 'hydroxyzine', 'ciprofloxacin', 'azithromycin',
    'doxycycline', 'cephalexin', 'digoxin', 'diltiazem', 'carvedilol',
    'spironolactone',
  };

  static const List<_DrugConfusionPair> confusionPairs = [
    _DrugConfusionPair('hydroxyzine', 'hydralazine'),
    _DrugConfusionPair('lamotrigine', 'lamivudine'),
    _DrugConfusionPair('bupropion', 'buspirone'),
    _DrugConfusionPair('clonidine', 'clonazepam'),
    _DrugConfusionPair('carbamazepine', 'oxcarbazepine'),
    _DrugConfusionPair('penicillin', 'penicillamine'),
    _DrugConfusionPair('quinidine', 'quinine'),
    _DrugConfusionPair('sulfadiazine', 'sulfasalazine'),
    _DrugConfusionPair('zolpidem', 'zaleplon'),
    _DrugConfusionPair('tramadol', 'trazodone'),
  ];

  String process(String text) {
    text = _normalizeDosages(text);
    text = _expandAbbreviations(text);
    text = _correctDrugNames(text);
    text = _replaceDangerousAbbreviations(text);
    text = _formatMedicalMeasurements(text);
    text = _validateNumericValues(text);
    text = _addSafetyWarnings(text);
    return text.trim();
  }

  String _normalizeDosages(String text) {
    text = text.replaceAllMapped(
      RegExp(r'(\d+\.?\d*)(mg|mcg|g|kg|ml|cc|units?|IU|mEq|mmol|L)'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );
    text = text.replaceAllMapped(
      RegExp(r'\b\.(\d+)\s*(mg|mcg|g|kg|ml|cc|units?|IU|mEq|mmol|L)'),
      (m) => '0.${m.group(1)} ${m.group(2)}',
    );
    text = text.replaceAllMapped(
      RegExp(r'(\d+)\.0+\s*(mg|mcg|g|kg|ml|cc|units?|IU|mEq|mmol|L)'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );

    final unitStandardization = {
      'milligrams': 'mg', 'milligram': 'mg',
      'micrograms': 'mcg', 'microgram': 'mcg',
      'milliliters': 'ml', 'milliliter': 'ml',
      'cubic centimeters': 'cc', 'cubic centimeter': 'cc',
      'international units': 'IU',
      'milliequivalents': 'mEq', 'milliequivalent': 'mEq',
      'millimoles': 'mmol', 'millimole': 'mmol',
    };

    for (final entry in unitStandardization.entries) {
      text = text.replaceAll(
        RegExp('\\b${entry.key}\\b', caseSensitive: false),
        entry.value,
      );
    }
    return text;
  }

  String _expandAbbreviations(String text) {
    for (final entry in medicalAbbreviations.entries) {
      final pattern = RegExp(
        '\\b${entry.key}\\b(?=\\s|,|\\.|;|:|\$)',
        caseSensitive: false,
      );
      text = text.replaceAllMapped(pattern, (m) => entry.value);
    }
    return text;
  }

  String _correctDrugNames(String text) {
    final words = text.split(RegExp(r'\s+'));
    final correctedWords = <String>[];

    for (final word in words) {
      final cleanWord = word.toLowerCase().replaceAll(RegExp(r'[^\w]'), '');

      if (commonDrugs.contains(cleanWord)) {
        correctedWords.add(word);
        continue;
      }

      final bestMatch = _findBestDrugMatch(cleanWord);
      if (bestMatch != null &&
          _calculateSimilarity(cleanWord, bestMatch) > 0.8) {
        final corrected = word.replaceFirst(
          RegExp(cleanWord, caseSensitive: false),
          bestMatch,
        );
        correctedWords.add(corrected);
      } else {
        correctedWords.add(word);
      }
    }

    return correctedWords.join(' ');
  }

  String? _findBestDrugMatch(String input) {
    String? bestMatch;
    double bestScore = 0.0;
    for (final drug in commonDrugs) {
      final score = _calculateSimilarity(input, drug);
      if (score > bestScore) {
        bestScore = score;
        bestMatch = drug;
      }
    }
    return bestScore > 0.7 ? bestMatch : null;
  }

  double _calculateSimilarity(String s1, String s2) {
    if (s1 == s2) return 1.0;
    if (s1.isEmpty || s2.isEmpty) return 0.0;

    final len1 = s1.length;
    final len2 = s2.length;
    final matchWindow = (max(len1, len2) ~/ 2) - 1;

    final s1Matches = List.filled(len1, false);
    final s2Matches = List.filled(len2, false);

    int matches = 0;
    int transpositions = 0;

    for (int i = 0; i < len1; i++) {
      final start = max(0, i - matchWindow);
      final end = min(i + matchWindow + 1, len2);
      for (int j = start; j < end; j++) {
        if (s2Matches[j] || s1[i] != s2[j]) continue;
        s1Matches[i] = true;
        s2Matches[j] = true;
        matches++;
        break;
      }
    }

    if (matches == 0) return 0.0;

    int k = 0;
    for (int i = 0; i < len1; i++) {
      if (!s1Matches[i]) continue;
      while (!s2Matches[k]) k++;
      if (s1[i] != s2[k]) transpositions++;
      k++;
    }

    final jaro = (matches / len1 +
            matches / len2 +
            (matches - transpositions / 2) / matches) /
        3.0;

    int prefixLen = 0;
    for (int i = 0; i < min(len1, min(len2, 4)); i++) {
      if (s1[i] == s2[i]) {
        prefixLen++;
      } else {
        break;
      }
    }

    return jaro + (prefixLen * 0.1 * (1.0 - jaro));
  }

  String _replaceDangerousAbbreviations(String text) {
    text = text.replaceAllMapped(
      RegExp(r'\b(\d+\.?\d*)\s*U\b', caseSensitive: false),
      (m) => '${m.group(1)} units',
    );
    text = text.replaceAllMapped(
      RegExp(r'\b(\d+\.?\d*)\s*IU\b'),
      (m) => '${m.group(1)} international units',
    );
    text = text.replaceAllMapped(
      RegExp(r'\bMS\s+(\d+\.?\d*)\s*(mg|mcg)'),
      (m) => 'morphine sulfate ${m.group(1)} ${m.group(2)}',
    );
    return text;
  }

  String _formatMedicalMeasurements(String text) {
    text = text.replaceAllMapped(
      RegExp(r'(\d{2,3})\s*[/\\]\s*(\d{2,3})\s*(mmHg|mm\s*Hg)?'),
      (m) => '${m.group(1)}/${m.group(2)} mmHg',
    );
    text = text.replaceAllMapped(
      RegExp(r'(\d{2,3}\.?\d*)\s*(?:degrees?\s*)?(F|C|fahrenheit|celsius)',
          caseSensitive: false),
      (m) {
        final temp = m.group(1)!;
        final unit = m.group(2)!.toUpperCase()[0];
        return '$temp\u00B0$unit';
      },
    );
    text = text.replaceAllMapped(
      RegExp(r'(\d{2,3})\s*(?:beats?\s*per\s*minute|bpm)',
          caseSensitive: false),
      (m) => '${m.group(1)} bpm',
    );
    text = text.replaceAllMapped(
      RegExp(r'(\d{1,2})\s*(?:breaths?\s*per\s*minute|resp)',
          caseSensitive: false),
      (m) => '${m.group(1)} breaths/min',
    );
    text = text.replaceAllMapped(
      RegExp(r'(?:O2\s*sat|oxygen\s*saturation|sat)\s*(\d{2,3})\s*(%)?',
          caseSensitive: false),
      (m) => 'O2 sat ${m.group(1)}%',
    );
    return text;
  }

  String _validateNumericValues(String text) {
    final dosagePattern = RegExp(r'(\d+\.?\d*)\s*(mg|mcg|g|units|IU|mEq)');
    final matches = dosagePattern.allMatches(text);

    for (final match in matches) {
      final value = double.tryParse(match.group(1)!) ?? 0;
      final unit = match.group(2)!;

      bool isSuspicious = false;
      switch (unit) {
        case 'g':
          isSuspicious = value > 10;
        case 'mg':
          isSuspicious = value > 5000;
        case 'mcg':
          isSuspicious = value > 10000;
        case 'units':
        case 'IU':
          isSuspicious = value > 100000;
      }

      if (isSuspicious) {
        text = text.replaceFirst(
          match.group(0)!,
          '${match.group(0)} [VERIFY DOSE]',
        );
      }
    }
    return text;
  }

  String _addSafetyWarnings(String text) {
    if (text.toLowerCase().contains('allerg')) {
      if (!text.contains('ALLERGY NOTED')) {
        text = 'ALLERGY NOTED: $text';
      }
    }

    final highAlertMeds = [
      'insulin', 'heparin', 'warfarin', 'morphine', 'fentanyl',
      'oxycodone', 'hydromorphone', 'methadone', 'chemotherapy',
      'potassium chloride', 'epinephrine', 'norepinephrine',
      'dopamine', 'dobutamine',
    ];

    for (final med in highAlertMeds) {
      if (text.toLowerCase().contains(med)) {
        if (!text.contains('HIGH-ALERT')) {
          text = text.replaceFirst(
            RegExp(med, caseSensitive: false),
            '$med [HIGH-ALERT MEDICATION]',
          );
        }
        break;
      }
    }

    for (final pair in confusionPairs) {
      if (text.toLowerCase().contains(pair.drug1) ||
          text.toLowerCase().contains(pair.drug2)) {
        final drug =
            text.toLowerCase().contains(pair.drug1) ? pair.drug1 : pair.drug2;
        final other = drug == pair.drug1 ? pair.drug2 : pair.drug1;
        text = text.replaceFirst(
          RegExp(drug, caseSensitive: false),
          '$drug [NOT $other]',
        );
        break;
      }
    }

    return text;
  }
}

class _DrugConfusionPair {
  final String drug1;
  final String drug2;
  const _DrugConfusionPair(this.drug1, this.drug2);
}
