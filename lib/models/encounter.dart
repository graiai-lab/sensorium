import 'clinical_entity.dart';
import 'mdm_result.dart';

/// Mode of clinical documentation.
enum EncounterMode {
  conversation,
  dictation,
}

/// Represents a single clinical encounter with all associated state.
class Encounter {
  final String id;
  final DateTime startTime;
  EncounterMode mode;

  // Transcript from ASR
  String transcript = '';

  // Entities from conversation NER
  List<ClinicalEntity> entities = [];

  // Clinical note (editable)
  String note = '';

  // MDM analysis (educational, read-only)
  MdmResult? mdmResult;

  // State flags
  bool isRecording = false;
  bool isGeneratingNote = false;
  bool isAnalyzingMdm = false;

  Encounter({
    String? id,
    required this.mode,
  })  : id = id ?? DateTime.now().millisecondsSinceEpoch.toString(),
        startTime = DateTime.now();

  /// Format entities grouped by type for prompt construction.
  String get formattedEntities {
    if (entities.isEmpty) return 'No entities extracted.';

    final grouped = <ClinicalEntityType, List<ClinicalEntity>>{};
    for (final entity in entities) {
      grouped.putIfAbsent(entity.type, () => []).add(entity);
    }

    final buffer = StringBuffer();
    for (final entry in grouped.entries) {
      buffer.writeln('${entry.value.first.typeLabel}:');
      for (final entity in entry.value) {
        final assertion = entity.assertion != null ? ' (${entity.assertion})' : '';
        buffer.writeln('  - ${entity.text}$assertion');
      }
    }
    return buffer.toString().trim();
  }
}
