import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:sensorium/screens/dev_log.dart';
import 'package:sensorium/screens/long_dev_run.dart';
import 'package:sensorium/services/app_paths.dart';
import 'package:sensorium/services/asr/conversation_asr_service.dart';
import 'package:sensorium/services/capture/jsonl_sink.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/llm/note_generation_service.dart';

/// DEV-ONLY: conversation ASR speed, memory and text on the phone.
///
/// Feeds the REAL [ConversationAsrService] the pieces of a phone-style cut,
/// one after another as fast as it takes them, so the run measures whether
/// the three models together keep up with speech, how much memory they hold,
/// and whether the phone writes the text the desktop harness scored.
///
/// The pieces come from `tool/build_asr_bench.py` (ossicles' phone cut,
/// pushed to `<appDocs>/asr_bench/`): `manifest.jsonl`, one line per piece
/// (`id`, `file_id`, `seg`, `n_samples`, `path`), and each piece as raw
/// 16 kHz float32 little-endian samples, the exact values the harness
/// decoded.
///
/// One row per piece goes to `debug_captures/asr_bench_*.jsonl`, flushed
/// at once: the three models' texts, the fused text, each model's time,
/// and the process's resident memory (VmRSS) and its peak (VmHWM). A
/// stopped run resumes at the first piece not yet written.
///
/// Build with `--dart-define=START_ROUTE=/asr-bench --dart-define=AUTORUN=1`
/// to run with no UI driving.
///
/// Note arm: `--dart-define=BENCH_ONLY=<id prefix>` decodes only the pieces
/// whose id starts with it, and `--dart-define=BENCH_NOTE=keep` (or `free`)
/// then writes a note from their fused transcript with Gemma
/// (`--dart-define=NOTE_TYPE=<type>`), the speech models still loaded as an
/// encounter leaves them (`keep`) or freed first (`free`). Its row records
/// the note's time and length and the process's and phone's memory before
/// and after. Such a run writes `asr_note_<arm>_*.jsonl`.
///
/// `--dart-define=BENCH_AGAIN=1` then closes Gemma and loads the speech
/// models again, as an encounter does when Record is pressed after a note,
/// and decodes the same pieces again (ids `<id>#after-note`). Its
/// `gemma-unload` row records the close's time and memory. Until 2026-12-12
/// Gemma stayed loaded here, as it did in the app, and Android killed 49
/// processes in 3 s.
///
/// The note journals its turns in a folder of its own run, so it never
/// replays another run's note; its row counts the turns and any replayed by
/// a resume of the same run.
class AsrBenchScreen extends StatefulWidget {
  const AsrBenchScreen({super.key});

  @override
  State<AsrBenchScreen> createState() => _AsrBenchScreenState();
}

/// The phone's available memory and free swap, in kB, from /proc/meminfo.
Map<String, int?> systemMemoryKb() {
  final out = <String, int?>{'MemAvailable': null, 'SwapFree': null};
  try {
    for (final line in File('/proc/meminfo').readAsLinesSync()) {
      for (final key in out.keys.toList()) {
        if (line.startsWith('$key:')) {
          out[key] = int.tryParse(
            line.substring(key.length + 1).trim().split(RegExp(r'\s+')).first,
          );
        }
      }
    }
  } on FileSystemException {
    // Not Linux-like: leave the values unknown.
  }
  return out;
}

/// Resident and peak resident memory of this process, in kB, from
/// /proc/self/status (every isolate and every native model is in it).
Map<String, int?> processMemoryKb() {
  final out = <String, int?>{'VmRSS': null, 'VmHWM': null};
  try {
    for (final line in File('/proc/self/status').readAsLinesSync()) {
      for (final key in out.keys.toList()) {
        if (line.startsWith('$key:')) {
          out[key] = int.tryParse(
            line.substring(key.length + 1).trim().split(RegExp(r'\s+')).first,
          );
        }
      }
    }
  } on FileSystemException {
    // Not Linux-like: leave the values unknown.
  }
  return out;
}

