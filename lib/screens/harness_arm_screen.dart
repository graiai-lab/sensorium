import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/screens/dev_log.dart';
import 'package:sensorium/screens/long_dev_run.dart';
import 'package:sensorium/services/app_paths.dart';
import 'package:sensorium/services/capture/jsonl_sink.dart';
import 'package:sensorium/services/harness_cases.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/multipass_note.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';
import 'package:sensorium/services/llm/note_renderer.dart';
import 'package:sensorium/services/llm/note_type_spec.dart';
import 'package:sensorium/services/platform/generation_foreground_service.dart';

/// DEV-ONLY: run the harness dev set THROUGH THE DEVICE and write real notes.
///
/// WHY THIS EXISTS
/// The thalamus harness scores prompts on a GPU pod in bf16. On 2026-08-28 a
/// prompt worth +42 critical facts there truncated the note here, on int4:
/// 2770 chars and 9 sections became 1201 and 4, losing the Assessment and
/// Plan entirely. Every number the harness has ever produced describes a
/// machine we do not ship on. This closes that gap: the same 40 cases, the
/// same scorers, generated where the product actually runs.
///
/// Drives the REAL NoteGenerationService path. Since Phase 15 that is the
/// multipass conversation for outpatient follow-up (the default note type):
/// eight asks per chunk, chunking at speaker turns, summation in code. So a
/// run here IS the phone diff against
/// `thalamus/harness/runs/linux_multipass_group.jsonl`, and the first
/// measurement of the multipass chunk target on device.
///
/// Writes `debug_captures/multipass_arm_*.jsonl`, ONE LINE PER CASE, flushed
/// immediately — a crash or a kill at case 30 still leaves 1-29 on disk.
/// Rows carry the harness row shape (`output` is the assembled note before
/// the renderer, `sections`, `chunks`, `loopTrimmed`, `perSectionSecs`) so
/// `harness/score_multipass_arm.sh` scores them unchanged, plus `rendered`,
/// the note a clinician would see, because the difference between the two
/// is exactly what note_renderer.dart is responsible for.
///
/// `assets/harness_cases/` are real clinical transcripts, bundled for
/// measurement only. Remove the pubspec entry before a release build.
class HarnessArmScreen extends StatefulWidget {
  const HarnessArmScreen({super.key});

  @override
  State<HarnessArmScreen> createState() => _HarnessArmScreenState();
}

class _HarnessArmScreenState extends State<HarnessArmScreen> {
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService = LlmService(_modelManager);
  // Each arm journals in its own folder: arms that differ in something the
  // journal key does not carry (the engine, the backend) must never resume
  // each other's turns (take_t14 replayed a killed run's, 2026-10-21).
  late final NoteGenerationService _noteGen = NoteGenerationService(
    _llmService,
    journalDirProvider: () async => Directory(
      '${(await AppPaths.generationJournal()).path}/harness_'
      '${_armLabel.isEmpty ? 'unlabelled' : _armLabel}',
    ),
  );

  bool _running = false;
  bool _modelReady = false;
  final DevLog _log = DevLog('harnessarm');

  void _say(String line) {
    _log.say(line);
    if (mounted) setState(() {});
  }

  /// Every bundled case id, read from the asset manifest so adding a
  /// transcript needs no code change.
  Future<List<String>> _caseIds() async => HarnessCases.require(
    // The analyzer sees the define's compile-time value '' and calls the
    // argument redundant; the build sets it, and _run refuses an empty one.
    // ignore: avoid_redundant_argument_values
    await HarnessCases.ids(prefix: _casePrefix),
    // Same: a build-time define, not the default.
    // ignore: avoid_redundant_argument_values
    prefix: _casePrefix,
  );

