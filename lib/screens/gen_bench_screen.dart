import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:sensorium/screens/dev_log.dart';
import 'package:sensorium/screens/long_dev_run.dart';
import 'package:sensorium/services/capture/jsonl_sink.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';

/// DEV-ONLY: measure note-generation wall-clock against transcript length.
///
/// Answers "how long does the clinician wait?" across the range a real visit
/// can produce, and specifically brackets the 17,000-char single-pass ceiling
/// in TranscriptChunker, where the app switches to map-reduce (N chunk
/// generations + a merge) and the cost model changes shape.
///
/// Drives the REAL [NoteGenerationService.generateFromTranscript] path so
/// map-reduce is genuinely exercised, not simulated.
///
/// Results are appended to `debug_captures/gen_bench_*.jsonl` ONE LINE PER
/// CASE, flushed immediately, so a crash or a kill at case 6 still leaves
/// cases 1-5 on disk. Export with the home-screen download button.
///
/// The bundled `assets/bench_transcripts/` are real clinical transcripts used
/// for measurement only — do NOT ship them; revert the pubspec asset entry
/// after measuring.
class GenBenchScreen extends StatefulWidget {
  const GenBenchScreen({super.key});

  @override
  State<GenBenchScreen> createState() => _GenBenchScreenState();
}

class _BenchCase {
  const _BenchCase(this.asset, this.chars, this.convMinutes);
  final String asset;
  final int chars;
  final double convMinutes;
}

/// Smallest first, so early results land even if a long case stalls.
const _cases = <_BenchCase>[
  _BenchCase('assets/bench_transcripts/bench_04799.txt', 4799, 5.3),
  _BenchCase('assets/bench_transcripts/bench_09083.txt', 9083, 10),
  _BenchCase('assets/bench_transcripts/bench_13517.txt', 13517, 14.9),
  _BenchCase('assets/bench_transcripts/bench_16485.txt', 16485, 18.1),
  _BenchCase('assets/bench_transcripts/bench_19013.txt', 19013, 20.9),
  _BenchCase('assets/bench_transcripts/bench_26978.txt', 26978, 29.7),
];

class _GenBenchScreenState extends State<GenBenchScreen> {
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService = LlmService(_modelManager);
  late final NoteGenerationService _noteGen = NoteGenerationService(
    _llmService,
  );

  bool _running = false;
  bool _modelReady = false;
  final DevLog _log = DevLog('genbench');

  void _say(String line) {
    _log.say(line);
    if (mounted) setState(() {});
  }

  Future<void> _run() async {
    // Held on for the whole run: with the screen off OxygenOS killed
    // the app mid-run (2026-09-13, 16 of 40 rows in). This screen did
    // not take the wakelock at all until 2026-09-23.
    // The guard is OUTSIDE the hold: a second tap that returned from
    // inside it would release the wakelock while the first run was still
    // going, which is worse than not holding it at all.
    if (_running) return;
    setState(() => _running = true);
    await LongDevRun.holdScreenOn(() async {
      try {
        if (!_modelReady) {
          _say('Loading model...');
          await _modelManager.loadSelection();
          await _modelManager.downloadModel();
          final loaded = await _llmService.loadModel();
          if (!loaded) {
            _say('MODEL LOAD FAILED: ${_llmService.debugInfo}');
            setState(() => _running = false);
            return;
          }
          _modelReady = true;
          _say('Model ready.');
        }

        final sink = await JsonlSink.open('gen_bench_');
        _say('Writing ${sink.file.path}');

        for (var i = 0; i < _cases.length; i++) {
          final c = _cases[i];
          _say(
            '[${i + 1}/${_cases.length}] ${c.chars} chars '
            '(~${c.convMinutes} min) — generating...',
          );

          // The bench corpus is real clinical text and is NOT shipped, so the
          // assets are usually absent. Report and skip rather than crash.
          String transcript;
          try {
            transcript = await rootBundle.loadString(c.asset);
          } on Object catch (_) {
            _say(
              '[${i + 1}/${_cases.length}] MISSING asset ${c.asset} — '
              're-stage assets/bench_transcripts/ and add the pubspec entry '
              'to run this benchmark.',
            );
            continue;
          }
          final sw = Stopwatch()..start();
          var outChars = 0;
          String? error;
          try {
            await for (final _ in _noteGen.generateFromTranscript(
              transcript,
              noteType: noteTypeFromDefine(
                const String.fromEnvironment('NOTE_TYPE'),
              ),
            )) {
              // Drain the stream; the capture holds the text.
            }
            outChars = _noteGen.currentOutput.length;
          } on Object catch (e) {
            error = e.toString();
          }
          sw.stop();

          final cap = _noteGen.lastCapture;
          final row = <String, dynamic>{
            'asset': c.asset.split('/').last,
            'transcriptChars': transcript.length,
            'estConversationMinutes': c.convMinutes,
            'wallClockMs': sw.elapsedMilliseconds,
            'captureDurationMs': cap?.durationMs,
            'usedMapReduce': cap?.usedMapReduce,
            'chunkCount': cap?.chunkPrompts.length,
            'outputChars': outChars,
            'repetitionDetected': cap?.repetitionDetected,
            'error': error,
            'finishedAt': DateTime.now().toIso8601String(),
          };
          // ONE LINE PER CASE, flushed now — a kill mid-run keeps prior cases.
          sink.append(row);

          final secs = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
          _say(
            '[${i + 1}/${_cases.length}] ${c.chars} chars -> ${secs}s'
            '${cap?.usedMapReduce ?? false ? " (map-reduce, "
                      "${cap?.chunkPrompts.length} chunks)" : " (single-pass)"}'
            '${error != null ? " ERROR: $error" : ""}',
          );
        }
        _say('DONE — export with the home-screen download button.');
      } finally {
        if (mounted) setState(() => _running = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Generation benchmark (dev)')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_log.status, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _running ? null : _run,
              child: Text(_running ? 'Running...' : 'Run benchmark'),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: ListView.builder(
                itemCount: _log.lines.length,
                itemBuilder: (_, i) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    _log.lines[_log.lines.length - 1 - i],
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