/// The fused text of each piece in [ids], in that order, read from the
/// piece rows of [file]; null when any of them has no row.
///
/// A resumed run decodes only the pieces its file lacks, so the texts of
/// the others exist only in the file. Before this, the note was written from
/// the pieces decoded since the resume alone: with every piece done, from an
/// empty transcript, and nothing said.
@visibleForTesting
List<String>? fusedTexts(File file, List<String> ids) {
  final byId = <String, String>{};
  for (final line in file.readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final row = jsonDecode(line) as Map<String, dynamic>;
    if (row['kind'] == 'piece') {
      byId[row['id'] as String] = row['fused'] as String;
    }
  }
  final out = <String>[];
  for (final id in ids) {
    final text = byId[id];
    if (text == null) return null;
    out.add(text);
  }
  return out;
}

class _AsrBenchScreenState extends State<AsrBenchScreen> {
  static const String _autorunRaw = String.fromEnvironment('AUTORUN');
  static const String _only = String.fromEnvironment('BENCH_ONLY');
  static const String _noteArm = String.fromEnvironment('BENCH_NOTE');
  static const String _againRaw = String.fromEnvironment('BENCH_AGAIN');

  final ConversationAsrService _asr = ConversationAsrService();
  bool _running = false;
  final DevLog _log = DevLog('asrbench');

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

  @override
  void dispose() {
    _asr.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    await LongDevRun.holdScreenOn(() async {
      try {
        final docs = await AppPaths.documents();
        final bench = Directory('${docs.path}/asr_bench');
        final manifest = File('${bench.path}/manifest.jsonl');
        if (!manifest.existsSync()) {
          _say('NO ${manifest.path}: push the bundle first');
          return;
        }
        final pieces = manifest
            .readAsLinesSync()
            .where((l) => l.trim().isNotEmpty)
            .map((l) => jsonDecode(l) as Map<String, dynamic>)
            .where((p) => (p['id'] as String).startsWith(_only))
            .toList();
        if (_noteArm != '' && _noteArm != 'keep' && _noteArm != 'free') {
          _say('BENCH_NOTE must be keep or free; got $_noteArm');
          return;
        }

        final sink = await JsonlSink.openOrResume(
          _noteArm == '' ? 'asr_bench_' : 'asr_note_${_noteArm}_',
        );
        _say('Writing ${sink.name}; ${sink.done.length} done already');

        if (!await _initAsr(sink, 'init')) return;
        final fused = await _decodePieces(sink, pieces, bench, '');
        if (fused == null) return;
        if (_noteArm != '') {
          final llm = await _writeNote(sink, fused.join(' '));
          if (llm != null && (_againRaw == 'true' || _againRaw == '1')) {
            if (!await _unloadGemma(sink, llm)) return;
            _say('loading the speech models again');
            if (!await _initAsr(sink, 'init-after-note')) return;
            if (await _decodePieces(sink, pieces, bench, '#after-note') ==
                null) {
              return;
            }
          }
          llm?.dispose();
        }
        _say('DONE ${sink.name}');
      } on Object catch (e, st) {
        _say('ERROR $e\n$st');
      } finally {
        if (mounted) setState(() => _running = false);
      }
    });
  }

  /// Loads the speech models and records the time and memory it took.
  Future<bool> _initAsr(JsonlSink sink, String kind) async {
    final before = {...processMemoryKb(), ...systemMemoryKb()};
    final initWatch = Stopwatch()..start();
    final ok = await _asr.initialize();
    initWatch.stop();
    final after = {...processMemoryKb(), ...systemMemoryKb()};
    _say(
      '$kind ${ok ? "ok" : "FAILED"} in ${initWatch.elapsedMilliseconds} '
      'ms; RSS ${before['VmRSS']} -> ${after['VmRSS']} kB',
    );
    if (!ok) return false;
    sink.append({
      'id': '$kind@${DateTime.now().toIso8601String()}',
      'kind': kind,
      'initMs': initWatch.elapsedMilliseconds,
      'rssBeforeKb': before['VmRSS'],
      'rssAfterKb': after['VmRSS'],
      'hwmKb': after['VmHWM'],
      'memAvailableKb': after['MemAvailable'],
      'swapFreeKb': after['SwapFree'],
    });
    return true;
  }

