// Cuts recordings into the segments the dictation recorder commits, with the
// app's own parts: the vad package's VadHandler started exactly as
// AudioCaptureService.startRecording starts it (package defaults,
// preSpeechPadFrames 6, the bundled silero_vad_legacy.onnx, a custom audio
// stream), and the app's CircularBuffer for the 500 ms pre-roll. The commit
// logic in _Accumulator follows AudioCaptureService._handleRawAudio,
// _handleSpeechStart, _handleSpeechEnd, _flushCurrentSegment and
// stopRecording line for line; the constants and the startListening call are
// checked against that file's source before anything runs.
//
// One mic chunk is one VAD frame (1536 samples, 96 ms), and each frame's VAD
// events are delivered before the next chunk arrives. On the phone the chunk
// size is the recorder's and the events land a few milliseconds late; that
// timing is the one thing this does not reproduce.
//
// The pre-roll buffer holds sample positions, not audio (two buffers: high
// and low bits, each exact in float32), so every committed segment is written
// as the ranges of the recording it is made of. A pre-roll that is not the
// audio just before speech start shows up as a second range.
//
// Two cuts come out of one VAD pass. segments_app.tsv is the app as written.
// It writes the pre-roll only between utterances and never clears it, so when
// the next speech start comes less than 500 ms after a speech end, the
// "pre-roll" is mostly the audio from just before the PREVIOUS speech start:
// the onset of the utterance already committed, played again. After a misfire
// (speech start, then fewer than minSpeechFrames speech frames) the app stays
// in the utterance until the next start. segments.tsv is the pre-roll as the
// code comment intends it, lead-in from just before speech start: written on
// every chunk, cleared at each commit so no audio is sent twice, and a
// misfire ends the utterance without a commit.
//
// Run from the sensorium root (flutter_tester needs the package's ONNX
// Runtime on the library path):
//   LD_LIBRARY_PATH=$HOME/.pub-cache/hosted/pub.dev/vad-0.0.8/linux/x64 \
//   VAD_WAV_DIR=<16 kHz mono 16-bit WAVs> VAD_OUT_DIR=<dir> [VAD_FILES=a,b] \
//   flutter test tool/dictation_vad_segments_test.dart
//
// Writes, a row at a time as each happens:
//   segments.tsv, segments_app.tsv
//                file_id seg reason n_samples pieces stale_preroll_samples
//   events.tsv   file_id frame type (frame = frames processed when it fired)
//   files.tsv    file_id n_samples frames starts ends misfires segments
//                dropped_short cap_flushes
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/asr/circular_buffer.dart';
import 'package:vad/vad.dart';

const int _sampleRate = 16000;
const int _frameSamples = 1536;
const int _preRollSamples = 8000;
const int _maxSegmentSamples = 320000;
const int _minSegmentSamples = 8000;
const int _lowBits = 12;
const int _lowMask = (1 << _lowBits) - 1;

/// Lines that must appear in audio_capture_service.dart for the copy below
/// to still describe the app.
const List<String> _appSourceLines = [
  'static const int _sampleRate = 16000;',
  'static const int _preRollMs = 500;',
  'static const int _maxSegmentSeconds = 20;',
  'static const int _minSegmentSamples = 8000;',
  'preSpeechPadFrames: 6,',
  'audioStream: rawStream,',
  'baseAssetPath: _vadAssetPath,',
  "static const String _vadAssetPath = 'assets/vad/';",
  '_vadHandler.onSpeechStart.listen',
  '_vadHandler.onSpeechEnd.listen',
];

void _append(File f, String line) =>
    f.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);

/// 16-bit PCM bytes of a 16 kHz mono WAV.
Uint8List _readPcm(File wav) {
  final b = wav.readAsBytesSync();
  final d = ByteData.sublistView(b);
  var p = 12;
  int? rate;
  int? channels;
  int? bits;
  while (p + 8 <= b.length) {
    final id = String.fromCharCodes(b.sublist(p, p + 4));
    final size = d.getUint32(p + 4, Endian.little);
    if (id == 'fmt ') {
      channels = d.getUint16(p + 10, Endian.little);
      rate = d.getUint32(p + 12, Endian.little);
      bits = d.getUint16(p + 22, Endian.little);
    } else if (id == 'data') {
      if (rate != _sampleRate || channels != 1 || bits != 16) {
        throw StateError('${wav.path}: $rate Hz, $channels ch, $bits bit');
      }
      return Uint8List.sublistView(b, p + 8, p + 8 + size);
    }
    p += 8 + size + (size & 1);
  }
  throw StateError('${wav.path}: no data chunk');
}