  /// Start without a tap, so a 40-case run needs nobody at the phone.
  /// Set with --dart-define=AUTORUN=1.
  // bool.fromEnvironment only accepts the literal 'true'. Passing
  // AUTORUN=1 silently yields false, which is how the first GPU run
  // sat on the Start button for a build and an install.
  static const String _autorunRaw = String.fromEnvironment('AUTORUN');
  static bool get _autorun => _autorunRaw == 'true' || _autorunRaw == '1';

  /// Which note type every case is generated as:
  /// `--dart-define=NOTE_TYPE=<NoteType name>`. Required, with no default:
  /// a default of follow-up quietly ran other types' cases as follow-up
  /// notes.
  static const String _noteTypeName = String.fromEnvironment('NOTE_TYPE');
  static NoteType get _noteType => noteTypeFromDefine(_noteTypeName);

  /// Only bundled cases whose id starts with this: --dart-define=
  /// CASE_PREFIX=va_ (follow-up holdout), adm_, er_, ip_ or oi_. Required,
  /// for the same reason as NOTE_TYPE.
  static const String _casePrefix = String.fromEnvironment('CASE_PREFIX');

  /// GPU is opt-in: --dart-define=BACKEND=gpu. Class-level so the written
  /// row can name the backend and activation it ran under, not just the
  /// load path.
  static const String _backendName = String.fromEnvironment('BACKEND');

  /// --dart-define=ACTIVATION=float32 makes the GPU compute activations at
  /// fp32. That is the fix for the digit corruption
  /// (DenisovAV/flutter_gemma#520), and it only means anything with
  /// BACKEND=gpu.
  static const String _activationName = String.fromEnvironment('ACTIVATION');

  /// Names this arm's run file, so two arms over the same cases never resume
  /// each other's rows. Empty keeps the old name, multipass_arm_ plus the
  /// timestamp.
  static const String _armLabel = String.fromEnvironment('ARM_LABEL');
  static String get _filePrefix =>
      _armLabel.isEmpty ? 'multipass_arm_' : 'multipass_arm_${_armLabel}_';

