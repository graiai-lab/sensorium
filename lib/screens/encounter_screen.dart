import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/asr/dictation_asr_service.dart';
import 'package:sensorium/services/audio/audio_capture_service.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/ner/conversation_ner_service.dart';
import 'package:sensorium/services/ner/mdm_ner_service.dart';
import 'package:sensorium/services/note/note_service.dart';
import 'package:sensorium/widgets/entity_panel.dart';
import 'package:sensorium/widgets/mdm_panel.dart';
import 'package:sensorium/widgets/note_editor.dart';
import 'package:sensorium/widgets/recording_controls.dart';
import 'package:sensorium/widgets/transcript_panel.dart';

/// Main workflow screen — vertically stacked for mobile.
class EncounterScreen extends StatefulWidget {
  final EncounterMode mode;

  const EncounterScreen({super.key, required this.mode});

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

  @override
  void initState() {
    super.initState();
    _encounter = Encounter(mode: widget.mode);
    _llmService = LlmService(_modelManager);

    _audioCapture.attachServices(
      conversationAsr: _conversationAsr,
      dictationAsr: _dictationAsr,
    );

    _conversationAsr.addListener(_onAsrUpdate);
    _dictationAsr.addListener(_onAsrUpdate);
    unawaited(_modelManager.checkModelExists());
  }

  @override
  void dispose() {
    _conversationAsr.removeListener(_onAsrUpdate);
    _dictationAsr.removeListener(_onAsrUpdate);
    _audioCapture.dispose();
    _conversationAsr.dispose();
    _dictationAsr.dispose();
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

  void _toggleMode() {
    if (_encounter.isRecording) return;
    setState(() {
      _encounter.mode = _encounter.mode == EncounterMode.conversation
          ? EncounterMode.dictation
          : EncounterMode.conversation;
    });
  }

  Future<void> _toggleRecording() async {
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

    if (!_conversationNer.isInitialized) {
      final ok = await _conversationNer.initialize();
      if (!ok && mounted) {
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
    setState(() => _encounter.entities = entities);
  }

  Future<void> _generateNote() async {
    if (_modelManager.status != ModelStatus.ready) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('LLM model not loaded. Go to Settings.')),
      );
      return;
    }

    setState(() => _encounter.isGeneratingNote = true);

    final prompt = ClinicalPrompts.updateSoapFromEntities(
      _encounter.formattedEntities,
      _noteService.currentNote,
    );

    final buffer = StringBuffer();
    await for (final token in _llmService.generateStream(prompt)) {
      buffer.write(token);
      final generated = buffer.toString();
      if (_noteService.currentNote.isEmpty) {
        _noteService.replaceNote(generated);
      } else {
        _noteService.mergeUpdate(generated);
      }
      setState(() {});
    }

    if (_llmService.repetitionDetected) {
      final trimmed = LlmService.trimRepetition(buffer.toString());
      if (_noteService.currentNote.isEmpty) {
        _noteService.replaceNote(trimmed);
      } else {
        _noteService.mergeUpdate(trimmed);
      }
    }

    setState(() => _encounter.isGeneratingNote = false);
  }

  Future<void> _analyzeMdm() async {
    if (_noteService.currentNote.isEmpty) return;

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
        return;
      }
    }

    setState(() {
      _encounter.isAnalyzingMdm = true;
      _showMdmPanel = true;
    });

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
          // Recording controls — compact bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: RecordingControls(
              mode: _encounter.mode,
              isRecording: _encounter.isRecording,
              isProcessing: _conversationAsr.isProcessing,
              onToggleMode: _toggleMode,
              onToggleRecording: _toggleRecording,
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
                      child: const Icon(Icons.keyboard_arrow_down, size: 18),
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

  /// Conversation layout: stacked vertically.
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

        // Action buttons — single compact row
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.search, size: 14),
                label: const Text('Extract', style: TextStyle(fontSize: 12)),
                onPressed: _conversationNer.isProcessing
                    ? null
                    : _extractEntities,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              TextButton.icon(
                icon: const Icon(Icons.auto_awesome, size: 14),
                label: const Text('Generate', style: TextStyle(fontSize: 12)),
                onPressed: _encounter.isGeneratingNote ? null : _generateNote,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              TextButton.icon(
                icon: const Icon(Icons.analytics, size: 14),
                label: const Text('MDM', style: TextStyle(fontSize: 12)),
                onPressed: _encounter.isAnalyzingMdm ? null : _analyzeMdm,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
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

  /// Dictation layout: note editor + MDM button.
  Widget _buildDictationLayout() {
    return Column(
      children: [
        Expanded(
          child: Padding(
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
          ),
        ),

        // MDM button
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.analytics, size: 14),
                label: const Text('MDM', style: TextStyle(fontSize: 12)),
                onPressed: _encounter.isAnalyzingMdm ? null : _analyzeMdm,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
