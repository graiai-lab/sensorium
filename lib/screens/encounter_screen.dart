import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sensorium/data/demo_fixtures.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/audio/audio_capture_service.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/ner/conversation_ner_service.dart';
import 'package:sensorium/services/ner/mdm_ner_service.dart';
import 'package:sensorium/services/note/note_merger.dart';
import 'package:sensorium/services/note/note_service.dart';
import 'package:sensorium/widgets/entity_panel.dart';
import 'package:sensorium/widgets/mdm_panel.dart';
import 'package:sensorium/widgets/note_editor.dart';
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
  final ConversationNerService _conversationNer = ConversationNerService();
  final MdmNerService _mdmNer = MdmNerService();
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService;
  final NoteService _noteService = NoteService();

  // UI state
  bool _showMdmPanel = false;
  bool _isExtracting = false;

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
    _conversationNer.dispose();
    _mdmNer.dispose();
    _llmService.dispose();
    super.dispose();
  }

  void _onAsrUpdate() {
    if (!mounted) return;
    setState(() {
      if (_encounter.mode == EncounterMode.conversation) {
        _encounter.transcript = _conversationAsr.transcript;
      } else {
        _noteService.replaceNote(_dictationAsr.currentText);
      }
    });
  }

  Future<void> _toggleRecording() async {
    if (widget.isDemo) {
      if (!_encounter.isRecording) {
        setState(() {
          if (_encounter.mode == EncounterMode.conversation) {
            _encounter.transcript = DemoFixtures.conversationTranscript;
          } else {
            _noteService.replaceNote(DemoFixtures.dictationNote);
          }
        });
      }
      return;
    }

    if (_encounter.isRecording) {
      await _audioCapture.stopRecording();
      if (_encounter.mode == EncounterMode.dictation) {
        final text = _audioCapture.dictationText;
        if (text.isNotEmpty) {
          _noteService.setNote(_noteService.currentNote + text);
        }
      }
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

  Future<void> _extractEntities() async {
    if (_encounter.transcript.isEmpty) return;

    setState(() => _isExtracting = true);

    // Wait for the frame to actually paint before blocking the thread
    final completer = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      completer.complete();
    });
    await completer.future;

    if (!_conversationNer.isInitialized) {
      final ok = await _conversationNer.initialize();
      if (!ok && mounted) {
        setState(() => _isExtracting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'NER init failed: '
              '${_conversationNer.statusMessage}',
            ),
          ),
        );
        return;
      }
    }

    final entities =
        await _conversationNer.extractEntities(_encounter.transcript);
    setState(() {
      _encounter.entities = entities;
      _isExtracting = false;
    });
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

    final prompt = ClinicalPrompts.updateSoapFromEntities(
      _encounter.formattedEntities,
      _noteService.currentNote,
    );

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

    setState(() {
      _encounter.isAnalyzingMdm = true;
      _showMdmPanel = true;
    });

    // Wait for the frame to actually paint before blocking the thread
    final completer = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      completer.complete();
    });
    await completer.future;

    if (!_mdmNer.isInitialized) {
      final ok = await _mdmNer.initialize();
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'MDM NER init failed: '
              '${_mdmNer.statusMessage}',
            ),
          ),
        );
        setState(() => _encounter.isAnalyzingMdm = false);
        return;
      }
    }

    final result = await _mdmNer.analyzeNote(_noteService.currentNote);

    setState(() {
      _encounter.mdmResult = result;
      _encounter.isAnalyzingMdm = false;
    });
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

  @override
  Widget build(BuildContext context) {
    final isConversation = _encounter.mode == EncounterMode.conversation;

    return Scaffold(
      appBar: AppBar(
        title: Text(isConversation ? 'Conversation' : 'Dictation'),
        actions: [
          IconButton(
            icon: const Icon(Icons.save),
            tooltip: 'Save',
            onPressed: _saveEncounter,
          ),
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

          // Controls bar — Record + pipeline actions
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
                if (isConversation) ...[
                  _pipelineButton(
                    label: 'Extract',
                    icon: Icons.search,
                    isActive: _isExtracting,
                    onPressed: _extractEntities,
                  ),
                  _pipelineButton(
                    label: 'Generate',
                    icon: Icons.auto_awesome,
                    isActive: _encounter.isGeneratingNote,
                    onPressed: _generateNote,
                  ),
                ],
                _pipelineButton(
                  label: 'MDM',
                  icon: Icons.analytics,
                  isActive: _encounter.isAnalyzingMdm,
                  onPressed: _analyzeMdm,
                ),
              ],
            ),
          ),

          // Status bar for blocking operations
          if (_isExtracting)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              color: Theme.of(context).colorScheme.primaryContainer,
              child: Text(
                'Extracting entities from conversation...',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context)
                      .colorScheme
                      .onPrimaryContainer,
                ),
              ),
            ),

          const Divider(height: 1),

          // Main content — scrollable
          Expanded(
            child: isConversation
                ? _buildConversationLayout()
                : _buildDictationLayout(),
          ),

          // MDM panel (bottom drawer)
          if (_showMdmPanel) ...[
            const Divider(height: 1),
            SizedBox(
              height: 200,
              child: Column(
                children: [
                  InkWell(
                    onTap: () => setState(() => _showMdmPanel = false),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      color: Colors.grey.shade100,
                      child: const Icon(
                        Icons.keyboard_arrow_down,
                        size: 18,
                      ),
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
          ],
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
    if (isActive) {
      return FilledButton.tonal(
        onPressed: null,
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: Size.zero,
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  /// Conversation layout: transcript + entities + note editor.
  Widget _buildConversationLayout() {
    return Column(
      children: [
        // Transcript — takes ~1/3
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TranscriptPanel(
              transcript: _encounter.transcript,
              isRecording: _encounter.isRecording,
            ),
          ),
        ),

        // Entities — shows inline if any
        if (_encounter.entities.isNotEmpty)
          Container(
            constraints: const BoxConstraints(maxHeight: 120),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SingleChildScrollView(
              child: EntityPanel(
                entities: _encounter.entities,
                isProcessing: _conversationNer.isProcessing,
              ),
            ),
          ),

        const Divider(height: 1),

        // Note editor — takes ~1/3
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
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
          initialText: _noteService.currentNote,
          canUndo: _noteService.canUndo,
          onChanged: _noteService.setNote,
          onUndo: _noteService.undo,
        ),
      ),
    );
  }
}
