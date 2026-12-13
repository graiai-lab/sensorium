import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sensorium/data/demo_fixtures.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/asr/model_paths.dart';
import 'package:sensorium/services/asr/sim_asr_service.dart';
import 'package:sensorium/services/audio/audio_capture_service.dart';
import 'package:sensorium/services/audio/wav_reader.dart';
import 'package:sensorium/services/capture/pipeline_capture_log.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';
import 'package:sensorium/services/llm/note_renderer.dart';
import 'package:sensorium/services/llm/note_type_spec.dart';
import 'package:sensorium/services/ner/mdm_ner_service.dart';
import 'package:sensorium/services/note/note_service.dart';
import 'package:sensorium/services/note/number_consistency_guard.dart';
import 'package:sensorium/services/note/risk_denial_guard.dart';
import 'package:sensorium/services/note/section_dedup_guard.dart';
import 'package:sensorium/services/note_editing/spot_weld_service.dart';
import 'package:sensorium/theme.dart';
import 'package:sensorium/widgets/mdm_panel.dart';
import 'package:sensorium/widgets/note_editor.dart';
import 'package:sensorium/widgets/sim_mode_panel.dart';
import 'package:sensorium/widgets/spot_weld_review_sheet.dart';
import 'package:sensorium/widgets/status_bar.dart';
import 'package:sensorium/widgets/transcript_panel.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// A markdown heading line; the last one in a streaming note is the
/// section being written.
final _lastHeading = RegExp(r'^#{1,6} (.+)$', multiLine: true);

/// Main workflow screen — vertically stacked for mobile.
class EncounterScreen extends StatefulWidget {
  final EncounterMode mode;
  final bool isDemo;

  /// Pre-seeds the note editor — the Update Note flow loads a saved
  /// encounter's note here so the clinician dictates changes against it.
  final String? initialNote;

  /// Pre-seeds a sim-mode transcript — the Code/Sim history entry reopens a
  /// saved sim here so its debrief can be viewed or (re)generated without
  /// re-transcribing.
  final String? initialSimTranscript;

  /// Pre-seeds the sim debrief feedback shown alongside a reopened sim.
  final String? initialSimFeedback;

  /// Reopens a conversation whose note was interrupted (the app was killed
  /// mid-generation): the saved transcript, verbatim, so the generation
  /// journal's key matches and the note resumes at its next turn
  /// (PLAN.md 16.5). With [resumeNoteType], generation starts on open.
  final String? initialTranscript;
  final NoteType? resumeNoteType;

  /// The note type to start on: the clinician's last choice, from
  /// SettingsService. Null when none was ever chosen, and then Generate
  /// asks for one instead of assuming follow-up.
  final NoteType? initialNoteType;

  /// Told when the clinician picks a note type, so the choice persists.
  final ValueChanged<NoteType>? onNoteTypeChanged;

  /// Stands in for the screen's own [ModelManager] in tests, so the resume
  /// auto-start can be driven without the Gemma plugin.
  @visibleForTesting
  final ModelManager? modelManagerOverride;

  /// Stands in for the screen's own [LlmService] in tests, so the paths that
  /// must load the model before generating can be driven without the Gemma
  /// plugin. Added 2026-10-06 for the spot-weld load defect.
  @visibleForTesting
  final LlmService? llmServiceOverride;

  /// Stands in for the screen's own [ConversationAsrService] in tests, so
  /// the order of freeing the speech models and loading Gemma can be seen
  /// without model files. Added 2026-12-11.
  @visibleForTesting
  final ConversationAsrService? conversationAsrOverride;

  /// Stands in for the screen's own [AudioCaptureService] in tests, so a
  /// recording can start and stop without a microphone. Added 2026-12-12.
  @visibleForTesting
  final AudioCaptureService? audioCaptureOverride;

  const EncounterScreen({
    super.key,
    required this.mode,
    this.isDemo = false,
    this.initialNote,
    this.initialSimTranscript,
    this.initialTranscript,
    this.resumeNoteType,
    this.initialNoteType,
    this.onNoteTypeChanged,
    this.initialSimFeedback,
    this.modelManagerOverride,
    this.llmServiceOverride,
    this.conversationAsrOverride,
    this.audioCaptureOverride,
  });

  @override
  State<EncounterScreen> createState() => _EncounterScreenState();
}

class _EncounterScreenState extends State<EncounterScreen> {
  late Encounter _encounter;

  // Services
  late final AudioCaptureService _audioCapture =
      widget.audioCaptureOverride ?? AudioCaptureService();
  late final ConversationAsrService _conversationAsr =
      widget.conversationAsrOverride ?? ConversationAsrService();
  final DictationAsrService _dictationAsr = DictationAsrService();
  final SimAsrService _simAsr = SimAsrService();
  final MdmNerService _mdmNer = MdmNerService();
  late final ModelManager _modelManager =
      widget.modelManagerOverride ?? ModelManager();

  /// The model-on-disk check started in initState. The resume auto-start
  /// waits for it: until it completes the status reads notDownloaded, and
  /// _generateNote would return with "LLM model not installed" (measured on
  /// the phone 2026-09-19: an interrupted note opened and generated nothing).
  Future<void> _modelChecked = Future<void>.value();
  late final LlmService _llmService;
  late final NoteGenerationService _noteGenService;
  final NoteService _noteService = NoteService();

  /// Incremental per-encounter debug log (JSONL sidecar). Every pipeline
  /// event is appended as it happens so crashed/unsaved sessions can still
  /// be debugged; the save button writes the consolidated bundle.
  late final PipelineCaptureLog _captureLog;

  /// Suspected number corruptions in the current note (see
  /// NumberConsistencyGuard). Surfaced as a review banner; never auto-applied.
  List<NumberFlag> _numberFlags = <NumberFlag>[];
  List<String> _sectionConflicts = <String>[];

  // Note-type selection for generation. Starts on the clinician's last
  // choice; null until one is made. There is no default type: a default of
  // follow-up generated an admission visit as a follow-up note (take12,
  // 2026-10-15).
  late NoteType? _noteType = widget.resumeNoteType ?? widget.initialNoteType;

