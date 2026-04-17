import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sensorium/data/demo_fixtures.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/transcription_segment.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/audio/audio_capture_service.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/ner/mdm_ner_service.dart';
import 'package:sensorium/services/note/note_merger.dart';
import 'package:sensorium/services/note/note_service.dart';
import 'package:sensorium/widgets/mdm_panel.dart';
import 'package:sensorium/widgets/note_editor.dart';
import 'package:sensorium/widgets/status_bar.dart';
import 'package:sensorium/widgets/transcript_panel.dart';

/// Main workflow screen — vertically stacked for mobile.
class EncounterScreen extends StatefulWidget {
  final EncounterMode mode;
  final bool isDemo;

  const EncounterScreen({super.key, required this.mode, this.isDemo = false});

  @override
  State<EncounterScreen> createState() => _EncounterScreenState();
}

class _EncounterScreenState extends State<EncounterScreen> {
  late Encounter _encounter;

  // Services
  final AudioCaptureService _audioCapture = AudioCaptureService();
  final ConversationAsrService _conversationAsr = ConversationAsrService();
  final DictationAsrService _dictationAsr = DictationAsrService();
  final MdmNerService _mdmNer = MdmNerService();
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService;
  final NoteService _noteService = NoteService();

  // UI state
  final Stopwatch _durationTimer = Stopwatch();
  Timer? _durationTick;
  final GlobalKey<NoteEditorState> _noteEditorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _encounter = Encounter(mode: widget.mode);
    _llmService = LlmService(_modelManager);

