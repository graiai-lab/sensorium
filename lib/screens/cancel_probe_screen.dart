import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/screens/dev_log.dart';
import 'package:sensorium/screens/long_dev_run.dart';
import 'package:sensorium/services/capture/jsonl_sink.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/multipass_note.dart';

/// DEV-ONLY: what does a multipass conversation do on the turn AFTER a
/// `stopGeneration()`?
///
/// WHY THIS EXISTS
/// Phone multipass run, 2026-09-17: the loop guard stopped a turn in two of
/// 40 cases (va_P829 Interval History, va_Y484 Physical Exam) and every
/// later turn of those conversations came back with 0 tokens in 1-3 ms and
/// no error, so the notes lost their remaining sections silently. This
/// reproduces that with the same library calls `LlmService` makes
/// (`createChat`, `addQueryChunk`, `generateChatResponseAsync`,
/// `stopGeneration`), stopping turn 1 at a fixed token instead of waiting
/// for a loop, and records what turns 2 and 3 return.
///
///   flutter build apk --debug --dart-define=START_ROUTE=/cancel-probe \
///     --dart-define=AUTORUN=1 [--dart-define=CANCEL_ARM=<arm>]
///
/// Arms (one variable each, against `stop`):
///   stop    - stopGeneration() at token 30 of turn 1, then ask on.
///   nostop  - control: no stop; turns 2 and 3 must produce text.
///
/// Writes `debug_captures/cancel_probe_*.jsonl`, one line per turn, flushed.
class CancelProbeScreen extends StatefulWidget {
  const CancelProbeScreen({super.key});

  @override
  State<CancelProbeScreen> createState() => _CancelProbeScreenState();
}

class _CancelProbeScreenState extends State<CancelProbeScreen> {
  static const String _autorunRaw = String.fromEnvironment('AUTORUN');
  static const String _arm = String.fromEnvironment(
    'CANCEL_ARM',
    defaultValue: 'stop',
  );

  static const String _chatKind = String.fromEnvironment(
    'CANCEL_CHAT',
    defaultValue: 'create',
  );

  /// The shortest bundled transcript (5577 chars), to keep prefill short.
  static const String _caseId = 'va_L538';
  static const int _stopAt = 30;
  static const int _turns = 3;

  final ModelManager _modelManager = ModelManager();
  bool _running = false;
  final DevLog _log = DevLog('cancelprobe');

  void _say(String line) {
    _log.say(line);
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    if (_autorunRaw == 'true' || _autorunRaw == '1') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    // One copy of the enable/disable pairing, released in a finally
    // inside the helper however the run ends.
    await LongDevRun.holdScreenOn(() async {
      try {
        FlutterEdgeAi.logLevel = EdgeAiLogLevel.info;
        _say('arm=$_arm chat=$_chatKind case=$_caseId stopAt=$_stopAt');
        await _modelManager.loadSelection();
        await _modelManager.downloadModel();
        final model = await FlutterEdgeAi.getActiveModel(
          maxTokens: 8192,
          preferredBackend: PreferredBackend.cpu,
        );
        _say('model loaded');

        final sink = await JsonlSink.open(
          'cancel_probe_${_arm}_${_chatKind}_',
        );

        final transcript = await rootBundle.loadString(
          'assets/harness_cases/$_caseId.txt',
        );
        final probes = await multipassProbesFor(NoteType.outpatientFollowup);
        // Same sampler and model type as LlmService.openConversation.
        // CANCEL_CHAT=open uses openChat (a virtual session whose history
        // is held in Dart and replayed when the native conversation is
        // rebuilt) instead of createChat (one native conversation).
        final chat = _chatKind == 'open'
            ? await model.openChat(
                temperature: 0.1,
                // Explicit: unset sampling now comes from the model file.
                // flutter_gemma 1.x's defaults.
                topK: 1,
                randomSeed: 1,
                modelType: ModelType.gemmaIt,
              )
            // The probe's other arm is createChat on purpose: it measures
            // the single-native-conversation path, deprecated in
            // flutter_edge_ai 2.6.0 and removed in 3.0.0.
            // ignore: deprecated_member_use
            : await model.createChat(
                temperature: 0.1,
                // Explicit: unset sampling now comes from the model file.
                // flutter_gemma 1.x's defaults.
                topK: 1,
                randomSeed: 1,
                modelType: ModelType.gemmaIt,
              );

        for (var j = 0; j < _turns; j++) {
          final p = probes[j];
          final sw = Stopwatch()..start();
          final text = StringBuffer();
          var n = 0;
          var stopCalledAt = -1;
          var tokensAfterStop = 0;
          String? error;
          try {
            await chat.addQueryChunk(
              Message.text(
                text: turnMessage(
                  index: j,
                  transcript: transcript,
                  instruction: p.instruction,
                ),
                isUser: true,
              ),
            );
            await for (final r in chat.generateChatResponseAsync()) {
              if (r is! TextResponse) continue;
              n++;
              if (stopCalledAt >= 0) {
                tokensAfterStop++;
                continue;
              }
              text.write(r.token);
              if (_arm == 'stop' && j == 0 && n == _stopAt) {
                stopCalledAt = n;
                await chat.stopGeneration();
              }
            }
          } on Object catch (e) {
            error = e.toString();
          }
          final row = <String, dynamic>{
            'arm': _arm,
            'chat': _chatKind,
            'case': _caseId,
            'turn': j,
            'section': p.section,
            'tokens': n,
            'stopCalledAt': stopCalledAt,
            'tokensAfterStop': tokensAfterStop,
            'elapsedMs': sw.elapsedMilliseconds,
            'error': error,
            'text': text.toString(),
            'finishedAt': DateTime.now().toIso8601String(),
          };
          sink.append(row);
          _say(
            'turn $j ${p.section}: $n tokens, ${sw.elapsedMilliseconds} ms, '
            'stopAt=$stopCalledAt afterStop=$tokensAfterStop error=$error',
          );
        }
        _say('DONE -> ${sink.file.path}');
      } on Object catch (e) {
        _say('FAILED: $e');
      } finally {
        if (mounted) setState(() => _running = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Cancel probe ($_arm)')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: _running ? null : _run,
              child: Text(_running ? 'Running...' : 'Run'),
            ),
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