  // Repaint cadence for streamed LLM output (note generation + sim debrief).
  // Neither is real-time, so coalescing paints to ~2x/second is smooth
  // without rebuilding the whole screen per token. (Direct dictation, which
  // IS real-time, streams through a different path.)
  static const Duration _streamPaintInterval = Duration(milliseconds: 500);

  // UI state
  bool _isGeneratingSimFeedback = false;
  bool _isSpotWelding = false;

  /// A Record press that has not yet started recording, or failed to. A
  /// second press meanwhile is ignored: it would start the microphone twice
  /// and, in sim mode, leave a run open that no stop ever closes.
  bool _startingRecording = false;

  /// Sim recordings and imports whose transcription has not ended, from the
  /// Record press or Import tap. Each loads whisper (1.65 GB) when it is
  /// transcribed, so Feedback, which loads Gemma, waits until none is open
  /// (SPEC "Memory choreography (sim mode)"). A count, not a flag: a second
  /// recording can start while the first is still being transcribed.
  int _simRunsOpen = 0;
  final Stopwatch _durationTimer = Stopwatch();
  Timer? _durationTick;
  final GlobalKey<NoteEditorState> _noteEditorKey = GlobalKey();
  // The conversation layout's note, which a generation streams into.
  final GlobalKey<NoteEditorState> _conversationNoteKey = GlobalKey();

  // While a note generates, the view follows the section being written,
  // until the clinician scrolls by hand; then it is left where they put it.
  bool _followNote = false;

  // Partial-hypothesis preview stream subscription (dictation only).
  StreamSubscription<String>? _partialSub;

  // Conversation transcript auto-scroll: keep the newest segment pinned to
  // the bottom as it grows, unless the clinician has scrolled up to read
  // earlier text (then we leave their position alone).
  final ScrollController _conversationScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _encounter = Encounter(mode: widget.mode);
    _llmService = widget.llmServiceOverride ?? LlmService(_modelManager);
    _noteGenService = NoteGenerationService(_llmService);
    _captureLog = PipelineCaptureLog(encounterId: _encounter.id);

    final seed = widget.initialNote;
    if (seed != null && seed.isNotEmpty) {
      _noteService.replaceNote(seed);
    }

    // Reopened sim: seed the transcript as a finalized segment (so
    // transcriptText / the Feedback button see it) and restore any saved
    // debrief. Lets a past sim's debrief be viewed or regenerated without
    // re-transcribing.
    final simSeed = widget.initialSimTranscript;
    if (simSeed != null && simSeed.isNotEmpty) {
      _encounter.segments.add(
        TranscriptionSegment(
            startTime: Duration.zero,
            endTime: Duration.zero,
            initialText: simSeed,
          )
          ..completeStream1()
          ..setFusedText(simSeed, 1)
          ..finalize(),
      );
      _encounter.simFeedback = widget.initialSimFeedback ?? '';
    }

