/// Full-fidelity captures of pipeline stages for post-hoc debugging.
///
/// The demo app stores EVERYTHING the pipeline produces — every per-model
/// ASR hypothesis, every prompt sent to Gemma, every intermediate partial
/// note, and every MDM analysis — not just what the UI shows. The captures
/// ride on the `Encounter` and are persisted together with the note on save
/// (see NoteService.saveEncounter), so any session can be replayed and
/// debugged after the fact.
library;

import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/services/note/number_consistency_guard.dart';
import 'package:sensorium/services/note/risk_denial_guard.dart';

/// Everything one note-generation run produced: the exact prompts sent to
/// the LLM, intermediate chunk partials (map-reduce), the raw streamed
/// output before repetition trimming, and the post-check number flags.
///
/// Mutable by design: NoteGenerationService fills stages as they run, and
/// the encounter screen attaches the final trimmed note + number flags.
/// One multipass turn as it ran (Phase 15): what was asked, what came
/// back, and whether the loop guard fired.
class MultipassTurnRecord {
  const MultipassTurnRecord({
    required this.chunk,
    required this.section,
    required this.variant,
    required this.instruction,
    required this.output,
    required this.tokens,
    required this.elapsedMs,
    required this.looped,
    required this.cancelled,
    this.rawOutput,
    this.resumed = false,
    this.error,
  });

  /// Zero-based chunk index.
  final int chunk;
  final String section;
  final String variant;
  final String instruction;

  /// The turn's text after repetition trimming.
  final String output;

  /// The text as generated before the trim; null unless [looped].
  final String? rawOutput;

  /// Taken from the generation journal after a kill, not asked again.
  final bool resumed;
  final int tokens;
  final int elapsedMs;
  final bool looped;
  final bool cancelled;
  final String? error;

  Map<String, dynamic> toJson() => {
    'chunk': chunk,
    'section': section,
    'variant': variant,
    'instruction': instruction,
    'output': output,
    'rawOutput': rawOutput,
    'resumed': resumed,
    'tokens': tokens,
    'elapsedMs': elapsedMs,
    'looped': looped,
    'cancelled': cancelled,
    'error': error,
  };

  factory MultipassTurnRecord.fromJson(Map<String, dynamic> j) =>
      MultipassTurnRecord(
        chunk: (j['chunk'] as int?) ?? 0,
        section: j['section'] as String,
        variant: (j['variant'] as String?) ?? '',
        instruction: (j['instruction'] as String?) ?? '',
        output: (j['output'] as String?) ?? '',
        rawOutput: j['rawOutput'] as String?,
        resumed: (j['resumed'] as bool?) ?? false,
        tokens: (j['tokens'] as int?) ?? 0,
        elapsedMs: (j['elapsedMs'] as int?) ?? 0,
        looped: (j['looped'] as bool?) ?? false,
        cancelled: (j['cancelled'] as bool?) ?? false,
        error: j['error'] as String?,
      );
}

class NoteGenerationCapture {
  NoteGenerationCapture({
    required this.noteType,
    required this.transcript,
    this.previousNote,
    DateTime? startedAt,
  }) : startedAt = startedAt ?? DateTime.now();