    if (!widget.isDemo) {
      _audioCapture.attachServices(
        conversationAsr: _conversationAsr,
        dictationAsr: _dictationAsr,
      );

      _conversationAsr.addListener(_onAsrUpdate);
      _dictationAsr.addListener(_onAsrUpdate);
    }
    unawaited(_modelManager.checkModelExists());
  }

  @override
  void dispose() {
    if (!widget.isDemo) {
      _conversationAsr.removeListener(_onAsrUpdate);
      _dictationAsr.removeListener(_onAsrUpdate);
      _audioCapture.dispose();
      _conversationAsr.dispose();
      _dictationAsr.dispose();
    }
    _durationTick?.cancel();
    _mdmNer.dispose();
    _llmService.dispose();
    super.dispose();
  }

  void _onAsrUpdate() {
    if (!mounted) return;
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
          final prefix =
              _noteService.currentNote.isNotEmpty ? ' ' : '';
          if (editorState != null) {
            editorState.insertAtCursor('$prefix$segment');
          } else {
            _noteService.setNote(
              '${_noteService.currentNote}$prefix$segment',
            );
          }
        }
      }
    });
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
          if (_encounter.mode == EncounterMode.conversation) {
            const text = DemoFixtures.conversationTranscript;
            final seg = TranscriptionSegment(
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
          } else {
            _noteService.replaceNote(DemoFixtures.dictationNote);
          }
        });
      }
      return;
    }

    if (_encounter.isRecording) {
      await _audioCapture.stopRecording();
      _durationTimer.stop();
      _durationTick?.cancel();
      setState(() => _encounter.isRecording = false);
    } else {
      try {
        if (_encounter.mode == EncounterMode.conversation) {
          if (!_conversationAsr.isInitialized) {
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
          }
        } else {
          if (!_dictationAsr.isInitialized) {
            final ok = await _dictationAsr.initialize();
            if (!ok && mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Dictation ASR init failed')),
              );
              return;
            }
          }
        }

        await _audioCapture.startRecording(_encounter.mode);
        _durationTimer.start();
        _durationTick = Timer.periodic(
          const Duration(seconds: 1),
          (_) => setState(() {}),
        );
        setState(() => _encounter.isRecording = true);
      } on Exception catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to start recording: $e')),
          );
        }
      }
    }
  }


  Future<void> _generateNote() async {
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

    setState(() => _encounter.isGeneratingNote = true);

    // Auto-load model if downloaded but not yet loaded
    if (_modelManager.status == ModelStatus.downloaded) {
      try {
        await _modelManager.downloadModel(); // re-activates if needed
      } on Exception catch (e) {
        debugPrint('Model activate: $e');
      }
      final loaded = await _llmService.loadModel();
      if (!loaded && mounted) {
        setState(() => _encounter.isGeneratingNote = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to load LLM model.')),
        );
        return;
      }
    }

    final transcript = _encounter.transcriptText;
    final prompt = _noteService.currentNote.isEmpty
        ? ClinicalPrompts.initialSoap('', transcript)
        : ClinicalPrompts.updateSoap(_noteService.currentNote, transcript);

    // Save existing note for merge after generation completes
    final existingNote = _noteService.currentNote;

    final buffer = StringBuffer();
    await for (final token in _llmService.generateStream(prompt)) {
      buffer.write(token);
      // During streaming, always replace — don't merge partial output
      _noteService.replaceNote(buffer.toString());
      setState(() {});
    }

    var finalNote = buffer.toString();
    if (_llmService.repetitionDetected) {
      finalNote = LlmService.trimRepetition(finalNote);
    }

    // If there was an existing note, merge the complete generation
    if (existingNote.isNotEmpty) {
      _noteService.replaceNote(
        NoteMerger.merge(existingNote, finalNote),
      );
    } else {
      _noteService.replaceNote(finalNote);
    }

    setState(() => _encounter.isGeneratingNote = false);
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

      final result = await _mdmNer.analyzeNote(_noteService.currentNote);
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
                color: Colors.grey.shade300,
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

    return Scaffold(
      appBar: AppBar(
        title: Text(isConversation ? 'Conversation' : 'Dictation'),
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
              color: Colors.amber,
              child: const Text(
                'DEMO MODE',
                style: TextStyle(
                  color: Colors.black,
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
                        ? Colors.red
                        : Colors.green,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    minimumSize: Size.zero,
                  ),
                ),

                const Spacer(),

                // Pipeline actions
                if (isConversation)
                  _pipelineButton(
                    label: 'Generate',
                    icon: Icons.auto_awesome,
                    isActive: _encounter.isGeneratingNote,
                    onPressed: _generateNote,
                  ),
                _pipelineButton(
                  label: 'MDM',
                  icon: Icons.analytics,
                  isActive: _encounter.isAnalyzingMdm,
                  onPressed: _analyzeMdm,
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
            child: isConversation
                ? _buildConversationLayout()
                : _buildDictationLayout(),
          ),

          // Status bar (bottom, fixed)
          StatusBar(
            mdmResult: _encounter.mdmResult,
            isAnalyzingMdm: _encounter.isAnalyzingMdm,
            duration: _durationTimer.elapsed,
            isRecording: _encounter.isRecording,
            onTap: _encounter.mdmResult != null
                ? _showMdmBottomSheet
                : null,
          ),
        ],
      ),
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
      icon: Icon(icon, size: 20),
      tooltip: label,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  /// Build individual segment widgets for the transcript.
  List<Widget> _buildSegmentWidgets() {
    return _encounter.segments.map((segment) {
      final text = segment.displayText;
      if (text.isEmpty) return const SizedBox.shrink();

      final speakerId = segment.speakerId;
      if (speakerId == null) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            text,
            style: const TextStyle(fontSize: 13, height: 1.5),
          ),
        );
      }

      final label = _encounter.speakerLabel(speakerId);
      final color = speakerColor(speakerId);

      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 32,
              child: Text(
                '$label:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: color.withValues(alpha: 0.85),
                ),
              ),
            ),
          ],
        ),
      );
    }).toList();
  }

  /// Conversation layout: single scrollable area with transcript + note.
  Widget _buildConversationLayout() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      children: [
        // Transcript
        if (_encounter.segments.isEmpty)
          Text(
            'Transcript will appear here...',
            style: TextStyle(
              fontSize: 13,
              color: Colors.grey.shade400,
            ),
          )
        else
          ..._buildSegmentWidgets(),

        // Divider between transcript and note
        if (_noteService.currentNote.isNotEmpty ||
            _encounter.isGeneratingNote)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1),
          ),

        // Note editor
        if (_noteService.currentNote.isNotEmpty ||
            _encounter.isGeneratingNote)
          SizedBox(
            height: 400,
            child: ListenableBuilder(
              listenable: _noteService,
              builder: (context, _) => NoteEditor(
                initialText: _noteService.currentNote,
                isGenerating: _encounter.isGeneratingNote,
                canUndo: _noteService.canUndo,
                onChanged: _noteService.setNote,
                onUndo: _noteService.undo,
              ),
            ),
          ),
      ],
    );
  }

  /// Dictation layout: note editor only.
  Widget _buildDictationLayout() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: ListenableBuilder(
        listenable: _noteService,
        builder: (context, _) => NoteEditor(
          key: _noteEditorKey,
          initialText: _noteService.currentNote,
          canUndo: _noteService.canUndo,
          onChanged: _noteService.setNote,
          onUndo: _noteService.undo,
        ),
      ),
    );
  }
}
