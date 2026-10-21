import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:sensorium/services/app_paths.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// Standalone test screen: benchmark Gemma-3n-E4B audio-to-text on-device.
///
/// Loads bundled PCM 16kHz 16-bit mono WAV clips, feeds them to Gemma with
/// "transcribe verbatim" prompt via flutter_gemma's audio modality, and
/// displays transcripts + wall-clock timings so we can judge viability.
///
/// IMPORTANT: load this screen BEFORE the main Gemma model has been loaded
/// for note generation — audio support requires a different model
/// initialization and we don't want to contend with it.
class GemmaAsrTestScreen extends StatefulWidget {
  const GemmaAsrTestScreen({super.key});

  @override
  State<GemmaAsrTestScreen> createState() => _GemmaAsrTestScreenState();
}

class _Clip {
  const _Clip({
    required this.label,
    required this.assetPath,
    required this.durationS,
  });
  final String label;
  final String assetPath;
  final int durationS;
}

const _clips = <_Clip>[
  _Clip(
    label: 'primock57 (30s, phone GP)',
    assetPath: 'assets/test_audio/primock57_30s.wav',
    durationS: 30,
  ),
  _Clip(
    label: 'nazmulkazi (30s, psychiatric)',
    assetPath: 'assets/test_audio/nazmulkazi_30s.wav',
    durationS: 30,
  ),
  _Clip(
    label: 'figshare-osce (30s, OSCE exam)',
    assetPath: 'assets/test_audio/figshare_osce_30s.wav',
    durationS: 30,
  ),
  _Clip(
    label: 'figshare-osce (60s, OSCE exam)',
    assetPath: 'assets/test_audio/figshare_osce_60s.wav',
    durationS: 60,
  ),
];

class _Result {
  _Result({
    required this.clip,
    required this.wallMs,
    required this.transcript,
    this.error,
  });
  final _Clip clip;
  final int wallMs;
  final String transcript;
  final String? error;
  double get rtf => wallMs / 1000.0 / clip.durationS;
}

class _GemmaAsrTestScreenState extends State<GemmaAsrTestScreen> {
  InferenceModel? _model;
  bool _modelLoading = false;
  bool _modelReady = false;
  String _status = 'Gemma audio model not loaded';
  final _results = <_Result>[];
  bool _running = false;
  File? _outFile;

  @override
  void dispose() {
    unawaited(_model?.close());
    super.dispose();
  }

  Future<void> _loadModel() async {
    if (_modelLoading || _modelReady) return;
    setState(() {
      _modelLoading = true;
      _status = 'Checking for installed model…';
    });
    try {
      if (!FlutterEdgeAi.hasActiveModel()) {
        setState(() {
          _status = 'No active model — installing via ModelManager…';
        });
        final mgr = ModelManager();
        await mgr.downloadModel();
        if (mgr.status != ModelStatus.downloaded) {
          setState(() {
            _modelLoading = false;
            _status = 'Install failed: ${mgr.errorMessage ?? "unknown"}';
          });
          return;
        }
      }

      setState(() {
        _status = 'Loading Gemma with supportAudio: true…';
      });
      final m = await FlutterEdgeAi.getActiveModel(
        maxTokens: 4096,
        preferredBackend: PreferredBackend.gpu,
        supportAudio: true,
      );
      setState(() {
        _model = m;
        _modelReady = true;
        _modelLoading = false;
        _status = 'Model ready (GPU backend, 4096 ctx, audio enabled)';
      });
    } on Object catch (e) {
      setState(() {
        _modelLoading = false;
        _status = 'Model load failed: $e';
      });
    }
  }

  /// Read a WAV asset and return its full bytes (header + PCM).
  /// flutter_gemma's native side uses miniaudio to decode, which needs the
  /// RIFF header for sample-rate / bit-depth / channel info.
  Future<Uint8List> _loadWavFromAsset(String assetPath) async {
    final bytes = await rootBundle.load(assetPath);
    return bytes.buffer.asUint8List();
  }