  factory NoteGenerationCapture.fromJson(Map<String, dynamic> json) {
    final capture =
        NoteGenerationCapture(
            noteType: json['noteType'] as String,
            transcript: json['transcript'] as String,
            previousNote: json['previousNote'] as String?,
            startedAt: DateTime.parse(json['startedAt'] as String),
          )
          ..usedMapReduce = (json['usedMapReduce'] as bool?) ?? false
          ..usedMultipass = (json['usedMultipass'] as bool?) ?? false
          ..multipassError = json['multipassError'] as String?
          ..singlePassPrompt = json['singlePassPrompt'] as String?
          ..mergePrompt = json['mergePrompt'] as String?
          ..todayNote = json['todayNote'] as String?
          ..priorMergePrompt = json['priorMergePrompt'] as String?
          ..rawStreamedOutput = (json['rawStreamedOutput'] as String?) ?? ''
          ..repetitionDetected = (json['repetitionDetected'] as bool?) ?? false
          ..cancelled = (json['cancelled'] as bool?) ?? false
          ..finalNote = (json['finalNote'] as String?) ?? ''
          ..durationMs = (json['durationMs'] as int?) ?? 0;
    capture.chunkPrompts.addAll(
      ((json['chunkPrompts'] as List<dynamic>?) ?? []).cast<String>(),
    );
    capture.chunkPartials.addAll(
      ((json['chunkPartials'] as List<dynamic>?) ?? []).cast<String>(),
    );
    capture.multipassTurns.addAll(
      ((json['multipassTurns'] as List<dynamic>?) ?? []).map(
        (e) => MultipassTurnRecord.fromJson(e as Map<String, dynamic>),
      ),
    );
    capture.chunkChars.addAll(
      ((json['chunkChars'] as List<dynamic>?) ?? []).cast<int>(),
    );
    capture.multipassLoops.addAll(
      ((json['multipassLoops'] as List<dynamic>?) ?? []).cast<String>(),
    );
    capture
      ..numberFlags = ((json['numberFlags'] as List<dynamic>?) ?? [])
          .map((e) => NumberFlag.fromJson(e as Map<String, dynamic>))
          .toList()
      ..riskDenialFlags = ((json['riskDenialFlags'] as List<dynamic>?) ?? [])
          .map((e) => RiskDenialFlag.fromJson(e as Map<String, dynamic>))
          .toList();
    return capture;
  }

  /// NoteType.name at generation time.
  final String noteType;

  /// The exact transcript the generation ran on (it may change between
  /// regenerations of the same encounter).
  final String transcript;

  /// Prior note passed for prior-merge, if any.
  final String? previousNote;

  final DateTime startedAt;

  /// Whether the transcript routed through map-reduce (chunk -> partials
  /// -> merge) instead of single-pass.
  bool usedMapReduce = false;

  /// Whether the note came from the multipass conversation (outpatient
  /// follow-up): one ask per section, headings prepended in code.
  bool usedMultipass = false;

  /// Every multipass turn, every chunk, in the order they ran.
  final List<MultipassTurnRecord> multipassTurns = [];

  /// Character count of each transcript chunk sent; one entry when the
  /// transcript went whole.
  final List<int> chunkChars = [];

  /// Sections whose turn looped and was trimmed (`chunk N Section` when
  /// split), as the harness records them.
  final List<String> multipassLoops = [];

  /// The first failed turn, if any; the note holds what was produced.
  String? multipassError;

  /// The single-pass note-type prompt (single-pass path only).
  String? singlePassPrompt;

  /// Per-chunk prompts and their partial-note outputs (map-reduce only).
  final List<String> chunkPrompts = [];
  final List<String> chunkPartials = [];

  /// The consolidation prompt (map-reduce only).
  String? mergePrompt;

  /// Today's note before prior-merge (only when a previous note was given —
  /// otherwise the final stream IS today's note).
  String? todayNote;

  /// The prior-merge prompt (only when a previous note was given).
  String? priorMergePrompt;

  /// Raw output of the final streamed stage, BEFORE repetition trimming.
  String rawStreamedOutput = '';

  /// Whether the LLM service flagged repetition during the run.
  bool repetitionDetected = false;

  /// Whether the user cancelled mid-generation.
  bool cancelled = false;

  /// The note as handed to the editor (after repetition trimming).
  String finalNote = '';

  /// Suspected number corruptions found by NumberConsistencyGuard.
  List<NumberFlag> numberFlags = [];

  /// High-risk denials the transcript never raised, from RiskDenialGuard.
  /// Expected empty: 0 of 80 generated notes carried one (2026-10-04).
  List<RiskDenialFlag> riskDenialFlags = [];

  int durationMs = 0;

  Map<String, dynamic> toJson() => {
    'noteType': noteType,
    'transcript': transcript,
    'previousNote': previousNote,
    'startedAt': startedAt.toIso8601String(),
    'usedMapReduce': usedMapReduce,
    'usedMultipass': usedMultipass,
    'multipassTurns': multipassTurns.map((t) => t.toJson()).toList(),
    'chunkChars': chunkChars,
    'multipassLoops': multipassLoops,
    'multipassError': multipassError,
    'singlePassPrompt': singlePassPrompt,
    'chunkPrompts': chunkPrompts,
    'chunkPartials': chunkPartials,
    'mergePrompt': mergePrompt,
    'todayNote': todayNote,
    'priorMergePrompt': priorMergePrompt,
    'rawStreamedOutput': rawStreamedOutput,
    'repetitionDetected': repetitionDetected,
    'cancelled': cancelled,
    'finalNote': finalNote,
    'numberFlags': numberFlags.map((f) => f.toJson()).toList(),
    'riskDenialFlags': riskDenialFlags.map((f) => f.toJson()).toList(),
    'durationMs': durationMs,
  };
}

