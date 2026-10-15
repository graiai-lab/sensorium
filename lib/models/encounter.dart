import 'package:sensorium/models/clinical_entity.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/models/transcription_segment.dart';

/// Mode of clinical documentation.
enum EncounterMode {
  /// Doctor-patient conversation → fused transcript → Gemma SOAP note.
  conversation,

  /// Direct dictation into the note editor (MedASR).
  dictation,

  /// Code/simulation recording → whisper.cpp batch transcript → debrief
  /// feedback (SPEC Stages 8–9). No SOAP note, no MDM.
  sim,
}

/// Represents a single clinical encounter with all associated state.
class Encounter {
  final String id;
  final DateTime startTime;
  EncounterMode mode;

  // Transcript from ASR — segments for conversation, flat string for dictation
  final List<TranscriptionSegment> segments = [];
  Map<int, String> speakerNames = {};

  /// Flat transcript text built from segments (used by NER, prompts).
  String get transcriptText {
    final buffer = StringBuffer();
    for (final segment in segments) {
      if (buffer.isNotEmpty) buffer.write(' ');
      buffer.write(segment.displayText);
    }
    return buffer.toString();
  }

  /// Backward-compatible getter.
  String get transcript => transcriptText;

  /// Get display label for a speaker.
  String speakerLabel(int id) => speakerNames[id] ?? 'S${id + 1}';

  // Entities from conversation NER
  List<ClinicalEntity> entities = [];

  // Clinical note (editable)
  String note = '';

  // MDM analysis (educational, read-only)
  MdmResult? mdmResult;

  // Full-fidelity pipeline captures for post-hoc debugging (demo mode
  // stores everything). Persisted together with the note on save.
  final List<NoteGenerationCapture> noteGenCaptures = [];
  final List<MdmAnalysisCapture> mdmCaptures = [];
  final List<DictationUtteranceCapture> dictationCaptures = [];
  final List<SimTranscriptionCapture> simCaptures = [];

  // Sim mode: debrief feedback generated from the transcript (Stage 9).
  String simFeedback = '';

  // State flags
  bool isRecording = false;
  bool isGeneratingNote = false;
  bool isAnalyzingMdm = false;

  Encounter({
    String? id,
    required this.mode,
  }) : id = id ?? DateTime.now().millisecondsSinceEpoch.toString(),
       startTime = DateTime.now();
}
