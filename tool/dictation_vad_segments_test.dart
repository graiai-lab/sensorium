// Cuts recordings into the segments the dictation recorder commits, with the
// app's own parts: the vad package's VadHandler started exactly as
// AudioCaptureService.startRecording starts it (package defaults,
// preSpeechPadFrames 6, the bundled silero_vad_legacy.onnx, a custom audio
// stream), and the app's SpeechSegmenter, which does the cutting in the app
// too. The VAD wiring is the one part copied here; its lines are checked
// against audio_capture_service.dart before anything runs.
//
// One mic chunk is one VAD frame (1536 samples, 96 ms), and each frame's VAD
// events are delivered before the next chunk arrives. On the phone the chunk
// size is the recorder's and the events land a few milliseconds late; that
// timing is the one thing this does not reproduce.
//
// Before 2026-12-08 the app kept its 500 ms lead-in only between utterances
// and never cleared it, so a speech start less than 500 ms after a speech end
// replayed the onset of the utterance already sent, and it ignored misfires.
// Commit ff929e5 of this tool cut both ways from one VAD pass: segments.tsv
// (lead-in as intended) and segments_app.tsv (the app as it then was). The
// ezDI phone-VAD run in ossicles uses both. SpeechSegmenter is the intended
// cut, so this writes segments.tsv only, and it should match ff929e5's.
//
// Run from the sensorium root (flutter_tester needs the package's ONNX
// Runtime on the library path):
//   LD_LIBRARY_PATH=$HOME/.pub-cache/hosted/pub.dev/vad-0.0.8/linux/x64 \
//   VAD_WAV_DIR=<16 kHz mono 16-bit WAVs> VAD_OUT_DIR=<dir> [VAD_FILES=a,b] \
//   flutter test tool/dictation_vad_segments_test.dart
//
// Writes, a row at a time as each happens:
//   segments.tsv file_id seg reason n_samples pieces stale_preroll_samples
//                (pieces: the start-end range of the recording; the last
//                column counts samples that are not the recording at their
//                position, which a stale lead-in would be, and must be 0)
//   events.tsv   file_id frame type (frame = frames processed when it fired)
//   files.tsv    file_id n_samples frames starts ends misfires segments
//                dropped_short cap_flushes
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/audio/speech_segmenter.dart';
import 'package:vad/vad.dart';

const int _sampleRate = 16000;
const int _frameSamples = 1536;

/// Lines that must appear in audio_capture_service.dart for the VAD wiring
/// below to still describe the app.
const List<String> _appSourceLines = [
  'static const int _sampleRate = 16000;',
  'preSpeechPadFrames: 6,',
  'audioStream: rawStream,',
  'baseAssetPath: _vadAssetPath,',
  "static const String _vadAssetPath = 'assets/vad/';",
  '_rawStreamSub = rawStream.listen(_handleRawAudio);',
  '_segmenter.addAudio(samples);',
  '_vadHandler.onSpeechStart.listen',
  '_segmenter.speechStart();',
  '_vadHandler.onSpeechEnd.listen',
  '_segmenter.speechEnd();',
  '_vadHandler.onVADMisfire.listen',
  '_segmenter.misfire();',
  '_segmenter.stop();',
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

/// AudioCaptureService._int16ToFloat32.
Float32List _toFloat(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  final out = Float32List(bytes.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = d.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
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

      final segmentsOut = File('${outDir.path}/segments.tsv')
        ..writeAsStringSync(
          'file_id\tseg\treason\tn_samples\tpieces\tstale_preroll_samples\n',
        );
      final eventsOut = File('${outDir.path}/events.tsv')
        ..writeAsStringSync('file_id\tframe\ttype\n');
      final filesOut = File('${outDir.path}/files.tsv')
        ..writeAsStringSync(
          'file_id\tn_samples\tframes\tstarts\tends\tmisfires\tsegments\t'
          'dropped_short\tcap_flushes\n',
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
        final recording = _toFloat(pcm);
        final nSamples = recording.length;
        var segments = 0;
        var stalePieces = 0;
        final segmenter = SpeechSegmenter(
          onSegment: (c) {
            var stale = 0;
            for (var i = 0; i < c.audio.length; i++) {
              if (c.audio[i] != recording[c.start + i]) stale++;
            }
            if (stale > 0) stalePieces++;
            _append(
              segmentsOut,
              '$fileId\t$segments\t${c.reason.name}\t${c.audio.length}\t'
              '${c.start}-${c.end}\t$stale',
            );
            segments++;
          },
        );

        // The app's wiring: one broadcast stream, the segmenter subscribed
        // first, the VAD handler second.
        final mic = StreamController<Uint8List>.broadcast();
        final rawSub = mic.stream.listen(
          (bytes) => segmenter.addAudio(_toFloat(bytes)),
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
            segmenter.speechStart();
          }),
          vad.onSpeechEnd.listen((_) {
            ends++;
            _append(eventsOut, '$fileId\t$frames\tend');
            segmenter.speechEnd();
          }),
          vad.onVADMisfire.listen((_) {
            misfires++;
            _append(eventsOut, '$fileId\t$frames\tmisfire');
            segmenter.misfire();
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

        segmenter.stop();
        await rawSub.cancel();
        await vad.stopListening();
        for (final s in subs) {
          await s.cancel();
        }
        await mic.close();
        _append(
          filesOut,
          '$fileId\t$nSamples\t$frames\t$starts\t$ends\t$misfires\t'
          '$segments\t${segmenter.droppedShort}\t${segmenter.capCuts}',
        );
        expect(segmenter.position, nSamples);
        expect(stalePieces, 0, reason: 'every piece is the recording');
        // ignore: avoid_print, progress for the person running it
        print('$fileId: $segments segments, $frames frames');
      }
      await vad.dispose();
    },
    timeout: Timeout.none,
  );
}