  @override
  void initState() {
    super.initState();
    if (_autorun) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  /// Maps `--dart-define=ACTIVATION=` to an activation type, null when unset.
  ///
  /// A method rather than an inline ternary on purpose: `activationName` comes
  /// from `String.fromEnvironment`, so it is a compile-time constant and the
  /// analyzer folds an inline ternary to null in the default build and then
  /// reports the argument as redundant.
  static ActivationDataType? _activationFromDefine(String name) =>
      switch (name) {
        'float32' => ActivationDataType.float32,
        'float16' => ActivationDataType.float16,
        _ => null,
      };

  Future<void> _run() async {
    if (_running) return;
    if (_noteTypeName.isEmpty || _casePrefix.isEmpty) {
      _say(
        'NOT RUN: build with --dart-define=NOTE_TYPE=<type> and '
        '--dart-define=CASE_PREFIX=<prefix>; neither has a default.',
      );
      return;
    }
    setState(() => _running = true);
    // Hold the screen on for the whole run. With the screen off OxygenOS
    // killed the app mid-run (2026-09-13, 21:24, 'has died: fg BKUP',
    // 16 of 40 rows in), the same way encounter_screen holds it while a
    // note generates.
    // One copy of the enable/disable pairing; the helper releases it in
    // a finally however the run ends. The foreground service is stopped
    // in this run's own finally, since only this screen takes one.
    await LongDevRun.holdScreenOn(() async {
      // PLAN.md 16.1: --dart-define=FGS=1 holds the Android foreground
      // service for the run, so that it is the one variable between a run
      // that is killed in the background and one that is not.
      const fgs = String.fromEnvironment('FGS');
      if (fgs == '1' || fgs == 'true') {
        final started = await GenerationForegroundService.start();
        final why = GenerationForegroundService.lastError;
        _say(
          started
              ? 'foreground service: started'
              : 'foreground service: NOT started ($why)',
        );
      } else {
        _say('foreground service: off');
      }

      try {
        if (!_modelReady) {
          _say('Loading model...');
          await _modelManager.loadSelection();
          await _modelManager.downloadModel();
          // GPU is opt-in for the digit-corruption retest only, never a
          // default: --dart-define=BACKEND=gpu. The corruption was measured at
          // ~47% of notes on Adreno and is why LlmService defaults to CPU.
          const wantGpu = _backendName == 'gpu';
          final loaded = wantGpu
              ? await _llmService.loadModel(
                  backend: PreferredBackend.gpu,
                  activationDataType: _activationFromDefine(_activationName),
                )
              : await _llmService.loadModel();
          if (!loaded) {
            _say('MODEL LOAD FAILED: ${_llmService.debugInfo}');
            setState(() => _running = false);
            return;
          }
          // Report the backend the model GOT, not the one asked for, and
          // refuse to run a GPU arm that silently landed on CPU. At float32
          // the GPU engine may fail to create for want of memory and the SDK
          // falls back to CPU without an error, so a clean result would
          // otherwise be CPU wearing a GPU label.
          final got = _llmService.activeBackend;
          final activationNote = _activationName.isEmpty
              ? ''
              : '  activation: $_activationName';
          _say(
            'backend asked: ${wantGpu ? 'gpu' : 'cpu'}  '
            'got: $got$activationNote',
          );
          if (wantGpu && got != PreferredBackend.gpu) {
            _say(
              'ABORTED: asked for GPU and got $got. '
              'A GPU arm that runs on CPU measures nothing.',
            );
            setState(() => _running = false);
            return;
          }
          _modelReady = true;
          _say('Model ready.');
        }

        final ids = await _caseIds();
        if (ids.isEmpty) {
          _say('NO CASES — is assets/harness_cases/ in pubspec.yaml?');
          setState(() => _running = false);
          return;
        }

        final sink = await JsonlSink.openOrResume(
          _filePrefix,
          // An unlabelled run resumes only unlabelled files: multipass_arm_
          // followed directly by the timestamp, never a labelled arm's file.
          match: _armLabel.isEmpty
              ? RegExp(r'multipass_arm_\d{4}-')
              : _filePrefix,
        );
        final done = sink.done;
        if (done.isNotEmpty) {
          _say('resuming ${sink.name}, ${done.length} already done');
        }
        _say('${ids.length - done.length} cases to run -> ${sink.file.path}');

        for (var i = 0; i < ids.length; i++) {
          final id = ids[i];
          if (done.contains(id)) continue;
          final progress = '[${i + 1}/${ids.length}] $id';
          final transcript = await rootBundle.loadString(
            'assets/harness_cases/$id.txt',
          );

          // The backend the engine actually came up on, not a literal.
          // Until 2026-10-06 'runtime' said 'cpu' unconditionally, so every
          // BACKEND=gpu arm carried a CPU label in its own provenance.
          final backendRan =
              (_llmService.activeBackend == PreferredBackend.gpu
                  ? 'gpu'
                  : 'cpu') +
              (_activationName.isEmpty ? '' : '-$_activationName');

          final sw = Stopwatch()..start();
          String? error;
          try {
            await for (final _ in _noteGen.generateFromTranscript(
              transcript,
              noteType: _noteType,
            )) {
              // Drain; the capture holds the text.
            }
          } on Object catch (e) {
            error = e.toString();
          }
          sw.stop();

          final cap = _noteGen.lastCapture;
          // The assembled note before the renderer: what the harness scored.
          final output = _noteGen.finalNote ?? _noteGen.currentOutput;
          // The same pass encounter_screen applies: the note a clinician sees.
          final rendered = output.isEmpty
              ? ''
              : renderNote(
                  output,
                  order: (await NoteTypeSpec.load(_noteType)).displayOrder,
                );

          // Per chunk, the sections in turn order; the harness's `chunks`.
          final turns = cap?.multipassTurns ?? const <MultipassTurnRecord>[];
          final chunkCount = cap == null || cap.chunkChars.isEmpty
              ? 1
              : cap.chunkChars.length;
          final chunkSections = List.generate(
            chunkCount,
            (k) => <String, String>{
              for (final t in turns)
                if (t.chunk == k) t.section: t.output,
            },
          );
          final perSectionSecs = <String, double>{};
          for (final t in turns) {
            perSectionSecs[t.section] =
                ((perSectionSecs[t.section] ?? 0) * 10 + t.elapsedMs / 100)
                    .roundToDouble() /
                10;
          }
          final Map<String, String> sections;
          if (!(cap?.usedMultipass ?? false)) {
            sections = const {};
          } else if (chunkCount == 1) {
            sections = chunkSections.first;
          } else {
            sections = sumChunks(chunkSections);
          }

          final row = <String, dynamic>{
            'id': id,
            'transcriptChars': transcript.length,
            'wallClockMs': sw.elapsedMilliseconds,
            'perSectionSecs': perSectionSecs,
            'sections': sections,
            'output': output,
            'outputChars': output.length,
            'rendered': rendered,
            'renderedChars': rendered.length,
            'error': error ?? cap?.multipassError,
            'loopTrimmed': cap?.multipassLoops ?? const <String>[],
            'nChunks': chunkCount,
            'chunkChars': cap?.chunkChars ?? const <int>[],
            'chunks': chunkCount > 1 ? chunkSections : null,
            'turns': [
              for (final t in turns)
                {
                  'chunk': t.chunk,
                  'section': t.section,
                  'variant': t.variant,
                  'tokens': t.tokens,
                  'elapsedMs': t.elapsedMs,
                  'looped': t.looped,
                  'resumed': t.resumed,
                  'rawOutput': t.rawOutput,
                  'error': t.error,
                },
            ],
            'usedMultipass': cap?.usedMultipass,
            'usedMapReduce': cap?.usedMapReduce,
            'noteType': _noteType.name,
            'armLabel': _armLabel,
            // The backend the engine actually came up on, not a literal.
            // Until 2026-10-06 this said 'cpu' unconditionally, so every
            // BACKEND=gpu arm carried a CPU label in its own provenance.
            'runtime': 'litertlm-android-$backendRan-multipass',
            'sampler': 'topk1-topp1.0-t0.1',
            'finishedAt': DateTime.now().toIso8601String(),
          };
          sink.append(row);

          final secs = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
          // A turn restored from the journal was NOT generated by this run.
          // On 2026-10-06 all 40 admission cases came back in 95 ms each,
          // every turn resumed from a 2026-09-22 journal, and the run looked
          // like a clean result until the row was read. Say it out loud.
          final resumed = turns.where((t) => t.resumed).length;
          _say(
            '$progress ${transcript.length}c -> ${rendered.length}c '
            'in ${secs}s'
            '${resumed > 0 ? "  REPLAYED $resumed/${turns.length} turns "
                      "from the journal — NOT generated" : ""}'
            '${error != null ? " ERROR: $error" : ""}',
          );

          // Drop this case's journal, as encounter_screen does once a note
          // is saved. Without it the key (noteType + transcript) still
          // matches on the next run and every turn replays. Kept on error,
          // so a killed or failed case still resumes where it stopped.
          if (error == null) await _noteGen.discardJournal();
        }
        _say('DONE — pull with adb from debug_captures/.');
      } finally {
        await GenerationForegroundService.stop();
        if (mounted) setState(() => _running = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Harness arm (dev set)')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: _running ? null : _run,
              child: Text(_running ? 'Running...' : 'Run all cases'),
            ),
            const SizedBox(height: 12),
            Text(_log.status, style: Theme.of(context).textTheme.bodySmall),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: _log.lines.length,
                itemBuilder: (_, i) => Text(
                  _log.lines[_log.lines.length - 1 - i],
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
