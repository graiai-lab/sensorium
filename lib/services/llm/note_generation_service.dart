import 'package:flutter/foundation.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/transcript_chunker.dart';

// NoteType moved to models/note_type.dart so ClinicalPrompts can consume it
// without an import cycle. Re-exported so existing importers are unaffected.
export 'package:sensorium/models/note_type.dart';

/// Orchestrates clinical note generation from a transcript.
///
/// Routes short transcripts (<= ~17KB) through a single-pass note-type
/// prompt, and long transcripts through map-reduce (chunk -> partials ->
/// merge). Optionally merges the generated note with prior notes using the
/// precedence-aware prior-merge prompt (today wins on conflict, prior
/// persists when today silent).
///
/// Exposes progress status and the final streamed output via ChangeNotifier.
/// Intermediate chunk generations are NOT shown to listeners; only the final
/// stage streams tokens to [currentOutput] as they arrive.
class NoteGenerationService extends ChangeNotifier {
  NoteGenerationService(this.llmService);

  final LlmService llmService;

  String _progressStatus = '';
  final StringBuffer _outputBuffer = StringBuffer();
  bool _isGenerating = false;
  bool _stopRequested = false;

  String get progressStatus => _progressStatus;
  String get currentOutput => _outputBuffer.toString();
  bool get isGenerating => _isGenerating;

  NoteGenerationCapture? _lastCapture;

  /// Full-fidelity capture of the most recent generation run: every prompt
  /// sent, every intermediate partial, and the raw streamed output. The
  /// encounter screen attaches the final trimmed note + number flags and
  /// persists it with the encounter.
  NoteGenerationCapture? get lastCapture => _lastCapture;

  void stopGeneration() {
    _stopRequested = true;
    llmService.stopGeneration();
  }

  /// Generate a clinical note from [transcript]. If [previousNote] is
  /// non-empty, merges the freshly-generated note with it via prior-merge
  /// (today's note wins on conflict; prior carries forward when today is
  /// silent).
  ///
  /// Yields tokens of the FINAL stage only (single-pass output if short and
  /// no prior; merge output if long; prior-merge output if priorNote given).
  /// Intermediate chunk/partial-note generations run silently (only status
  /// is updated).
  Stream<String> generateFromTranscript(
    String transcript, {
    String? previousNote,
    NoteType noteType = NoteType.outpatientFollowup,
  }) async* {
    if (_isGenerating) return;
    _isGenerating = true;
    _stopRequested = false;
    _outputBuffer.clear();
    _progressStatus = 'Preparing...';
    notifyListeners();

    final capture = NoteGenerationCapture(
      noteType: noteType.name,
      transcript: transcript,
      previousNote: previousNote,
    );
    _lastCapture = capture;
    final captureTimer = Stopwatch()..start();

    try {
      final hasPrior = previousNote != null && previousNote.trim().isNotEmpty;
      String todayNote;

      // Build the prompt first: the routing decision is about the whole
      // prompt, not the bare transcript. The boilerplate is ~11.7KB and
      // shares the 8192-token window with it. See
      // TranscriptChunker.singlePassThresholdChars.
      final singlePassPrompt = _buildNoteTypePrompt(noteType, transcript);

      if (!TranscriptChunker.needsMapReduce(singlePassPrompt)) {
        // --- Single-pass path ----------------------------------------
        final prompt = singlePassPrompt;
        capture.singlePassPrompt = prompt;

        if (!hasPrior) {
          // Single-pass with no prior = the generation IS the final stream.
          _progressStatus = 'Generating note...';
          notifyListeners();
          yield* _streamToOutput(prompt);
          return;
        }

        // Single-pass with prior: run silently, then prior-merge streams.
        _progressStatus = 'Generating note from conversation...';
        notifyListeners();
        todayNote = _trimIfNeeded(await llmService.generate(prompt));
        capture.todayNote = todayNote;
      } else {
        // --- Map-reduce path -----------------------------------------
        capture.usedMapReduce = true;
        final chunks = TranscriptChunker.split(transcript);
        final partials = <String>[];

        for (var i = 0; i < chunks.length; i++) {
          if (_stopRequested) return;
          _progressStatus = 'Processing chunk ${i + 1} of ${chunks.length}...';
          notifyListeners();
          final chunkPrompt = ClinicalPrompts.chunkNote(
            chunkIdx: i + 1,
            totalChunks: chunks.length,
            chunk: chunks[i],
            noteType: noteType,
          );
          capture.chunkPrompts.add(chunkPrompt);
          final partial = _trimIfNeeded(await llmService.generate(chunkPrompt));
          partials.add(partial);
          capture.chunkPartials.add(partial);
        }

        if (_stopRequested) return;
        _progressStatus = 'Consolidating into final note...';
        notifyListeners();
        final mergePrompt = ClinicalPrompts.mergeChunks(
          totalChunks: chunks.length,
          partialNotesBlock: ClinicalPrompts.formatPartialNotesBlock(partials),
          noteType: noteType,
        );
        capture.mergePrompt = mergePrompt;

        if (!hasPrior) {
          // Map-reduce with no prior = merge output IS the final stream.
          yield* _streamToOutput(mergePrompt);
          return;
        }

        todayNote = _trimIfNeeded(await llmService.generate(mergePrompt));
        capture.todayNote = todayNote;
      }

      // --- Prior-merge stage (only reached if hasPrior) ---------------
      if (_stopRequested) return;
      _progressStatus = 'Merging with previous note...';
      notifyListeners();
      final priorMergePrompt = ClinicalPrompts.mergeWithPrior(
        todayNote: todayNote,
        priorNotes: [previousNote],
      );
      capture.priorMergePrompt = priorMergePrompt;
      yield* _streamToOutput(priorMergePrompt);
    } finally {
      capture
        ..rawStreamedOutput = _outputBuffer.toString()
        ..repetitionDetected = llmService.repetitionDetected
        ..cancelled = _stopRequested
        ..durationMs = captureTimer.elapsedMilliseconds;
      _isGenerating = false;
      _stopRequested = false;
      if (_progressStatus != 'Cancelled') {
        _progressStatus = 'Done';
      }
      notifyListeners();
    }
  }

  /// Pipe the given prompt through llmService.generateStream, updating our
  /// own [currentOutput] as tokens arrive so UI listeners see the final note
  /// stream.
  Stream<String> _streamToOutput(String prompt) async* {
    await for (final token in llmService.generateStream(prompt)) {
      if (_stopRequested) break;
      _outputBuffer.write(token);
      notifyListeners();
      yield token;
    }
  }

  String _trimIfNeeded(String note) {
    if (llmService.repetitionDetected) {
      return LlmService.trimRepetition(note);
    }
    return note;
  }

  String _buildNoteTypePrompt(NoteType noteType, String transcript) {
    switch (noteType) {
      case NoteType.outpatientFollowup:
        return ClinicalPrompts.outpatientFollowup(transcript);
      case NoteType.outpatientInitial:
        return ClinicalPrompts.outpatientInitial(transcript);
      case NoteType.erInitial:
        return ClinicalPrompts.erInitial(transcript);
      case NoteType.admissionHp:
        return ClinicalPrompts.admissionHp(transcript);
      case NoteType.inpatientSoap:
        return ClinicalPrompts.inpatientSoap(transcript);
      case NoteType.consultSpecialty:
        return ClinicalPrompts.consultSpecialty(transcript);
    }
  }
}