/// AudioCaptureService's segment accumulation, on sample positions.
class _Accumulator {
  _Accumulator(this.fileId, this.segmentsOut, {required this.intended});

  final String fileId;
  final File segmentsOut;

  /// The pre-roll the code comment describes, not the one it implements.
  final bool intended;
  final CircularBuffer _preRollHigh = CircularBuffer(
    capacity: _preRollSamples,
  );
  final CircularBuffer _preRollLow = CircularBuffer(capacity: _preRollSamples);

  /// Current segment as half-open ranges of the recording.
  final List<List<int>> _segment = [];
  int _segmentLength = 0;
  int _staleInSegment = 0;
  bool _isInUtterance = false;
  int _totalSamplesProcessed = 0;
  int segments = 0;
  int droppedShort = 0;
  int capFlushes = 0;
  int staleSegments = 0;

  void _add(int start, int end) {
    if (_segment.isNotEmpty && _segment.last[1] == start) {
      _segment.last[1] = end;
    } else {
      _segment.add([start, end]);
    }
    _segmentLength += end - start;
  }

  /// _handleRawAudio for one chunk of [n] samples.
  void handleRawAudio(int n) {
    final start = _totalSamplesProcessed;
    _totalSamplesProcessed += n;
    if (_isInUtterance) {
      _add(start, start + n);
      if (_segmentLength >= _maxSegmentSamples) {
        capFlushes++;
        _flush('cap');
      }
    }
    if (!_isInUtterance || intended) {
      final high = List<double>.generate(
        n,
        (i) => ((start + i) >> _lowBits).toDouble(),
      );
      final low = List<double>.generate(
        n,
        (i) => ((start + i) & _lowMask).toDouble(),
      );
      _preRollHigh.write(high);
      _preRollLow.write(low);
    }
  }

  /// _handleSpeechStart.
  void handleSpeechStart() {
    _isInUtterance = true;
    _segment.clear();
    _segmentLength = 0;
    final high = _preRollHigh.readAll();
    final low = _preRollLow.readAll();
    final expectedFirst = _totalSamplesProcessed - high.length;
    var stale = 0;
    for (var i = 0; i < high.length; i++) {
      final pos = (high[i].toInt() << _lowBits) | low[i].toInt();
      if (pos != expectedFirst + i) stale++;
      _add(pos, pos + 1);
    }
    _staleInSegment = stale;
  }

  /// _handleSpeechEnd.
  void handleSpeechEnd() {
    _isInUtterance = false;
    _flush('end');
  }

  /// The app does not listen for misfires; the intended cut drops the
  /// utterance.
  void handleMisfire() {
    if (!intended) return;
    _isInUtterance = false;
    _segment.clear();
    _segmentLength = 0;
    _staleInSegment = 0;
  }

  /// stopRecording's final flush.
  void stop() {
    _isInUtterance = false;
    if (_segmentLength >= _minSegmentSamples) _flush('stop');
  }

