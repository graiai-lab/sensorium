import 'dart:math' show min;
import 'dart:typed_data';

/// A circular buffer optimized for audio samples.
///
/// Maintains a fixed capacity and automatically overwrites oldest data
/// when new data is added beyond the capacity. Includes pre-roll/post-roll
/// support for VAD segment management.
class CircularBuffer {
  final int capacity;
  late final Float32List _buffer;
  int _writeIndex = 0;
  int _readIndex = 0;
  int _size = 0;

  static const int _preRollSamples = 1600; // 100ms at 16kHz
  static const int _postRollSamples = 3200; // 200ms at 16kHz
  Float32List? _preRollBuffer;
  Float32List? _postRollBuffer;
  bool _collectingPostRoll = false;
  int _postRollCollected = 0;

  // ignore: unused_field, telemetry counter for future diagnostics
  int _totalSamplesWritten = 0;
  // ignore: unused_field, telemetry counter for future diagnostics
  int _totalSamplesRead = 0;
  int _overrunCount = 0;
  int _segmentCount = 0;

  void Function(BufferEvent)? onBufferEvent;

  CircularBuffer({required this.capacity, this.onBufferEvent}) {
    if (capacity <= 0) {
      throw ArgumentError('Capacity must be positive, got: $capacity');
    }
    _buffer = Float32List(capacity);
    _preRollBuffer = Float32List(_preRollSamples);
  }

  int write(List<double> samples) {
    if (samples.isEmpty) return 0;

    _updatePreRoll(samples);

    final samplesToWrite = samples.length;
    final availableSpace = capacity - _size;

    if (samplesToWrite > availableSpace && _size > 0) {
      _overrunCount++;
      onBufferEvent?.call(BufferEvent.overrun);

      if (_overrunCount < 3) {
        final dropCount = _size ~/ 10;
        _dropOldestSamples(dropCount);
      } else {
        if (samplesToWrite > capacity) {
          final startIndex = samplesToWrite - capacity;
          _writeFromList(samples.sublist(startIndex));
          _size = capacity;
          _writeIndex = 0;
          _readIndex = 0;
          return capacity;
        }
      }
    }

    var written = 0;
    var sourceIndex = 0;
    while (sourceIndex < samples.length && written < capacity) {
      final remainingInBuffer = capacity - _writeIndex;
      final remainingToWrite = samples.length - sourceIndex;
      final chunkSize = min(
        min(remainingInBuffer, remainingToWrite),
        capacity - written,
      );

      for (var i = 0; i < chunkSize; i++) {
        _buffer[_writeIndex + i] = samples[sourceIndex + i];
      }

      _writeIndex = (_writeIndex + chunkSize) % capacity;
      sourceIndex += chunkSize;
      written += chunkSize;

      final newSize = _size + chunkSize;
      if (newSize > capacity) {
        final overwritten = newSize - capacity;
        _readIndex = (_readIndex + overwritten) % capacity;
        _size = capacity;
      } else {
        _size = newSize;
      }
    }

    _totalSamplesWritten += written;

    if (_size > capacity * 0.9) {
      onBufferEvent?.call(BufferEvent.nearFull);
    }

    return written;
  }

  void _updatePreRoll(List<double> samples) {
    _preRollBuffer ??= Float32List(_preRollSamples);

    if (samples.length >= _preRollSamples) {
      final startIdx = samples.length - _preRollSamples;
      for (var i = 0; i < _preRollSamples; i++) {
        _preRollBuffer![i] = samples[startIdx + i];
      }
    } else {
      final shiftAmount = samples.length;
      for (var i = 0; i < _preRollSamples - shiftAmount; i++) {
        _preRollBuffer![i] = _preRollBuffer![i + shiftAmount];
      }
      for (var i = 0; i < samples.length; i++) {
        _preRollBuffer![_preRollSamples - shiftAmount + i] = samples[i];
      }
    }
  }

  void startPostRollCollection() {
    _collectingPostRoll = true;
    _postRollCollected = 0;
    _postRollBuffer = Float32List(_postRollSamples);
  }

  bool addPostRollSamples(List<double> samples) {
    if (!_collectingPostRoll || _postRollBuffer == null) return false;

    final samplesToAdd = min(
      samples.length,
      _postRollSamples - _postRollCollected,
    );

    for (var i = 0; i < samplesToAdd; i++) {
      _postRollBuffer![_postRollCollected + i] = samples[i];
    }

    _postRollCollected += samplesToAdd;

    if (_postRollCollected >= _postRollSamples) {
      _collectingPostRoll = false;
      return true;
    }
    return false;
  }

  Float32List getSegmentWithContext() {
    final mainData = readAll();

    var totalSize = mainData.length;
    var preRollSize = 0;
    var postRollSize = 0;

    if (_preRollBuffer != null) {
      preRollSize = min(_preRollSamples, _preRollBuffer!.length);
      totalSize += preRollSize;
    }

    if (_postRollBuffer != null && _postRollCollected > 0) {
      postRollSize = _postRollCollected;
      totalSize += postRollSize;
    }

    final result = Float32List(totalSize);
    var offset = 0;

    if (preRollSize > 0) {
      result.setRange(0, preRollSize, _preRollBuffer!);
      offset = preRollSize;
    }

    result.setRange(offset, offset + mainData.length, mainData);
    offset += mainData.length;

    if (postRollSize > 0) {
      result.setRange(offset, offset + postRollSize, _postRollBuffer!);
    }

    _segmentCount++;
    return result;
  }

  void _dropOldestSamples(int count) {
    if (count >= _size) {
      clear();
      return;
    }
    _readIndex = (_readIndex + count) % capacity;
    _size -= count;
    onBufferEvent?.call(BufferEvent.droppedSamples);
  }

  void _writeFromList(List<double> samples) {
    for (var i = 0; i < samples.length; i++) {
      _buffer[i] = samples[i];
    }
  }

  Float32List readAll() {
    if (_size == 0) return Float32List(0);

    final result = Float32List(_size);

    if (_readIndex + _size <= capacity) {
      result.setRange(0, _size, _buffer, _readIndex);
    } else {
      final firstChunkSize = capacity - _readIndex;
      final secondChunkSize = _size - firstChunkSize;
      result
        ..setRange(0, firstChunkSize, _buffer, _readIndex)
        ..setRange(
          firstChunkSize,
          firstChunkSize + secondChunkSize,
          _buffer,
          0,
        );
    }

    _totalSamplesRead += _size;
    return result;
  }

  Float32List readAndClear() {
    final data = readAll();
    clear();
    return data;
  }

  void clear() {
    _writeIndex = 0;
    _readIndex = 0;
    _size = 0;
    _collectingPostRoll = false;
    _postRollCollected = 0;
    onBufferEvent?.call(BufferEvent.cleared);
  }

  int get length => _size;
  bool get isEmpty => _size == 0;
  bool get isNotEmpty => _size > 0;
  bool get isFull => _size >= capacity;
  double get fillLevel => _size / capacity;
  int get available => capacity - _size;

  @override
  String toString() {
    return 'CircularBuffer('
        'size: $_size/$capacity, '
        'fill: ${(fillLevel * 100).toStringAsFixed(1)}%, '
        'overruns: $_overrunCount, '
        'segments: $_segmentCount)';
  }
}

enum BufferEvent {
  empty,
  nearFull,
  overrun,
  cleared,
  droppedSamples,
}
