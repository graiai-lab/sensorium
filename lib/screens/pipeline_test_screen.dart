import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/mdm_feedback.dart';
import 'package:sensorium/services/llm/clinical_prompts.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/ner/conversation_ner_service.dart';
import 'package:sensorium/services/ner/mdm_ner_service.dart';

/// Test screen for running the full pipeline on-device without audio.
///
/// Loads a fixture transcript, runs NER → formatting → prompt → MDM
/// and displays results at each stage.
class PipelineTestScreen extends StatefulWidget {
  const PipelineTestScreen({super.key});

  @override
  State<PipelineTestScreen> createState() => _PipelineTestScreenState();
}

class _PipelineTestScreenState extends State<PipelineTestScreen> {
  final ConversationNerService _conversationNer = ConversationNerService();
  final MdmNerService _mdmNer = MdmNerService();
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService;

  String _status = 'Ready';
  String _output = '';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _llmService = LlmService(_modelManager);
    unawaited(_modelManager.checkModelExists());
  }

  static const _fixtureTranscript = '''
DOCTOR: Good morning! How are you feeling today?

PATIENT: I'm okay, I guess. Just really tired.

DOCTOR: I heard from the nurses that you had a rough night. You had a couple of seizures overnight.

PATIENT: I did? I don't really remember them. I just know I woke up feeling exhausted and kind of anxious about it all.

DOCTOR: The nurses documented two seizures, about fifteen minutes apart. They started with some focal activity and then spread a bit.

PATIENT: No pain. Just tired. And I've been feeling sleepy during the day too.

DOCTOR: We're still planning to get that sleep study done to check for sleep apnea. But right now, I'm more concerned about these seizures you had last night. The EEG is showing some activity that confirms you're having complex partial seizures.

DOCTOR: I think we need to increase your medication back up. I'd like to go up to 300 milligrams twice a day instead of the 200 you're on now.''';

  static const _fixturePreviousNote = '''
SUBJECTIVE:
Patient reports feeling less stressed today. Reports no further seizures since admission. Slept poorly due to neck collar discomfort. Appetite is fair.

OBJECTIVE:
Vitals: BP 128/82, HR 72, RR 18, Temp 98.6F.
Exam: Neurological exam unchanged. Mild neck discomfort from cervical collar.
Meds: Carbatrol 200mg BID, Lisinopril 20mg daily.

ASSESSMENT:
1. Worsening Seizures - Seizure activity ceased since admission.
2. Obstructive Sleep Apnea - Polysomnogram pending.
3. Hypertension - Stable on current medication.

PLAN:
1. Continue EMU monitoring. Continue Carbatrol 200mg BID.
2. Polysomnogram scheduled for tomorrow morning.
3. Continue antihypertensive medications.
Disposition: Continue inpatient stay.''';

  @override
  void dispose() {
    _conversationNer.dispose();
    _mdmNer.dispose();
    _llmService.dispose();
    super.dispose();
  }

  Future<void> _copyModelsFromSdcard() async {
    // Request storage permission
    final status = await Permission.manageExternalStorage.request();
    if (!status.isGranted) {
      throw Exception(
        'Storage permission denied '
        '— grant it in Settings > Apps > Sensorium',
      );
    }

    // Copy model files from /sdcard/Download/ to app models dir
    // Avoids USB-dropping issue with adb shell cat | run-as piping
    final modelsDir = Directory(
      '/data/user/0/ai.graiai.sensorium'
      '/app_flutter/models',
    );
    if (!modelsDir.existsSync()) modelsDir.createSync(recursive: true);

    final filesToCopy = [
      'conversation-ner.onnx',
      'conversation-ner.onnx.data',
      'conversation-ner-tokenizer.json',
      'conversation-ner-id2label.json',
      'conversation-ner-crf.json',
      'mdm-ner.onnx',
      'mdm-ner.onnx.data',
      'mdm-ner-tokenizer.json',
      'mdm-ner-crf.json',
    ];

    for (final name in filesToCopy) {
      final src = File('/sdcard/Download/$name');
      final dst = File('${modelsDir.path}/$name');
      if (src.existsSync() && !dst.existsSync()) {
        setState(() => _status = 'Copying $name...');
        await src.copy(dst.path);
      }
    }
  }

  Future<void> _runPipeline() async {
    setState(() {
      _running = true;
      _output = '';
      _status = 'Starting pipeline...';
    });

    final buf = StringBuffer();
    final stopwatch = Stopwatch()..start();

    try {
      // Pre-step: copy models from sdcard if needed
      setState(() => _status = 'Checking models...');
      await _copyModelsFromSdcard();

      // Stage 1: Conversation NER
      setState(() => _status = 'Initializing conversation NER...');
      final nerOk = await _conversationNer.initialize();
      if (!nerOk) {
        buf.writeln(
          'FAILED: Conversation NER init: '
          '${_conversationNer.statusMessage}',
        );
        setState(() {
          _output = buf.toString();
          _status = 'Failed';
          _running = false;
        });
        return;
      }
      buf
        ..writeln('=== Stage 1: Conversation NER ===')
        ..writeln('Init: ${stopwatch.elapsedMilliseconds}ms');

      setState(() => _status = 'Extracting entities...');
      stopwatch.reset();
      final entities = await _conversationNer
          .extractEntities(_fixtureTranscript);
      buf.writeln(
        'Inference: ${stopwatch.elapsedMilliseconds}ms '
        '→ ${entities.length} entities',
      );
      for (final e in entities) {
        buf.writeln(
          '  [${e.typeLabel}:${e.assertion}] '
          '"${e.text}"',
        );
      }
      buf.writeln();

      // Stage 2: Entity formatting
      final encounter = Encounter(mode: EncounterMode.conversation)
        ..entities = entities;
      final formatted = encounter.formattedEntities;
      buf
        ..writeln('=== Stage 2: Formatted Entities ===')
        ..writeln(formatted)
        ..writeln();

      // Stage 3: Prompt construction + Gemma generation
      final prompt = ClinicalPrompts.updateSoapFromEntities(
        formatted,
        _fixturePreviousNote,
        hospitalDay: 3,
      );
      buf
        ..writeln('=== Stage 3: Gemma Note Generation ===')
        ..writeln('Prompt: ${prompt.length} chars');

      String generatedNote;
      // Recheck model status (may have been downloaded from settings)
      await _modelManager.checkModelExists();
      buf.writeln('Gemma status: ${_modelManager.status.name}');
      if (_modelManager.status == ModelStatus.ready ||
          _modelManager.status == ModelStatus.downloaded) {
        // Re-install to set active model (state lost on app restart)
        setState(() => _status = 'Activating Gemma model...');
        try {
          // skips download if already installed
          await _modelManager.downloadModel();
        } on Exception catch (e) {
          buf.writeln('Activate model: $e');
        }

        setState(() => _status = 'Loading Gemma model...');
        stopwatch.reset();
        var loaded = false;
        try {
          loaded = await _llmService.loadModel();
        } on Exception catch (e) {
          buf.writeln('Model load exception: $e');
        }
        buf
          ..writeln(
            'Model load: '
            '${stopwatch.elapsedMilliseconds}ms '
            '(${loaded ? "ok" : "failed"})',
          )
          ..writeln('LLM debug: ${_llmService.debugInfo}');

        if (loaded) {
          setState(() => _status = 'Generating SOAP note...');
          stopwatch.reset();
          generatedNote = await _llmService.generate(prompt);
          buf.writeln('Generation: ${stopwatch.elapsedMilliseconds}ms');
          if (_llmService.repetitionDetected) {
            generatedNote = LlmService.trimRepetition(generatedNote);
            buf.writeln('(Repetition detected and trimmed)');
          }
          buf
            ..writeln()
            ..writeln(generatedNote);
        } else {
          buf.writeln('Gemma load failed — using previous note for MDM');
          generatedNote = _fixturePreviousNote;
        }
      } else {
        buf
          ..writeln('Gemma not downloaded — using previous note for MDM')
          ..writeln('(Go to Settings to download the Gemma model)');
        generatedNote = _fixturePreviousNote;
      }
      buf.writeln();

      // Stage 4: MDM NER on the generated (or fallback) note
      setState(() => _status = 'Initializing MDM NER...');
      stopwatch.reset();
      final mdmOk = await _mdmNer.initialize();
      if (!mdmOk) {
        buf.writeln(
          'FAILED: MDM NER init: '
          '${_mdmNer.statusMessage}',
        );
        setState(() {
          _output = buf.toString();
          _status = 'Failed';
          _running = false;
        });
        return;
      }
      buf
        ..writeln('=== Stage 4: MDM NER ===')
        ..writeln('Init: ${stopwatch.elapsedMilliseconds}ms');

      setState(() => _status = 'Analyzing note for MDM...');
      stopwatch.reset();
      final mdmResult = await _mdmNer.analyzeNote(generatedNote);
      buf.writeln('Inference: ${stopwatch.elapsedMilliseconds}ms');
      if (mdmResult != null) {
        buf.writeln('Entities: ${mdmResult.entities.length}');
        for (final e in mdmResult.entities) {
          buf.writeln('  [${e.category}:${e.typeLabel}] "${e.text}"');
        }
        buf
          ..writeln()
          ..writeln('Problem: ${mdmResult.problemLevel.name}')
          ..writeln('Data: ${mdmResult.dataLevel.name}')
          ..writeln('Risk: ${mdmResult.riskLevel.name}')
          ..writeln('Overall: ${mdmResult.levelName}')
          ..writeln();

        // Stage 5: Feedback
        final feedback = MdmFeedback.fromResult(mdmResult);
        buf
          ..writeln('=== Stage 5: MDM Feedback ===')
          ..writeln('Overall: ${feedback.overallLevel}')
          ..writeln('Weak: ${feedback.weakestCategories.join(", ")}');
        for (final s in feedback.suggestions) {
          buf.writeln('  → $s');
        }
      } else {
        buf.writeln('MDM analysis returned null');
      }

      buf
        ..writeln()
        ..writeln('=== PIPELINE COMPLETE ===');
      setState(() => _status = 'Done');
    } on Exception catch (e, st) {
      buf
        ..writeln('ERROR: $e')
        ..writeln(st.toString().split('\n').take(10).join('\n'));
      setState(() => _status = 'Error');
    } finally {
      // Write log to sdcard so we can adb pull it without logcat
      try {
        final logFile = File('/sdcard/Download/sensorium_pipeline.log');
        await logFile.writeAsString(buf.toString());
        buf.writeln('\nLog saved to: ${logFile.path}');
      } on Exception catch (e) {
        buf.writeln('\nFailed to save log: $e');
      }
      setState(() {
        _output = buf.toString();
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Pipeline Test')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ElevatedButton(
                  onPressed: _running ? null : _runPipeline,
                  child: const Text('Run Pipeline'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _running
                      ? null
                      : () async {
                          setState(() {
                            _running = true;
                            _status = 'Copying models...';
                          });
                    try {
                      await _copyModelsFromSdcard();
                      setState(() => _status = 'Models copied');
                    } on Exception catch (e) {
                      setState(() => _status = 'Copy failed: $e');
                    } finally {
                      setState(() => _running = false);
                    }
                  },
                  child: const Text('Copy Models'),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(_status)),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                _output.isEmpty
                    ? 'Tap "Run Pipeline" to test '
                        'NER → MDM on device'
                    : _output,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