/// One MDM NER analysis run: the exact note text analyzed and the full
/// result (every entity with spans and severities, plus all pillar levels —
/// the UI only headlines the overall level).
class MdmAnalysisCapture {
  MdmAnalysisCapture({
    required this.analyzedNote,
    required this.result,
    required this.durationMs,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  factory MdmAnalysisCapture.fromJson(Map<String, dynamic> json) {
    return MdmAnalysisCapture(
      analyzedNote: json['analyzedNote'] as String,
      result: MdmResult.fromJson(json['result'] as Map<String, dynamic>),
      durationMs: (json['durationMs'] as int?) ?? 0,
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  final DateTime timestamp;

  /// The note text as analyzed (may differ from the saved note if the
  /// clinician kept editing after analysis).
  final String analyzedNote;

  final MdmResult result;
  final int durationMs;

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'analyzedNote': analyzedNote,
    'result': result.toJson(),
    'durationMs': durationMs,
  };
}

/// One committed dictation utterance: the raw MedASR decode and the
/// post-processed text that was inserted into the note.
class DictationUtteranceCapture {
  DictationUtteranceCapture({
    required this.rawText,
    required this.formattedText,
    required this.audioSeconds,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  factory DictationUtteranceCapture.fromJson(Map<String, dynamic> json) {
    return DictationUtteranceCapture(
      rawText: json['rawText'] as String,
      formattedText: json['formattedText'] as String,
      audioSeconds: ((json['audioSeconds'] as num?) ?? 0).toDouble(),
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  final DateTime timestamp;

  /// Raw MedASR decode, before MedasrPostProcessor.
  final String rawText;

  /// Post-processed text as committed to the note (may be empty if
  /// post-processing swallowed the utterance).
  final String formattedText;

  final double audioSeconds;

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'rawText': rawText,
    'formattedText': formattedText,
    'audioSeconds': audioSeconds,
  };
}

/// One sim-mode transcription run (SPEC Stage 8): capture of the audio
/// shape, VAD compaction outcome, and the full whisper transcript.
class SimTranscriptionCapture {
  SimTranscriptionCapture({
    required this.audioSeconds,
    required this.compactedSeconds,
    required this.segmentCount,
    required this.transcript,
    required this.elapsedMs,
    required this.cancelled,
    this.source = 'recording',
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  factory SimTranscriptionCapture.fromJson(Map<String, dynamic> json) {
    return SimTranscriptionCapture(
      audioSeconds: ((json['audioSeconds'] as num?) ?? 0).toDouble(),
      compactedSeconds: ((json['compactedSeconds'] as num?) ?? 0).toDouble(),
      segmentCount: (json['segmentCount'] as num?)?.toInt() ?? 0,
      transcript: json['transcript'] as String? ?? '',
      elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      cancelled: json['cancelled'] as bool? ?? false,
      source: json['source'] as String? ?? 'recording',
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  final DateTime timestamp;

  /// Original (uncompacted) audio duration.
  final double audioSeconds;

  /// Duration after fw-style VAD compaction — what whisper actually saw.
  final double compactedSeconds;

  /// Number of whisper segments in the transcript.
  final int segmentCount;

  /// Full transcript (partial when [cancelled]).
  final String transcript;

  /// Wall-clock transcription time (RTF = elapsedMs/1000 / compactedSeconds).
  final int elapsedMs;

  /// True when the run was aborted by the user.
  final bool cancelled;

  /// 'recording' or 'import'.
  final String source;

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'audioSeconds': audioSeconds,
    'compactedSeconds': compactedSeconds,
    'segmentCount': segmentCount,
    'transcript': transcript,
    'elapsedMs': elapsedMs,
    'cancelled': cancelled,
    'source': source,
  };
}