  /// Closes Gemma, as Record does in an encounter, and records the time and
  /// memory it took.
  Future<bool> _unloadGemma(JsonlSink sink, LlmService llm) async {
    final before = {...processMemoryKb(), ...systemMemoryKb()};
    final watch = Stopwatch()..start();
    final ok = await llm.unloadModel();
    watch.stop();
    final after = {...processMemoryKb(), ...systemMemoryKb()};
    _say(
      'Gemma ${ok ? "closed" : "CLOSE FAILED: ${llm.debugInfo}"} in '
      '${watch.elapsedMilliseconds} ms; RSS ${before['VmRSS']} -> '
      '${after['VmRSS']} kB',
    );
    sink.append({
      'id': 'gemma-unload@${DateTime.now().toIso8601String()}',
      'kind': 'gemma-unload',
      'ok': ok,
      'unloadMs': watch.elapsedMilliseconds,
      'rssBeforeKb': before['VmRSS'],
      'rssAfterKb': after['VmRSS'],
      'memAvailableBeforeKb': before['MemAvailable'],
      'memAvailableKb': after['MemAvailable'],
      'swapFreeKb': after['SwapFree'],
      if (!ok) 'error': llm.debugInfo,
    });
    return ok;
  }

  /// Decodes the [pieces] not yet in [sink] (ids suffixed with [suffix]) and
  /// returns the fused texts of all of them in order, from the file (see
  /// [fusedTexts]), or null when a piece does not match its manifest.
  Future<List<String>?> _decodePieces(
    JsonlSink sink,
    List<Map<String, dynamic>> pieces,
    Directory bench,
    String suffix,
  ) async {
    var audioMs = 0;
    var decodeMs = 0;
    for (var i = 0; i < pieces.length; i++) {
      final piece = pieces[i];
      final id = '${piece['id']}$suffix';
      if (sink.done.contains(id)) continue;
      final bytes = File(
        '${bench.path}/${piece['path']}',
      ).readAsBytesSync();
      final samples = Float32List.view(
        Uint8List.fromList(bytes).buffer,
      );
      if (samples.length != piece['n_samples']) {
        _say(
          '$id: ${samples.length} samples, manifest says '
          '${piece['n_samples']}; stopping',
        );
        return null;
      }
      final pieceMs = samples.length * 1000 ~/ 16000;
      final watch = Stopwatch()..start();
      final segment = await _asr.processSegment(
        samples,
        Duration.zero,
        Duration(milliseconds: pieceMs),
      );
      watch.stop();
      final mem = {...processMemoryKb(), ...systemMemoryKb()};
      sink.append({
        'id': id,
        'kind': 'piece',
        'file_id': piece['file_id'],
        'seg': piece['seg'],
        'audioMs': pieceMs,
        'wallMs': watch.elapsedMilliseconds,
        'decodeMs': _asr.lastDecodeMs,
        'raw': segment.rawHypotheses,
        'fused': segment.displayText,
        'rssKb': mem['VmRSS'],
        'hwmKb': mem['VmHWM'],
        'memAvailableKb': mem['MemAvailable'],
        'swapFreeKb': mem['SwapFree'],
      });
      _asr.reset();
      audioMs += pieceMs;
      decodeMs += watch.elapsedMilliseconds;
      if (i % 10 == 0 || i == pieces.length - 1) {
        _say(
          '[${i + 1}/${pieces.length}$suffix] audio ${audioMs ~/ 1000} s, '
          'decode ${decodeMs ~/ 1000} s, RSS ${mem['VmRSS']} kB, '
          'available ${mem['MemAvailable']} kB',
        );
      }
    }
    final texts = fusedTexts(sink.file, [
      for (final piece in pieces) '${piece['id']}$suffix',
    ]);
    if (texts == null) _say('a decoded piece has no row in ${sink.name}');
    return texts;
  }

