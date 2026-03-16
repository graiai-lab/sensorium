/// Merges section-based updates into an existing clinical note.
///
/// The note uses a fixed set of section headers (CC:, HPI:, etc.).
/// The model outputs only changed sections. This class parses both
/// the existing note and the update, then replaces matching sections.
class NoteMerger {
  static const List<String> sectionHeaders = [
    'CC:',
    'HPI:',
    'ROS:',
    'PMH:',
    'Medications:',
    'Allergies:',
    'Social Hx:',
    'Family Hx:',
    'PE:',
    'Assessment:',
    'Plan:',
  ];

  static Map<String, String> parseSections(String text) {
    final sections = <String, String>{};
    final lines = text.split('\n');
    String? currentHeader;
    final buffer = StringBuffer();

    for (final line in lines) {
      final trimmed = line.trimLeft();
      String? matchedHeader;
      for (final header in sectionHeaders) {
        if (trimmed.startsWith(header)) {
          matchedHeader = header;
          break;
        }
      }

      if (matchedHeader != null) {
        if (currentHeader != null) {
          sections[currentHeader] = buffer.toString().trim();
        }
        currentHeader = matchedHeader;
        buffer.clear();
        final afterHeader = trimmed.substring(matchedHeader.length).trim();
        if (afterHeader.isNotEmpty) {
          buffer.writeln(afterHeader);
        }
      } else if (currentHeader != null) {
        buffer.writeln(line);
      }
    }

    if (currentHeader != null) {
      sections[currentHeader] = buffer.toString().trim();
    }

    return sections;
  }

  static String merge(String existingNote, String update) {
    final existingSections = parseSections(existingNote);
    final updateSections = parseSections(update);

    final merged = Map<String, String>.from(existingSections);
    for (final entry in updateSections.entries) {
      merged[entry.key] = entry.value;
    }

    final buffer = StringBuffer();
    for (final header in sectionHeaders) {
      final content = merged[header];
      if (content != null && content.isNotEmpty) {
        buffer
          ..writeln('$header $content')
          ..writeln();
      } else if (existingSections.isNotEmpty ||
          updateSections.containsKey(header)) {
        buffer
          ..writeln('$header None documented')
          ..writeln();
      }
    }

    return buffer.toString().trim();
  }

  static String emptyNote() {
    final buffer = StringBuffer();
    for (final header in sectionHeaders) {
      buffer
        ..writeln('$header None documented')
        ..writeln();
    }
    return buffer.toString().trim();
  }
}
