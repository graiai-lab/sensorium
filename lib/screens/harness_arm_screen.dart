import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/models/pipeline_capture.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/multipass_note.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';
import 'package:sensorium/services/llm/note_renderer.dart';
import 'package:sensorium/services/platform/generation_foreground_service.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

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
  late final NoteGenerationService _noteGen = NoteGenerationService(
    _llmService,
  );

  bool _running = false;
  bool _modelReady = false;
  String _status = 'Idle';
  final List<String> _log = [];

  void _say(String line) {
    debugPrint('[harnessarm] $line');
    if (!mounted) return;
    setState(() {
      _status = line;
      if (_log.length > 200) _log.removeAt(0);
      _log.add(line);
    });
  }

  /// Every bundled case id, read from the asset manifest so adding a
  /// transcript needs no code change.
  Future<List<String>> _caseIds() async {
    // AssetManifest.json was removed in newer Flutter; the binary manifest
    // is read through this API instead.
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final ids = manifest
        .listAssets()
        .where((k) => k.startsWith('assets/harness_cases/') &&
            k.endsWith('.txt'))
        .map((k) => k.split('/').last.replaceAll('.txt', ''))
        .where((id) => id.startsWith(_casePrefix))
        .toList()
      ..sort();
    return ids;
  }

  /// Start without a tap, so a 40-case run needs nobody at the phone.
  /// Set with --dart-define=AUTORUN=1.
  // bool.fromEnvironment only accepts the literal 'true'. Passing
  // AUTORUN=1 silently yields false, which is how the first GPU run
  // sat on the Start button for a build and an install.
  static const String _autorunRaw =
      String.fromEnvironment('AUTORUN');
  static bool get _autorun =>
      _autorunRaw == 'true' || _autorunRaw == '1';

  /// Which note type every case is generated as. Default: outpatient
  /// follow-up, the type the va_* reference facts were written for.
  /// --dart-define=NOTE_TYPE=admissionHp runs the admission path.
  static const String _noteTypeName = String.fromEnvironment(
    'NOTE_TYPE',
    defaultValue: 'outpatientFollowup',
  );
  static NoteType get _noteType =>
      NoteType.values.firstWhere((t) => t.name == _noteTypeName);

  /// Only bundled cases whose id starts with this run. Default va_, the 40
  /// holdout; CASE_PREFIX=adm_ runs the admission set.
  static const String _casePrefix =
      String.fromEnvironment('CASE_PREFIX', defaultValue: 'va_');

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

  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    // Hold the screen on for the whole run. With the screen off OxygenOS
    // killed the app mid-run (2026-09-13, 21:24, 'has died: fg BKUP',
    // 16 of 40 rows in), the same way encounter_screen holds it while a
    // note generates.
    await WakelockPlus.enable();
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
        const backendName = String.fromEnvironment('BACKEND');
        final loaded = backendName == 'gpu'
            ? await _llmService.loadModel(backend: PreferredBackend.gpu)
            : await _llmService.loadModel();
        _say('backend: ${backendName == 'gpu' ? 'GPU' : 'CPU'}');
        if (!loaded) {
          _say('MODEL LOAD FAILED: ${_llmService.debugInfo}');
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

      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/debug_captures');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // Resume: append to the newest existing file and skip ids already in
      // it. A two-hour run WILL be interrupted — a USB drop killed this at
      // case 22 on 2026-08-29 — and redoing 22 cases at 3 minutes each to
      // reach case 23 is an hour of nothing.
      final existing = dir
          .listSync()
          .whereType<File>()
          .where(
            (f) => _armLabel.isEmpty
                // An unlabelled run resumes only unlabelled files:
                // multipass_arm_ followed directly by the timestamp.
                ? RegExp(r'multipass_arm_\d{4}-').hasMatch(f.path)
                : f.path.contains(_filePrefix),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      final File outFile;
      final done = <String>{};
      if (existing.isNotEmpty) {
        outFile = existing.last;
        for (final line in outFile.readAsLinesSync()) {
          if (line.trim().isEmpty) continue;
          final id = (jsonDecode(line) as Map)['id'] as String?;
          if (id != null) done.add(id);
        }
        _say('resuming ${outFile.uri.pathSegments.last}, '
            '${done.length} already done');
      } else {
        final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
        outFile = File('${dir.path}/$_filePrefix$stamp.jsonl');
      }
      _say('${ids.length - done.length} cases to run -> ${outFile.path}');

      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        if (done.contains(id)) continue;
        final progress = '[${i + 1}/${ids.length}] $id';
        final transcript =
            await rootBundle.loadString('assets/harness_cases/$id.txt');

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
        final rendered = output.isEmpty ? '' : renderNote(output);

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
          'runtime': 'litertlm-android-cpu-multipass',
          'sampler': 'topk1-topp1.0-t0.1',
          'finishedAt': DateTime.now().toIso8601String(),
        };
        outFile.writeAsStringSync(
          '${jsonEncode(row)}\n',
          mode: FileMode.append,
          flush: true,
        );

        final secs = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
        _say('$progress ${transcript.length}c -> ${rendered.length}c '
            'in ${secs}s${error != null ? " ERROR: $error" : ""}');
      }
      _say('DONE — pull with adb from debug_captures/.');
    } finally {
      await GenerationForegroundService.stop();
      await WakelockPlus.disable();
      if (mounted) setState(() => _running = false);
    }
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
            Text(_status, style: Theme.of(context).textTheme.bodySmall),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: _log.length,
                itemBuilder: (_, i) => Text(
                  _log[_log.length - 1 - i],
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
