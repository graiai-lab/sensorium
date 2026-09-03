import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/section_probes.dart';

/// DEV-ONLY: generate ONE section at a time, on device, with a minimal prompt.
///
/// Deliberately does NOT go through NoteGenerationService. No palette, no rule
/// blocks, no renderer, no map-reduce. Transcript plus one instruction,
/// straight into the model, so the output is attributable to that instruction
/// and nothing else.
///
/// Writes `debug_captures/section_<Section>_<variant>_<stamp>.jsonl`, one line
/// per case, flushed on every write, and resumes into the newest matching file
/// so an interrupted run does not repeat completed cases.
///
/// Reached with:
///   flutter run --dart-define=START_ROUTE=/section-probe
class SectionProbeScreen extends StatefulWidget {
  const SectionProbeScreen({super.key});

  @override
  State<SectionProbeScreen> createState() => _SectionProbeScreenState();
}

class _SectionProbeScreenState extends State<SectionProbeScreen> {
  final ModelManager _modelManager = ModelManager();
  late final LlmService _llmService = LlmService(_modelManager);

  /// How many cases per sweep. Eight keeps one section under ~10 minutes so
  /// prompt wording can actually be iterated; the full 40 is for confirming.
  static const int _caseLimit = 8;

  bool _running = false;
  bool _modelReady = false;
  String _status = 'Idle';
  /// A&P by default: it is the section clinicians read first and the
  /// one the whole-note run damaged most.
  SectionProbe _probe =
      probeFor('Assessment and Plan', 'v0') ?? baselineProbes.last;
  final List<String> _log = [];

  void _say(String line) {
    debugPrint('[sectionprobe] $line');
    if (!mounted) return;
    setState(() {
      _status = line;
      if (_log.length > 200) _log.removeAt(0);
      _log.add(line);
    });
  }

  Future<List<String>> _caseIds() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final ids = manifest
        .listAssets()
        .where((k) =>
            k.startsWith('assets/harness_cases/') && k.endsWith('.txt'))
        .map((k) => k.split('/').last.replaceAll('.txt', ''))
        .toList()
      ..sort();
    return ids.take(_caseLimit).toList();
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    final probe = _probe;

    try {
      if (!_modelReady) {
        _say('Loading model...');
        await _modelManager.loadSelection();
        await _modelManager.downloadModel();
        if (!await _llmService.loadModel()) {
          _say('MODEL LOAD FAILED: ${_llmService.debugInfo}');
          return;
        }
        _modelReady = true;
        _say('Model ready.');
      }

      final ids = await _caseIds();
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/debug_captures');
      if (!dir.existsSync()) dir.createSync(recursive: true);

      final bare = probe.section.replaceAll(RegExp('[^A-Za-z]'), '');
      final slug = '${bare}_${probe.variant}';
      final existing = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('section_$slug'))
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
        _say('resuming ${outFile.uri.pathSegments.last}, ${done.length} done');
      } else {
        final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
        outFile = File('${dir.path}/section_${slug}_$stamp.jsonl');
      }

      _say('${probe.section}/${probe.variant} — '
          '${probe.instructionWords} words of instruction — '
          '${ids.length - done.length} cases');

      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        if (done.contains(id)) continue;
        final transcript =
            await rootBundle.loadString('assets/harness_cases/$id.txt');
        final prompt = probe.build(transcript);

        final sw = Stopwatch()..start();
        var out = '';
        String? error;
        try {
          out = await _llmService.generate(prompt);
        } on Object catch (e) {
          error = e.toString();
        }
        sw.stop();

        outFile.writeAsStringSync(
          '${jsonEncode(<String, dynamic>{
            'id': id,
            'section': probe.section,
            'variant': probe.variant,
            'instruction': probe.instruction,
            'instructionWords': probe.instructionWords,
            'transcriptChars': transcript.length,
            'promptChars': prompt.length,
            'wallClockMs': sw.elapsedMilliseconds,
            'outputChars': out.length,
            'output': out,
            'repetitionDetected': _llmService.repetitionDetected,
            'error': error,
            'finishedAt': DateTime.now().toIso8601String(),
          })}\n',
          mode: FileMode.append,
          flush: true,
        );

        final secs = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
        _say('[${i + 1}/${ids.length}] $id -> ${out.length}c in ${secs}s'
            '${error != null ? " ERROR: $error" : ""}');
      }
      _say('DONE — pull debug_captures/section_$slug*.jsonl');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  /// Start without a tap, so the probe can run on a display nobody is
  /// driving. Set with --dart-define=AUTORUN=1.
  // bool.fromEnvironment only accepts the literal 'true'. Passing
  // AUTORUN=1 silently yields false, which is how the first GPU run
  // sat on the Start button for a build and an install.
  static const String _autorunRaw =
      String.fromEnvironment('AUTORUN');
  static bool get _autorun =>
      _autorunRaw == 'true' || _autorunRaw == '1';

  @override
  void initState() {
    super.initState();
    if (_autorun) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Section probe (one section only)'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButton<SectionProbe>(
              value: _probe,
              isExpanded: true,
              onChanged: _running
                  ? null
                  : (p) => setState(() => _probe = p ?? _probe),
              items: [
                for (final p in allProbes)
                  DropdownMenuItem(
                    value: p,
                    child: Text('${p.section} / ${p.variant} '
                        '(${p.instructionWords}w)'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_probe.instruction,
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _running ? null : _run,
              child: Text(_running
                  ? 'Running...'
                  : 'Run $_caseLimit cases: ${_probe.section}'),
            ),
            const SizedBox(height: 12),
            Text(_status, style: Theme.of(context).textTheme.titleSmall),
            const Divider(),
            Expanded(
              child: ListView(
                reverse: true,
                children: [
                  for (final line in _log.reversed)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(line,
                          style: const TextStyle(
                              fontFamily: 'monospace', fontSize: 11)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