    // Interrupted note: the transcript as one segment, verbatim, so
    // transcriptText is byte-identical to what was journaled.
    final resumeSeed = widget.initialTranscript;
    if (resumeSeed != null && resumeSeed.isNotEmpty) {
      _encounter.segments.add(
        TranscriptionSegment(
            startTime: Duration.zero,
            endTime: Duration.zero,
            initialText: resumeSeed,
          )
          ..completeStream1()
          ..setFusedText(resumeSeed, 1)
          ..finalize(),
      );
      final type = widget.resumeNoteType;
      if (type != null) {
        _noteType = type;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(
            _modelChecked.whenComplete(() {
              if (mounted) unawaited(_generateNote());
            }),
          );
        });
      }
    }

    if (!widget.isDemo) {
      _audioCapture.attachServices(
        conversationAsr: _conversationAsr,
        dictationAsr: _dictationAsr,
      );

      _conversationAsr.addListener(_onAsrUpdate);
      _dictationAsr.addListener(_onAsrUpdate);

      // Stream pipeline outputs to the debug log as they happen.
      _conversationAsr.onSegmentCaptured = (segment) {
        unawaited(_captureLog.log('asr_segment', segment.toJson()));
      };
      _dictationAsr.onUtteranceCaptured = (capture) {
        _encounter.dictationCaptures.add(capture);
        unawaited(_captureLog.log('dictation_utterance', capture.toJson()));
      };

      // Pre-warm ASR so first Record press is instant. Parakeet encoder
      // is ~650MB — loading during idle time is better than mid-user-action.
      switch (widget.mode) {
        case EncounterMode.conversation:
          unawaited(_conversationAsr.initialize());
        case EncounterMode.dictation:
          unawaited(_dictationAsr.initialize());
          _partialSub = _dictationAsr.partialTextStream.listen(
            _onDictationPartial,
          );
        case EncounterMode.sim:
          // No pre-warm: the 1.65GB whisper model loads at transcribe time
          // by design (memory choreography with Gemma, SPEC Stage 8).
          _simAsr.addListener(_onSimUpdate);
          _simAsr.onCaptured = (capture) {
            _encounter.simCaptures.add(capture);
            unawaited(_captureLog.log('sim_transcription', capture.toJson()));
          };
      }
    }
    _modelChecked = _modelManager.checkModelExists();
  }

  @override
  void dispose() {
    if (!widget.isDemo) {
      unawaited(_partialSub?.cancel());
      _partialSub = null;
      _conversationAsr.removeListener(_onAsrUpdate);
      _dictationAsr.removeListener(_onAsrUpdate);
      _simAsr.removeListener(_onSimUpdate);
      _audioCapture.dispose();
      _conversationAsr.dispose();
      _dictationAsr.dispose();
      _simAsr.dispose();
    }
    _durationTick?.cancel();
    _conversationScroll.dispose();
    _mdmNer.dispose();
    _llmService.dispose();
    super.dispose();
  }

  /// Whether the transcript list is scrolled to (or near) the bottom.
  /// Defaults to true before first layout so initial segments pin down.
  bool _conversationAtBottom() {
    if (!_conversationScroll.hasClients) return true;
    final pos = _conversationScroll.position;
    return pos.pixels >= pos.maxScrollExtent - 48;
  }

  void _scrollConversationToBottom() {
    if (!_conversationScroll.hasClients) return;
    _conversationScroll.jumpTo(_conversationScroll.position.maxScrollExtent);
  }

  void _onAsrUpdate() {
    if (!mounted) return;
    // Capture stick-to-bottom intent BEFORE the rebuild grows the list.
    final stickToBottom =
        _encounter.mode == EncounterMode.conversation &&
        _conversationAtBottom();
    setState(() {
      if (_encounter.mode == EncounterMode.conversation) {
        // Sync segments from ASR service
        _encounter.segments
          ..clear()
          ..addAll(_conversationAsr.segments);
      } else {
        final segment = _dictationAsr.consumeLastSegment();
        if (segment.isNotEmpty) {
          final editorState = _noteEditorKey.currentState;
          final prefix = _noteService.currentNote.isNotEmpty ? ' ' : '';
          if (editorState != null) {
            editorState.commitTentative('$prefix$segment');
          } else {
            _noteService.setNote(
              '${_noteService.currentNote}$prefix$segment',
            );
          }
        }
      }
    });
    // After the rebuilt (taller) list lays out, re-pin to the bottom so the
    // newest transcript stays visible — unless the clinician had scrolled up.
    if (stickToBottom) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollConversationToBottom();
      });
    }
  }

  /// Called when MedASR emits a preview of the in-flight utterance.
  /// Empty string means "clear the current preview" (from clearPreview).
  void _onDictationPartial(String text) {
    if (!mounted) return;
    final editorState = _noteEditorKey.currentState;
    if (editorState == null) return;
    if (editorState.isUserEditing) return;

    if (text.isEmpty) {
      editorState.clearTentative();
      return;
    }
    final prefix = _noteService.currentNote.isNotEmpty ? ' ' : '';
    editorState.setTentative('$prefix$text');
  }

  /// Called when the note editor gains or loses focus. On focus gain
  /// (user wants to edit), cancel any in-flight preview so the editor
  /// doesn't fight the user's cursor.
  void _onNoteEditorFocus(bool focused) {
    if (focused) {
      _dictationAsr.clearPreview();
    }
  }

  Future<void> _toggleRecording() async {
    if (widget.isDemo) {
      if (_encounter.isRecording) {
        // Stop demo recording
        setState(() => _encounter.isRecording = false);
      } else {
        // Start demo: populate fixture data immediately
        setState(() {
          _encounter.isRecording = false;
          switch (_encounter.mode) {
            case EncounterMode.conversation:
              const text = DemoFixtures.conversationTranscript;
              final seg =
                  TranscriptionSegment(
                      startTime: Duration.zero,
                      endTime: const Duration(minutes: 10),
                      initialText: text,
                    )
                    ..completeStream1()
                    ..setFusedText(text, 1)
                    ..finalize();
              _encounter.segments
                ..clear()
                ..add(seg);
            case EncounterMode.dictation:
              _noteService.replaceNote(DemoFixtures.dictationNote);
            case EncounterMode.sim:
              _setSimDemoFixtures();
          }
        });
      }
      return;
    }

    if (_encounter.isRecording) {
      await _audioCapture.stopRecording();
      _durationTimer.stop();
      _durationTick?.cancel();
      if (_encounter.mode == EncounterMode.sim) {
        setState(() => _encounter.isRecording = false);
        final audio = _audioCapture.takeSimRecording();
        if (audio == null) {
          _simRunsOpen--;
          return;
        }
        unawaited(
          _runSimTranscription(
            audio,
            source: 'recording',
          ).whenComplete(() => _simRunsOpen--),
        );
        return;
      }
      // Offline diarization intentionally not invoked — UI now colors by
      // VAD-segment index, not by speaker ID. Diarization code remains in
      // place for future use (e.g., if we want to prefix transcript with
      // speaker tags before feeding Gemma) but is inert for now.
      setState(() => _encounter.isRecording = false);
    } else {
      if (_startingRecording) return;
      _startingRecording = true;
      // Sim: the run opens with the press, before Gemma is closed, so a
      // Feedback tap during the close cannot load Gemma back. It stays open
      // until this recording is transcribed, or closes below if recording
      // does not start.
      final sim = _encounter.mode == EncounterMode.sim;
      if (sim) _simRunsOpen++;
      try {
        // Single source of truth: initState kicks off initialize(); we
        // await the cached future here. Returns immediately if pre-warm
        // already finished, waits if user hit Record before pre-warm
        // completed, or retries if the previous attempt failed.
        if (_encounter.mode == EncounterMode.conversation) {
          if (!await _freeGemmaForSpeech()) return;
          final ok = await _conversationAsr.initialize();
          if (!ok && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'ASR init failed: '
                  '${_conversationAsr.statusMessage}',
                ),
              ),
            );
            return;
          }
        } else if (sim) {
          if (!await _freeGemmaForSpeech()) return;
          final available = await AsrModelPaths.checkAvailability();
          if (available['whisper-large-v3-q8'] != true) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Whisper model not installed. Go to Settings.',
                  ),
                ),
              );
            }
            return;
          }
        } else {
          final ok = await _dictationAsr.initialize();
          if (!ok && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Dictation ASR init failed')),
            );
            return;
          }
        }

        await _audioCapture.startRecording(_encounter.mode);
        _durationTimer.start();
        _durationTick = Timer.periodic(
          const Duration(seconds: 1),
          (_) {
            if (!mounted) return;
            setState(() {});
          },
        );
        setState(() => _encounter.isRecording = true);
      } on Exception catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to start recording: $e')),
          );
        }
      } finally {
        _startingRecording = false;
        if (sim && !_encounter.isRecording) _simRunsOpen--;
      }
    }
  }

  /// Frees the conversation speech models before Gemma loads or writes, and
  /// keeps them while recording, which needs them: in conversation mode
  /// Generate and Edit note refuse first ([_recordingHoldsSpeechModels]), so
  /// that is dictation mode's Edit note. The next Record press loads them
  /// again (its initialize call). With Parakeet unified, MedASR
  /// and Qwen3-ASR resident beside Gemma, the Pixel 7 (8 GB) ran out of
  /// memory and swap, Android killed 54 processes and Gemma ran about 9x
  /// slower; freed first, a follow-up note took 175 s with 2.9 GB to spare
  /// (2026-12-10, ossicles harness/phone/pixel7_note_*). The same rule as
  /// sim mode's whisper worker (SPEC "Memory choreography").
  Future<void> _freeSpeechModelsForGemma() async {
    if (_encounter.isRecording) return;
    await _conversationAsr.releaseModels();
  }

  /// Closes Gemma before Record loads the conversation speech models again,
  /// and before a sim recording or import that whisper (1.65 GB) will
  /// transcribe. After a note, Gemma held 4.35 GB on a Pixel 7, and loading
  /// the three conversation models beside it made Android kill 49 processes
  /// in 3 s, Scarab and the camera among them (2026-12-12, ossicles
  /// harness/phone/pixel7_note_free_again_*). The next Generate, Edit note
  /// or Feedback loads Gemma again. False, and nothing loaded, while a note,
  /// an edit or a debrief is under way, its Gemma load included: closing
  /// Gemma would end it, and loading beside it runs the phone out of memory.
  /// [action] names the button in the refusal.
  Future<bool> _freeGemmaForSpeech({String action = 'Record'}) async {
    final writing =
        _encounter.isGeneratingNote ||
        _isSpotWelding ||
        _isGeneratingSimFeedback;
    if (!writing && await _llmService.unloadModel()) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            writing || _llmService.isGenerating
                ? 'Gemma is still writing. $action when it has finished.'
                : 'Could not close Gemma to free memory: '
                      '${_llmService.debugInfo}',
          ),
        ),
      );
    }
    return false;
  }

  /// True, with a message, while a conversation is recording or Record is
  /// still loading the speech models (from the press on). Gemma would load
  /// beside them, and they cannot be freed while recording needs them:
  /// kept beside Gemma, a Pixel 7 (8 GB) ran out of memory and swap and
  /// Android killed 54 processes (2026-12-10, ossicles
  /// harness/phone/pixel7_note_*). [action] says what waits.
  bool _recordingHoldsSpeechModels(String action) {
    if (_encounter.mode != EncounterMode.conversation) return false;
    if (!_encounter.isRecording && !_startingRecording) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Stop recording before $action.')),
    );
    return true;
  }

  Future<void> _generateNote() async {
    if (_recordingHoldsSpeechModels('writing the note')) return;
    final noteType = _noteType;
    if (noteType == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Choose a note type before generating.'),
          ),
        );
      }
      return;
    }
    if (_modelManager.status == ModelStatus.notDownloaded ||
        _modelManager.status == ModelStatus.error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('LLM model not installed. Go to Settings.'),
          ),
        );
      }
      return;
    }

    setState(() {
      _encounter.isGeneratingNote = true;
      _numberFlags = <NumberFlag>[];
      _sectionConflicts = <String>[];
    });
    // The flag is cleared however the note ends. An error used to leave it
    // set, the Generate button busy for good; Record now also reads it
    // (_freeGemmaForSpeech), so it would have refused to record as well.
    try {
      await _writeNote(noteType);
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Note failed: $e')),
        );
      }
    } finally {
      if (mounted && _encounter.isGeneratingNote) {
        setState(() => _encounter.isGeneratingNote = false);
      }
    }
  }

  /// The note, from freeing the speech models to the rendered text;
  /// [_generateNote] holds the busy flag around it.
  Future<void> _writeNote(NoteType noteType) async {
    // Tapping Generate is an explicit "show me the note", so scroll to it once
    // regardless of where the list happens to be sitting. The per-token
    // follow below is conditional on stick-to-bottom (so reading back through
    // the transcript is not interrupted), which would otherwise leave the
    // note writing itself off-screen whenever the view was scrolled up.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollConversationToBottom();
    });
    _followNote = true;

    await _freeSpeechModelsForGemma();

    // Auto-load model if downloaded but not yet loaded
    if (_modelManager.status == ModelStatus.downloaded) {
      try {
        await _modelManager.downloadModel(); // re-activates if needed
      } on Exception catch (e) {
        debugPrint('Model activate: $e');
      }
      final loaded = await _llmService.loadDefaultModel();
      if (!loaded && mounted) {
        setState(() => _encounter.isGeneratingNote = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to load LLM model.')),
        );
        return;
      }
    }

    final transcript = _encounter.transcriptText;
    final existingNote = _noteService.currentNote;
    final previousNote = existingNote.trim().isEmpty ? null : existingNote;

    // The transcript goes to disk before the first turn, so a note the
    // system kills mid-way can be found in the encounter list and resumed
    // from its journal (PLAN.md 16.5). The Save button overwrites this
    // bundle later with the note in it.
    try {
      await _noteService.saveEncounter(_encounter);
    } on Exception catch (e) {
      debugPrint('pre-generation save failed: $e');
    }

    // NoteGenerationService runs every note type through the multipass
    // conversation, then LLM-merges with previousNote if given.
    // Intermediate stages run silently; we stream only the FINAL stage.
    //
    // The model writes the sections in its own order (an admission note's
    // Reason for Admission is the last turn). Each paint shows the partial
    // note in display order, so every section streams into the place it
    // will keep, and the view follows the one being written. Painting it in
    // generation order put Reason for Admission at the bottom, then the
    // final reorder left the view on Physical Exam and Data (Grey,
    // 2026-10-21, take 14).
    final order = (await NoteTypeSpec.load(noteType)).displayOrder;
    final buffer = StringBuffer();
    var lastPaint = DateTime.now();
    await _noteGenService
        .generateFromTranscript(
          transcript,
          previousNote: previousNote,
          noteType: noteType,
        )
        .forEach((token) {
          buffer.write(token);
          // Coalesce paints to ~2x/second; the final note is flushed after
          // the loop. replaceNote() notifies the editor, so throttle it too.
          final now = DateTime.now();
          if (now.difference(lastPaint) >= _streamPaintInterval) {
            lastPaint = now;
            final partial = buffer.toString();
            _noteService.replaceNote(renderNote(partial, order: order));
            if (mounted) setState(() {});
            final writing = _lastHeading.allMatches(partial).lastOrNull;
            if (_followNote && writing != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _followNote) {
                  _conversationNoteKey.currentState?.revealSection(
                    writing.group(1)!.trim(),
                  );
                }
              });
            }
          }
        });

    // Multipass (every note type) hands over the assembled note: each
    // turn already trimmed, headings placed. The token buffer is only the
    // note on the single-call paths.
    final assembled = _noteGenService.finalNote;
    var finalNote = assembled ?? buffer.toString();
    if (assembled == null && _llmService.repetitionDetected) {
      finalNote = LlmService.trimRepetition(finalNote);
    }

    // Deterministic duplicate-section guard: an identical later copy of a
    // section is dropped (lossless); a repeated heading with DIFFERENT
    // content is never touched — it is flagged for the clinician instead.
    final dedup = SectionDedupGuard.apply(finalNote);
    if (dedup.changed || dedup.conflicts.isNotEmpty) {
      finalNote = dedup.note;
      unawaited(
        _captureLog.log('section_dedup', {
          'collapsed': dedup.collapsed,
          'conflicts': dedup.conflicts,
        }),
      );
    }
    // Structure is rendered, not prompted. Section order could not be moved
    // by any prompt intervention (five were measured, all 0%); this pass
    // takes it to 100% and removes empty labels, placeholder-only lines and
    // duplicate lines. It only ever DELETES contentless text or moves whole
    // sections -- clinical sentences are never reworded.
    final rendered = renderNote(finalNote, order: order);
    if (rendered != finalNote) {
      unawaited(
        _captureLog.log('note_render', {
          'charsBefore': finalNote.length,
          'charsAfter': rendered.length,
        }),
      );
      finalNote = rendered;
    }

    _noteService.replaceNote(finalNote);
    // The note is done: show it from its first section.
    if (_followNote) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _conversationNoteKey.currentState?.revealTop();
      });
    }
    _followNote = false;

    // Post-generation safety check: flag any numbers that look like the
    // GPU digit-duplication corruption (e.g. a dose stated as 10x/100x).
    final flags = <NumberFlag>[
      ...NumberConsistencyGuard.check(transcript, finalNote),
      // Numbers the transcript never states, in digits or words.
      ...NumberConsistencyGuard.untraceable(transcript, finalNote),
    ];

    // A denial of self-harm the conversation never raised. Expected empty:
    // 0 of 80 generated notes carried one (2026-10-04, read by hand). It
    // flags and never edits, like the number guard, because the clinician
    // signs the note.
    final riskFlags = RiskDenialGuard.check(
      note: finalNote,
      transcript: transcript,
    );

    // Attach the trimmed note + flags to the generation capture and keep
    // it on the encounter so save persists the whole run for debugging.
    final capture = _noteGenService.lastCapture;
    if (capture != null) {
      capture
        ..finalNote = finalNote
        ..numberFlags = flags
        ..riskDenialFlags = riskFlags;
      _encounter.noteGenCaptures.add(capture);
      unawaited(_captureLog.log('note_generation', capture.toJson()));
    }

    if (mounted) {
      setState(() {
        _encounter.isGeneratingNote = false;
        _numberFlags = flags;
        _sectionConflicts = dedup.conflicts;
      });
      if (dedup.changed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Removed an identical duplicate of: '
              '${dedup.collapsed.join(", ")}',
            ),
          ),
        );
      }
    }
  }

  Future<void> _analyzeMdm() async {
    if (_noteService.currentNote.isEmpty) return;

    setState(() => _encounter.isAnalyzingMdm = true);

    try {
      // Wait for the frame to actually paint before blocking the thread
      final completer = Completer<void>();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        completer.complete();
      });
      await completer.future;

      if (!_mdmNer.isInitialized) {
        final ok = await _mdmNer.initialize();
        if (!ok) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'MDM NER init failed: '
                  '${_mdmNer.statusMessage}',
                ),
              ),
            );
          }
          return;
        }
      }

      final analyzedNote = _noteService.currentNote;
      final mdmTimer = Stopwatch()..start();
      final result = await _mdmNer.analyzeNote(analyzedNote);

      // Persist the full analysis (all entities/spans/levels, plus the
      // exact note text analyzed) with the encounter for debugging.
      if (result != null) {
        final capture = MdmAnalysisCapture(
          analyzedNote: analyzedNote,
          result: result,
          durationMs: mdmTimer.elapsedMilliseconds,
        );
        _encounter.mdmCaptures.add(capture);
        unawaited(_captureLog.log('mdm_analysis', capture.toJson()));
      }

      if (mounted) {
        setState(() => _encounter.mdmResult = result);
      }
    } finally {
      if (mounted) {
        setState(() => _encounter.isAnalyzingMdm = false);
      } else {
        _encounter.isAnalyzingMdm = false;
      }
    }
  }

  Future<void> _saveEncounter() async {
    _encounter.note = _noteService.currentNote;
    final path = await _noteService.saveEncounter(_encounter);
    // The note is on disk; its generation journal has done its job.
    await _noteGenService.discardJournal();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved to $path')),
      );
    }
  }

  Future<void> _showMdmBottomSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SizedBox(
        height: 300,
        child: Column(
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: MdmPanel(
                result: _encounter.mdmResult,
                isAnalyzing: _encounter.isAnalyzingMdm,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isConversation = _encounter.mode == EncounterMode.conversation;
    final isSim = _encounter.mode == EncounterMode.sim;

    return Scaffold(
      appBar: AppBar(
        title: Text(switch (_encounter.mode) {
          EncounterMode.conversation => 'Conversation',
          EncounterMode.dictation => 'Dictation',
          EncounterMode.sim => 'Code/Sim',
        }),
        actions: [
          if (isConversation) _buildNoteTypeMenu(),
        ],
      ),
      body: Column(
        children: [
          // Demo mode banner
          if (widget.isDemo)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              color: Theme.of(context).sensorium.warningContainer,
              child: Text(
                'DEMO MODE',
                style: TextStyle(
                  color: Theme.of(context).sensorium.onWarningContainer,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
                textAlign: TextAlign.center,
              ),
            ),

          // Control bar — all controls in one row
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 6,
            ),
            child: Row(
              children: [
                // Record/Stop button
                FilledButton.icon(
                  onPressed: _toggleRecording,
                  icon: Icon(
                    _encounter.isRecording
                        ? Icons.stop
                        : Icons.fiber_manual_record,
                    size: 18,
                  ),
                  label: Text(
                    _encounter.isRecording ? 'Stop' : 'Rec',
                    style: const TextStyle(fontSize: 13),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: _encounter.isRecording
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).sensorium.success,
                    foregroundColor: _encounter.isRecording
                        ? Theme.of(context).colorScheme.onError
                        : Theme.of(context).sensorium.onSuccess,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    minimumSize: Size.zero,
                  ),
                ),

                if (isSim) ...[
                  const SizedBox(width: 8),
                  _pipelineButton(
                    label: 'Feedback',
                    icon: Icons.school,
                    isActive: _isGeneratingSimFeedback,
                    onPressed: _generateSimFeedback,
                  ),
                  _pipelineButton(
                    label: 'Import WAV',
                    icon: Icons.upload_file,
                    isActive:
                        _simAsr.status == SimAsrStatus.transcribing ||
                        _simAsr.status == SimAsrStatus.loadingModel ||
                        _simAsr.status == SimAsrStatus.compacting,
                    onPressed: () => unawaited(_importSimAudio()),
                  ),
                ],

                const Spacer(),

                // Pipeline actions
                if (isConversation)
                  _pipelineButton(
                    label: 'Generate',
                    icon: Icons.auto_awesome,
                    isActive: _encounter.isGeneratingNote,
                    onPressed: _generateNote,
                  ),
                if (!isSim)
                  _pipelineButton(
                    label: 'MDM',
                    icon: Icons.analytics,
                    isActive: _encounter.isAnalyzingMdm,
                    onPressed: _analyzeMdm,
                  ),
                if (!isSim)
                  _pipelineButton(
                    label: 'Edit note',
                    icon: Icons.edit_note,
                    isActive: _isSpotWelding,
                    onPressed: () => unawaited(_spotWeldEdit()),
                  ),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.save, size: 20),
                  tooltip: 'Save',
                  visualDensity: VisualDensity.compact,
                  onPressed: _saveEncounter,
                ),
              ],
            ),
          ),

          const Divider(height: 1),

          // Single scrollable output area
          Expanded(
            child: switch (_encounter.mode) {
              EncounterMode.conversation => _buildConversationLayout(),
              EncounterMode.dictation => _buildDictationLayout(),
              EncounterMode.sim => _buildSimLayout(),
            },
          ),

          // Status bar (bottom, fixed)
          StatusBar(
            mdmResult: _encounter.mdmResult,
            isAnalyzingMdm: _encounter.isAnalyzingMdm,
            duration: _durationTimer.elapsed,
            isRecording: _encounter.isRecording,
            onTap: _encounter.mdmResult != null ? _showMdmBottomSheet : null,
          ),
        ],
      ),
    );
  }

  // --- Sim mode (SPEC Stage 8) ---

  void _onSimUpdate() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _runSimTranscription(
    Float32List audio, {
    required String source,
  }) async {
    try {
      // The ~RTF-0.9 native run must survive screen-off; keep the screen
      // awake for its duration (SPEC Stage 8 / plan risk item).
      await WakelockPlus.enable();
      final transcript = await _simAsr.transcribe(audio, source: source);
      if (transcript.isNotEmpty) {
        final seg =
            TranscriptionSegment(
                startTime: Duration.zero,
                endTime: Duration(
                  milliseconds: (audio.length / 16).round(),
                ),
                initialText: transcript,
              )
              ..completeStream1()
              ..setFusedText(transcript, 1)
              ..finalize();
        _encounter.segments
          ..clear()
          ..add(seg);
      }
      if (mounted) setState(() {});
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Transcription failed: $e')),
        );
      }
    } finally {
      await WakelockPlus.disable();
    }
  }

  Future<void> _importSimAudio() async {
    if (_encounter.isRecording || _simAsr.status == SimAsrStatus.transcribing) {
      return;
    }
    // The run opens before Gemma is closed and the file is picked; see
    // [_simRunsOpen].
    _simRunsOpen++;
    try {
      if (!await _freeGemmaForSpeech(action: 'Import')) return;
      final picked = await FilePicker.platform.pickFiles();
      final path = picked?.files.single.path;
      if (path == null) return;
      final audio = WavReader.read16kMonoPcm(
        await File(path).readAsBytes(),
      );
      await _runSimTranscription(audio, source: 'import');
    } on WavFormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    } finally {
      _simRunsOpen--;
    }
  }

  Future<void> _generateSimFeedback() async {
    // Gemma waits for whisper: a recording or import still open will load
    // whisper (1.65 GB) to transcribe it (SPEC "Memory choreography (sim
    // mode)"). This replaces a check on the transcriber's own status, which
    // missed its first stage (compacting) and the moments before it starts.
    if (_simRunsOpen > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for the transcript before asking for feedback.'),
        ),
      );
      return;
    }
    final transcript = widget.isDemo
        ? _encounter.transcriptText
        : (_simAsr.transcript.isNotEmpty
              ? _simAsr.transcript
              : _encounter.transcriptText);
    if (transcript.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Transcribe a sim first.')),
      );
      return;
    }
    if (_modelManager.status == ModelStatus.notDownloaded ||
        _modelManager.status == ModelStatus.error) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('LLM model not installed. Go to Settings.'),
        ),
      );
      return;
    }

    setState(() {
      _isGeneratingSimFeedback = true;
      _encounter.simFeedback = '';
    });

    final prompt = ClinicalPrompts.simDebrief(transcript);
    // The busy flag is cleared however the debrief ends, its Gemma load
    // included: Record and Import read it (_freeGemmaForSpeech), so a flag
    // left set by a failed load would stop them for good.
    try {
      // Gemma is lazily loaded (memory choreography — the whisper worker is
      // freed first, so we do NOT preload the LLM at sim-screen init).
      // Ensure the model is resident before streaming: generateStream
      // silently no-ops when _model is null, which otherwise looks like
      // "nothing happened" when Feedback is tapped. Mirrors the
      // note-generation path.
      if (_modelManager.status == ModelStatus.downloaded) {
        try {
          await _modelManager.downloadModel(); // re-activates if needed
        } on Exception catch (e) {
          debugPrint('Model activate: $e');
        }
        final loaded = await _llmService.loadDefaultModel();
        if (!loaded) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Failed to load LLM model.')),
            );
          }
          return;
        }
      }

      // Whisper worker is guaranteed disposed here: no run is open (checked
      // at the top), and SimAsrService disposes it at the end of every run.
      //
      // Coalesce paints to ~2x/second instead of setState-per-token. The
      // debrief is not real-time, and a per-token setState rebuilds the
      // whole screen (including the long transcript SelectableText) dozens
      // of times a second, janking the UI thread while Gemma streams over a
      // main-isolate EventChannel. Tokens still accumulate at full speed;
      // only the repaint cadence is throttled.
      var lastPaint = DateTime.now();
      await for (final token in _llmService.generateStream(prompt)) {
        if (!mounted) return;
        _encounter.simFeedback += token;
        final now = DateTime.now();
        if (now.difference(lastPaint) >= _streamPaintInterval) {
          lastPaint = now;
          setState(() {});
        }
      }
      if (mounted) setState(() {}); // paint the final (post-throttle) tokens
      unawaited(
        _captureLog.log('sim_feedback', {
          'prompt': prompt,
          'feedback': _encounter.simFeedback,
        }),
      );
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Feedback generation failed: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isGeneratingSimFeedback = false);
      }
    }
  }

  /// Spot-weld flow (SPEC Stage 7): type discrete changes, Gemma applies
  /// them, the clinician reviews each hunk with scanner findings before
  /// anything touches the note.
  Future<void> _spotWeldEdit() async {
    if (_recordingHoldsSpeechModels('editing the note')) return;
    final prior = _noteService.currentNote.trim();
    if (prior.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No note to edit yet.')),
      );
      return;
    }
    if (_modelManager.status == ModelStatus.notDownloaded ||
        _modelManager.status == ModelStatus.error) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('LLM model not installed. Go to Settings.'),
        ),
      );
      return;
    }

    final controller = TextEditingController();
    final dictation = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Dictate changes'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText:
                'e.g. Increase miralax to BID, change Zosyn to '
                'meropenem, need to speak to ID',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    if (dictation == null || dictation.isEmpty || !mounted) return;

    setState(() => _isSpotWelding = true);
    try {
      // The model must be resident before generate() is called. It returns
      // '' when _model is null (llm_service.dart:466), SpotWeldService then
      // reports isNoop, and the user is told "No changes were produced - try
      // rephrasing" when the real cause is that nothing was ever loaded and
      // rephrasing cannot help. The note-generation and sim-feedback paths
      // both load first; this one never did, so Edit note on a fresh app
      // launch silently did nothing. Found 2026-10-06 while setting up the
      // 9.6 on-device smoke test, which could not have passed.
      await _freeSpeechModelsForGemma();
      if (_modelManager.status == ModelStatus.downloaded) {
        try {
          await _modelManager.downloadModel(); // re-activates if needed
        } on Exception catch (e) {
          debugPrint('Model activate: $e');
        }
        if (!await _llmService.loadDefaultModel()) {
          if (mounted) {
            setState(() => _isSpotWelding = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Failed to load LLM model.')),
            );
          }
          return;
        }
      }
      final service = SpotWeldService(generator: _llmService.generate);
      final result = await service.applyDictationEdit(
        priorNote: prior,
        dictation: dictation,
      );
      if (!mounted) return;
      if (result.isNoop) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No changes were produced — try rephrasing.'),
          ),
        );
        return;
      }
      final applied = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        builder: (_) => SpotWeldReviewSheet(result: result),
      );
      if (applied != null && mounted) {
        _noteService.setNote(applied);
        unawaited(
          _captureLog.log('spot_weld', {
            'dictation': dictation,
            'editedNote': result.editedNote,
            'appliedNote': applied,
            'findings': [
              for (final f in result.findings)
                {
                  'type': f.type,
                  'severity': f.severity,
                  'message': f.message,
                },
            ],
          }),
        );
      }
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Edit failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSpotWelding = false);
    }
  }

  void _setSimDemoFixtures() {
    const text = DemoFixtures.simTranscript;
    final seg =
        TranscriptionSegment(
            startTime: Duration.zero,
            endTime: const Duration(minutes: 10),
            initialText: text,
          )
          ..completeStream1()
          ..setFusedText(text, 1)
          ..finalize();
    _encounter.segments
      ..clear()
      ..add(seg);
    _encounter.simFeedback = DemoFixtures.simFeedback;
  }

  Widget _buildSimLayout() {
    final transcript = widget.isDemo
        ? _encounter.transcriptText
        : (_simAsr.transcript.isNotEmpty
              ? _simAsr.transcript
              : _encounter.transcriptText);
    return SimModePanel(
      status: widget.isDemo ? SimAsrStatus.idle : _simAsr.status,
      progressFraction: _simAsr.progressFraction,
      segmentsDone: _simAsr.segmentsDone,
      errorMessage: _simAsr.errorMessage,
      transcript: transcript,
      feedback: _encounter.simFeedback,
      isGeneratingFeedback: _isGeneratingSimFeedback,
      onCancel: _simAsr.cancel,
    );
  }

  Widget _pipelineButton({
    required String label,
    required IconData icon,
    required bool isActive,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      onPressed: isActive ? null : onPressed,
      // When active, show a spinner in place of the icon so a tap that
      // kicks off slow work (e.g. Gemma debrief) is visibly acknowledged.
      icon: isActive
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon, size: 20),
      tooltip: label,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  /// Short labels for each note type. Shown in the AppBar chip and menu.
  static const Map<NoteType, String> _noteTypeLabels = {
    NoteType.outpatientFollowup: 'Follow-up',
    NoteType.outpatientInitial: 'New patient',
    NoteType.erInitial: 'ED',
    NoteType.admissionHp: 'Admission H&P',
    NoteType.inpatientSoap: 'Inpatient SOAP',
    NoteType.consultSpecialty: 'Consult',
  };

  Widget _buildNoteTypeMenu() {
    return PopupMenuButton<NoteType>(
      tooltip: 'Note type for generation',
      initialValue: _noteType,
      onSelected: (type) {
        setState(() => _noteType = type);
        widget.onNoteTypeChanged?.call(type);
      },
      itemBuilder: (_) => NoteType.values
          .map(
            (t) => PopupMenuItem<NoteType>(
              value: t,
              child: Row(
                children: [
                  Icon(
                    t == _noteType
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(_noteTypeLabels[t] ?? t.name),
                ],
              ),
            ),
          )
          .toList(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Text(
              _noteType == null
                  ? 'Note type'
                  : _noteTypeLabels[_noteType] ?? _noteType!.name,
              style: const TextStyle(fontSize: 14),
            ),
            const Icon(Icons.arrow_drop_down, size: 20),
          ],
        ),
      ),
    );
  }

  /// Build transcript segment widgets.
  ///
  /// **Speaker attribution is intentionally NOT displayed** as of 2026-04-20.
  /// TitanNet-based diarization ran at ~80% accuracy on conversational
  /// medical audio — not reliable enough to label in a clinical context,
  /// and speaker IDs never reach the note-generation pipeline anyway.
  /// Instead, we alternate colors per VAD segment. This honestly shows
  /// turn-taking (a new segment = silence gap detected) without claiming
  /// speaker identity.
  List<Widget> _buildSegmentWidgets() {
    final widgets = <Widget>[];
    for (var i = 0; i < _encounter.segments.length; i++) {
      final segment = _encounter.segments[i];
      final text = segment.displayText;
      if (text.isEmpty) continue;

      final color = alternatingSegmentColor(context, i);
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: color.withValues(alpha: 0.9),
            ),
          ),
        ),
      );
    }
    return widgets;
  }

  /// Conversation layout: single scrollable area with transcript + note.
  Widget _buildConversationLayout() {
    // A drag during generation hands the view back to the clinician.
    return NotificationListener<UserScrollNotification>(
      onNotification: (_) {
        if (_encounter.isGeneratingNote) _followNote = false;
        return false;
      },
      child: _conversationList(),
    );
  }

  Widget _conversationList() {
    return ListView(
      controller: _conversationScroll,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      children: [
        // Transcript
        if (_encounter.segments.isEmpty)
          Text(
            'Transcript will appear here...',
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          )
        else
          ..._buildSegmentWidgets(),

        // Divider between transcript and note
        if (_noteService.currentNote.isNotEmpty || _encounter.isGeneratingNote)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1),
          ),

        // Number-corruption review banner (if any suspected).
        _buildNumberWarning(),
        _buildSectionConflictWarning(),

        // Note editor. shrinkWrap: the note lays out at full content
        // height and this ListView owns all scrolling — a fixed-height
        // box with internal scrolling was a nested-scroll trap (couldn't
        // reach the rest of the note; 2026-07-20 demo feedback).
        if (_noteService.currentNote.isNotEmpty || _encounter.isGeneratingNote)
          ListenableBuilder(
            listenable: _noteService,
            builder: (context, _) => NoteEditor(
              key: _conversationNoteKey,
              shrinkWrap: true,
              initialText: _noteService.currentNote,
              isGenerating: _encounter.isGeneratingNote,
              canUndo: _noteService.canUndo,
              onChanged: _noteService.setNote,
              onUndo: _noteService.undo,
            ),
          ),
      ],
    );
  }

  /// A review banner for sections that appear more than once with differing
  /// content. Advisory only — the guard never merges or drops unequal
  /// sections; the clinician reconciles them in the editor.
  Widget _buildSectionConflictWarning() {
    if (_sectionConflicts.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).sensorium.warningContainer,
        border: Border.all(color: Theme.of(context).sensorium.warning),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.copy_all,
            color: Theme.of(context).sensorium.onWarningContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Appears twice with different content — please reconcile: '
              '${_sectionConflicts.join(", ")}',
              style: TextStyle(
                color: Theme.of(context).sensorium.onWarningContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A review banner listing numbers that look like the GPU digit-duplication
  /// corruption. Advisory only — the clinician decides; nothing is auto-edited.
  Widget _buildNumberWarning() {
    if (_numberFlags.isEmpty) return const SizedBox.shrink();
    final items = _numberFlags
        .map(
          (f) => f.kind == NumberFlagKind.untraceable
              ? '${f.noteValue} (not in the transcript)'
              : '${f.noteValue} (likely ${f.suggested})',
        )
        .join(', ');
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).sensorium.warningContainer,
        border: Border.all(color: Theme.of(context).sensorium.warning),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: Theme.of(context).sensorium.onWarningContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Check these numbers against the transcript',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).sensorium.onWarningContainer,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  items,
                  style: TextStyle(
                    color: Theme.of(context).sensorium.onWarningContainer,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Dictation layout: note editor (with number-review banner above).
  Widget _buildDictationLayout() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Column(
        children: [
          _buildNumberWarning(),
          _buildSectionConflictWarning(),
          Expanded(
            child: ListenableBuilder(
              listenable: _noteService,
              builder: (context, _) => NoteEditor(
                key: _noteEditorKey,
                initialText: _noteService.currentNote,
                canUndo: _noteService.canUndo,
                onChanged: _noteService.setNote,
                onUndo: _noteService.undo,
                onFocusChanged: _onNoteEditorFocus,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