  /// Writes a note from [transcript] with Gemma, the speech models kept or
  /// freed first per BENCH_NOTE, and records time, length and memory.
  /// Returns Gemma's service, still loaded, or null when it would not load.
  Future<LlmService?> _writeNote(JsonlSink sink, String transcript) async {
    final noteType = noteTypeFromDefine(
      const String.fromEnvironment('NOTE_TYPE'),
    );
    if (_noteArm == 'free') {
      final watch = Stopwatch()..start();
      await _asr.releaseModels();
      _say(
        'speech models freed in ${watch.elapsedMilliseconds} ms; '
        'RSS ${processMemoryKb()['VmRSS']} kB',
      );
    }
    final before = {...processMemoryKb(), ...systemMemoryKb()};
    final modelManager = ModelManager();
    final llm = LlmService(modelManager);
    // This run's own journal folder. In the shared one, the key (note type
    // and transcript) matched the 12-10 run's journal on the same pieces,
    // and on 2026-12-12 all 8 turns replayed: "note 2307 chars in 0 s", no
    // generation at all. On 12-10 the free arm likewise resumed the 2 turns
    // the stopped keep arm had journaled (its log shows 6 generations), so
    // its 174 s was 6 turns of 8. The harness arm learnt the same on
    // 2026-10-21.
    final stem = sink.name.replaceAll('.jsonl', '');
    final journalDir = Directory(
      '${(await AppPaths.generationJournal()).path}/asrbench_$stem',
    );
    final noteGen = NoteGenerationService(
      llm,
      journalDirProvider: () async => journalDir,
    );
    final loadWatch = Stopwatch()..start();
    await modelManager.loadSelection();
    await modelManager.downloadModel();
    final loaded = await llm.loadModel();
    loadWatch.stop();
    if (!loaded) {
      _say('GEMMA LOAD FAILED: ${llm.debugInfo}');
      sink.append({
        'id': 'note',
        'kind': 'note',
        'arm': _noteArm,
        'error': 'load failed: ${llm.debugInfo}',
      });
      return null;
    }
    final afterLoad = {...processMemoryKb(), ...systemMemoryKb()};
    _say(
      'Gemma loaded in ${loadWatch.elapsedMilliseconds} ms; writing a '
      '${noteType.name} note from ${transcript.length} chars',
    );
    final watch = Stopwatch()..start();
    var minAvailable = afterLoad['MemAvailable'];
    var minSwapFree = afterLoad['SwapFree'];
    String? error;
    try {
      await for (final _ in noteGen.generateFromTranscript(
        transcript,
        noteType: noteType,
      )) {
        final now = systemMemoryKb();
        final avail = now['MemAvailable'];
        final swap = now['SwapFree'];
        if (avail != null && (minAvailable == null || avail < minAvailable)) {
          minAvailable = avail;
        }
        if (swap != null && (minSwapFree == null || swap < minSwapFree)) {
          minSwapFree = swap;
        }
      }
    } on Object catch (e) {
      error = e.toString();
    }
    watch.stop();
    final after = {...processMemoryKb(), ...systemMemoryKb()};
    // A turn restored from the journal was not generated by this run.
    final turns = noteGen.lastCapture?.multipassTurns ?? const [];
    final replayed = turns.where((t) => t.resumed).length;
    sink.append({
      'id': 'note',
      'kind': 'note',
      'arm': _noteArm,
      'noteType': noteType.name,
      'transcriptChars': transcript.length,
      'loadMs': loadWatch.elapsedMilliseconds,
      'noteMs': watch.elapsedMilliseconds,
      'noteChars': noteGen.currentOutput.length,
      'turns': turns.length,
      'replayedTurns': replayed,
      'note': noteGen.currentOutput,
      'error': error,
      'before': before,
      'afterLoad': afterLoad,
      'after': after,
      'minMemAvailableKb': minAvailable,
      'minSwapFreeKb': minSwapFree,
    });
    _say(
      'note ${noteGen.currentOutput.length} chars in '
      '${watch.elapsedMilliseconds ~/ 1000} s; min available '
      '${minAvailable ?? "?"} kB, peak RSS ${after['VmHWM']} kB; '
      '${turns.length} turns'
      '${replayed > 0 ? ", REPLAYED $replayed from the journal: NOT "
                "generated" : ""}'
      '${error != null ? " ERROR $error" : ""}',
    );
    // Kept on error, so a stopped run resumes where it stopped (and says so).
    // The folder too: discardJournal deletes only the journal file, and the
    // 2026-12-12 12:56 run left its empty folder behind.
    if (error == null) {
      await noteGen.discardJournal();
      if (journalDir.existsSync() && journalDir.listSync().isEmpty) {
        await journalDir.delete();
      }
    }
    return llm;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ASR bench')),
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