  /// _flushCurrentSegment.
  void _flush(String reason) {
    if (_segmentLength < _minSegmentSamples) {
      droppedShort++;
    } else {
      final pieces = _segment.map((r) => '${r[0]}-${r[1]}').join(',');
      _append(
        segmentsOut,
        '$fileId\t$segments\t$reason\t$_segmentLength\t$pieces\t'
        '$_staleInSegment',
      );
      segments++;
      if (_staleInSegment > 0) staleSegments++;
    }
    _segment.clear();
    _segmentLength = 0;
    _staleInSegment = 0;
    if (intended) {
      _preRollHigh.clear();
      _preRollLow.clear();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'cut recordings the way the dictation recorder does',
    () async {
      final env = Platform.environment;
      final wavDir = Directory(env['VAD_WAV_DIR']!);
      final outDir = Directory(env['VAD_OUT_DIR']!)
        ..createSync(recursive: true);
      final only = env['VAD_FILES']?.split(',').toSet();

      final app = File(
        'lib/services/audio/audio_capture_service.dart',
      ).readAsStringSync();
      for (final line in _appSourceLines) {
        expect(app, contains(line), reason: 'the app changed; update this');
      }

      const segmentHeader =
          'file_id\tseg\treason\tn_samples\tpieces\tstale_preroll_samples\n';
      final segmentsOut = File('${outDir.path}/segments.tsv')
        ..writeAsStringSync(segmentHeader);
      final appSegmentsOut = File('${outDir.path}/segments_app.tsv')
        ..writeAsStringSync(segmentHeader);
      final eventsOut = File('${outDir.path}/events.tsv')
        ..writeAsStringSync('file_id\tframe\ttype\n');
      final filesOut = File('${outDir.path}/files.tsv')
        ..writeAsStringSync(
          'file_id\tn_samples\tframes\tstarts\tends\tmisfires\tsegments\t'
          'dropped_short\tcap_flushes\tapp_segments\tapp_dropped_short\t'
          'app_cap_flushes\tapp_stale_segments\n',
        );

      final wavs =
          wavDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.wav'))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path));
      final vad = VadHandler.create();

      for (final wav in wavs) {
        final name = wav.uri.pathSegments.last;
        final fileId = name.substring(0, name.length - 4);
        if (only != null && !only.contains(fileId)) continue;
        final pcm = _readPcm(wav);
        final nSamples = pcm.length ~/ 2;
        final accs = [
          _Accumulator(fileId, segmentsOut, intended: true),
          _Accumulator(fileId, appSegmentsOut, intended: false),
        ];

        // The app's wiring: one broadcast stream, the accumulator subscribed
        // first, the VAD handler second.
        final mic = StreamController<Uint8List>.broadcast();
        final rawSub = mic.stream.listen(
          (bytes) {
            for (final a in accs) {
              a.handleRawAudio(bytes.length ~/ 2);
            }
          },
        );
        await vad.startListening(
          preSpeechPadFrames: 6,
          audioStream: mic.stream,
          baseAssetPath: 'assets/vad/',
        );
        var frames = 0;
        var starts = 0;
        var ends = 0;
        var misfires = 0;
        Completer<void>? frameDone;
        final subs = <StreamSubscription<void>>[
          vad.onFrameProcessed.listen((_) {
            frames++;
            frameDone?.complete();
          }),
          vad.onSpeechStart.listen((_) {
            starts++;
            _append(eventsOut, '$fileId\t$frames\tstart');
            for (final a in accs) {
              a.handleSpeechStart();
            }
          }),
          vad.onSpeechEnd.listen((_) {
            ends++;
            _append(eventsOut, '$fileId\t$frames\tend');
            for (final a in accs) {
              a.handleSpeechEnd();
            }
          }),
          vad.onVADMisfire.listen((_) {
            misfires++;
            _append(eventsOut, '$fileId\t$frames\tmisfire');
            for (final a in accs) {
              a.handleMisfire();
            }
          }),
        ];

        for (var off = 0; off < pcm.length; off += _frameSamples * 2) {
          final end = off + _frameSamples * 2 < pcm.length
              ? off + _frameSamples * 2
              : pcm.length;
          final whole = end - off == _frameSamples * 2;
          frameDone = whole ? Completer<void>() : null;
          mic.add(Uint8List.sublistView(pcm, off, end));
          if (whole) await frameDone!.future;
          // Let the start/end/misfire events of this frame arrive.
          await Future<void>.delayed(Duration.zero);
        }

        for (final a in accs) {
          a.stop();
        }
        await rawSub.cancel();
        await vad.stopListening();
        for (final s in subs) {
          await s.cancel();
        }
        await mic.close();
        _append(
          filesOut,
          '$fileId\t$nSamples\t$frames\t$starts\t$ends\t$misfires\t'
          '${accs[0].segments}\t${accs[0].droppedShort}\t'
          '${accs[0].capFlushes}\t${accs[1].segments}\t'
          '${accs[1].droppedShort}\t${accs[1].capFlushes}\t'
          '${accs[1].staleSegments}',
        );
        expect(accs[0].staleSegments, 0, reason: 'intended pre-roll is fresh');
        // ignore: avoid_print, progress for the person running it
        print('$fileId: ${accs[0].segments} segments, $frames frames');
      }
      await vad.dispose();
    },
    timeout: Timeout.none,
  );
}
