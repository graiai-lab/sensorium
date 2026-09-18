import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/multipass_journal.dart';
import 'package:sensorium/services/llm/multipass_note.dart';
import 'package:sensorium/services/llm/transcript_chunker.dart';
import 'package:sensorium/services/platform/generation_foreground_service.dart';

// NoteType moved to models/note_type.dart so ClinicalPrompts can consume it
// without an import cycle. Re-exported so existing importers are unaffected.
export 'package:sensorium/models/note_type.dart';

/// Orchestrates clinical note generation from a transcript.
///
/// Outpatient follow-up notes are generated MULTIPASS (Phase 15): one Gemma
/// conversation, one ask per section, headings prepended in code; a long
/// transcript is chunked at speaker turns and the chunks' sections are
/// added together with no merge call. See `multipass_note.dart` for the
/// measurements. The other note types keep the single-call path: a
/// single-pass note-type prompt when the prompt fits, map-reduce (chunk ->
/// partials -> merge) when it does not. Either way the generated note can
/// then be merged with a prior note using the precedence-aware prior-merge
/// prompt (today wins on conflict, prior persists when today silent).
///
/// Exposes progress status and the final streamed output via ChangeNotifier.
/// Intermediate chunk generations are NOT shown to listeners; only the final
/// stage streams tokens to [currentOutput] as they arrive.
class NoteGenerationService extends ChangeNotifier {
  NoteGenerationService(
    this.llmService, {
    Future<void> Function()? holdForeground,
    Future<void> Function()? releaseForeground,
    Future<Directory> Function()? journalDirProvider,
  }) : _holdForeground = holdForeground ?? GenerationForegroundService.start,
       _releaseForeground =
           releaseForeground ?? GenerationForegroundService.stop,
       _journalDir = journalDirProvider ?? _defaultJournalDir;

  static Future<Directory> _defaultJournalDir() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/generation_journal');
  }

  /// Where multipass runs journal their turns (PLAN.md 16.5).
  final Future<Directory> Function() _journalDir;

  MultipassJournal? _journal;

  /// Remove the current run's journal: the note was saved, or abandoned.
  Future<void> discardJournal() async {
    await _journal?.delete();
    _journal = null;
  }

  final LlmService llmService;

  /// Held for the whole of a generation and released when it ends, however
  /// it ends. On Android this is the foreground service that keeps the
  /// process out of the cached class: backgrounded mid-note without it,
  /// the app was killed after 3.5 and ~5 minutes (2026-09-17). A hold that
  /// fails never stops the note.
  final Future<void> Function() _holdForeground;
  final Future<void> Function() _releaseForeground;

  String _progressStatus = '';
  final StringBuffer _outputBuffer = StringBuffer();
  bool _isGenerating = false;
  bool _stopRequested = false;

  String get progressStatus => _progressStatus;
  String get currentOutput => _outputBuffer.toString();
  bool get isGenerating => _isGenerating;

  String? _finalNote;

  /// The assembled note when the run was multipass: every turn already
  /// repetition-trimmed and the headings placed. Null on the single-call
  /// paths, where the streamed tokens ARE the note. The encounter screen
  /// takes this over its token buffer, because a looped turn streams its
  /// loop before the guard stops it and only the trimmed turn is kept.
  String? get finalNote => _finalNote;

  /// Which note types generate multipass. Outpatient follow-up is the note
  /// type the reference facts were written for and the only one measured;
  /// the others are unmeasured under multipass and keep the single call.
  static bool usesMultipass(NoteType noteType) =>
      noteType == NoteType.outpatientFollowup;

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
    _finalNote = null;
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
      try {
        await _holdForeground();
      } on Object catch (e) {
        debugPrint('[notegen] foreground hold failed: $e');
      }
      final hasPrior = previousNote != null && previousNote.trim().isNotEmpty;
      String todayNote;

      // Build the prompt first: the routing decision is about the whole
      // prompt, not the bare transcript. The boilerplate is ~11.7KB and
      // shares the 8192-token window with it. See
      // TranscriptChunker.singlePassThresholdChars.
      final singlePassPrompt = _buildNoteTypePrompt(noteType, transcript);

      if (usesMultipass(noteType)) {
        // --- Multipass path (Phase 15) -------------------------------
        capture.usedMultipass = true;
        // Every turn goes to the journal as it lands, so a kill costs one
        // turn: a run with the same inputs picks up at the first missing
        // turn. A resumed run does not stream turn by turn (the resumed
        // sections never pass through the stream); the note arrives whole.
        final journal = MultipassJournal(
          root: await _journalDir(),
          key: MultipassJournal.keyFor(
            noteType: noteType.name,
            transcript: transcript,
            previousNote: previousNote,
          ),
        );
        _journal = journal;
        final resuming = (await journal.load()).isNotEmpty;
        if (resuming) {
          _progressStatus = 'Resuming the note...';
          notifyListeners();
        }
        final live =
            !hasPrior && !resuming && multipassChunks(transcript).length == 1;
        yield* _runMultipass(
          transcript,
          capture,
          live: live,
          journal: journal,
        );
        final result = _lastMultipass!;
        if (result.cancelled) {
          _progressStatus = 'Cancelled';
          return;
        }
        if (!hasPrior) {
          if (!live) {
            _outputBuffer.write(result.note);
            notifyListeners();
            yield result.note;
          }
          _finalNote = result.note;
          return;
        }
        todayNote = result.note;
        capture.todayNote = todayNote;
      } else if (!TranscriptChunker.needsMapReduce(singlePassPrompt)) {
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
      try {
        await _releaseForeground();
      } on Object catch (e) {
        debugPrint('[notegen] foreground release failed: $e');
      }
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

  MultipassResult? _lastMultipass;

  /// Run the eight turns over [transcript]. When [live], the single
  /// conversation streams: a heading line before each non-grouped turn and
  /// that turn's tokens as they arrive. Otherwise (a split, or a prior note
  /// to merge after) the run is silent and only the status moves. The
  /// result lands in [_lastMultipass]; on exit [currentOutput] is the
  /// assembled note, not the streamed approximation.
  Stream<String> _runMultipass(
    String transcript,
    NoteGenerationCapture capture, {
    required bool live,
    MultipassJournal? journal,
  }) async* {
    final runner = MultipassRunner(open: llmService.openConversation);
    final controller = StreamController<String>();
    var first = true;
    final done = runner
        .run(
          transcript,
          onTurnStart: (chunk, chunkCount, section) {
            _progressStatus = chunkCount > 1
                ? 'Writing $section, chunk ${chunk + 1} of $chunkCount...'
                : 'Writing $section...';
            notifyListeners();
            if (!live) return;
            final sep = first ? '' : '\n\n';
            first = false;
            controller.add(
              kGroupedSections.contains(section) ? sep : '$sep## $section\n',
            );
          },
          onToken: (chunk, section, token) {
            if (live) controller.add(token);
          },
          stopRequested: () => _stopRequested,
          journal: journal,
        )
        .whenComplete(controller.close);
    await for (final token in controller.stream) {
      _outputBuffer.write(token);
      notifyListeners();
      yield token;
    }
    final result = await done;
    _lastMultipass = result;
    capture.multipassTurns.addAll(result.turns);
    capture.chunkChars.addAll(result.chunks.map((c) => c.length));
    capture.multipassLoops.addAll(result.loops);
    capture.multipassError = result.error;
    if (live) {
      _outputBuffer
        ..clear()
        ..write(result.note);
      notifyListeners();
    }
    if (result.error != null) {
      _progressStatus = 'Error: ${result.error}';
      notifyListeners();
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