  Future<void> _runClip(_Clip clip) async {
    if (_model == null) return;
    final wav = await _loadWavFromAsset(clip.assetPath);

    final chat = await _model!.createChat(
      temperature: 0,
      // flutter_edge_ai 2.2+ takes unset sampling from the model file;
      // these are flutter_gemma 1.x's defaults, which every number here used.
      topK: 1,
      randomSeed: 1,
      supportAudio: true,
      modelType: ModelType.gemmaIt,
    );

    final stopwatch = Stopwatch()..start();
    _Result? result;
    try {
      await chat.addQueryChunk(
        Message(
          text:
              'Transcribe the following medical consultation '
              'verbatim, including all spoken words and fillers.',
          audioBytes: wav,
          isUser: true,
        ),
      );
      final buffer = StringBuffer();
      await for (final response in chat.generateChatResponseAsync()) {
        if (response is TextResponse) {
          buffer.write(response.token);
        }
      }
      stopwatch.stop();
      result = _Result(
        clip: clip,
        wallMs: stopwatch.elapsedMilliseconds,
        transcript: buffer.toString().trim(),
      );
    } on Object catch (e) {
      stopwatch.stop();
      result = _Result(
        clip: clip,
        wallMs: stopwatch.elapsedMilliseconds,
        transcript: '',
        error: '$e',
      );
    } finally {
      try {
        await chat.session.close();
      } on Object catch (_) {}
    }

    setState(() => _results.add(result!));
    await _appendResultToFile(result);
  }

  Future<void> _appendResultToFile(_Result r) async {
    final f = _outFile;
    if (f == null) return;
    final record = <String, dynamic>{
      'clip': r.clip.label,
      'asset': r.clip.assetPath,
      'duration_s': r.clip.durationS,
      'wall_ms': r.wallMs,
      'rtf': r.rtf,
      'transcript': r.transcript,
      if (r.error != null) 'error': r.error,
    };
    try {
      await f.writeAsString(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
      debugPrint('Appended result to ${f.path}');
    } on Object catch (e) {
      debugPrint('Failed to append result: $e');
    }
  }

  Future<void> _runAll() async {
    if (_running || !_modelReady) return;
    setState(() {
      _running = true;
      _results.clear();
      _status = 'Running all clips…';
    });

    final dir = await AppPaths.documents();
    final ts = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '')
        .replaceAll('.', '')
        .substring(0, 15);
    _outFile = File('${dir.path}/gemma_asr_results_$ts.jsonl');
    debugPrint('Writing results incrementally to ${_outFile!.path}');
    setState(() {
      _status = 'Writing results to ${_outFile!.path}';
    });

    for (final clip in _clips) {
      setState(() => _status = 'Running: ${clip.label}');
      await _runClip(clip);
    }
    setState(() {
      _running = false;
      _status = 'Done. ${_results.length} results → ${_outFile!.path}';
    });
  }

  String get _copyText {
    final sb = StringBuffer('Gemma-3n-E4B audio ASR — on-device test\n\n');
    for (final r in _results) {
      sb
        ..writeln('=== ${r.clip.label} ===')
        ..writeln('  audio: ${r.clip.durationS}s')
        ..writeln(
          '  wall:  ${r.wallMs / 1000.0} s '
          '(RTF ${r.rtf.toStringAsFixed(2)})',
        );
      if (r.error != null) {
        sb.writeln('  ERROR: ${r.error}');
      } else {
        sb.writeln('  transcript: ${r.transcript}');
      }
      sb.writeln();
    }
    return sb.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Gemma ASR Test')),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                _status,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 14,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _modelReady || _modelLoading ? null : _loadModel,
                    child: Text(
                      _modelReady
                          ? 'Model loaded'
                          : _modelLoading
                          ? 'Loading…'
                          : 'Load Gemma (audio)',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: (!_modelReady || _running) ? null : _runAll,
                    child: Text(_running ? 'Running…' : 'Run All Clips'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_results.isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Copy all results'),
                  onPressed: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          _copyText.substring(
                            0,
                            _copyText.length.clamp(0, 400),
                          ),
                        ),
                      ),
                    );
                    // User can also long-press result text to copy.
                  },
                ),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: _results.length,
                itemBuilder: (ctx, i) {
                  final r = _results[i];
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.clip.label,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'audio=${r.clip.durationS}s  '
                            'wall=${(r.wallMs / 1000.0).toStringAsFixed(1)}s  '
                            'rtf=${r.rtf.toStringAsFixed(2)}',
                          ),
                          const SizedBox(height: 4),
                          if (r.error != null)
                            Text(
                              'ERROR: ${r.error}',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            )
                          else
                            SelectableText(
                              r.transcript.isEmpty ? '(empty)' : r.transcript,
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
