// Tests the SENSORIUM PATCH in the vendored flutter_edge_ai_litertlm
// (third_party/README.md): seeding an openSession session's history so a
// killed note resumes with the history an uninterrupted run would have had.
// Drives RecoveringConversationHandle, the native openSession backing since
// 1.20.0, over fake conversations; no engine is loaded.
import 'dart:typed_data';

import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/src/ffi/ffi_inference_model.dart';
import 'package:flutter_edge_ai_litertlm/src/ffi/litert_lm_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeConversation implements ConversationHandle {
  final List<String> sent = [];
  bool closed = false;

  Stream<String> _reply(String text) {
    sent.add(text);
    return Stream.fromIterable(['reply to $text']);
  }

  @override
  Future<int?> tokenCount(String text) async => text.length;

  @override
  Stream<String> chat(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) => _reply(text);

  @override
  Stream<String> chatRaw(
    String text, {
    List<Uint8List>? imageBytes,
    Uint8List? audioBytes,
    bool enableThinking = false,
  }) => _reply(text);

  @override
  Stream<String> chatRawMessage(
    String messageJson, {
    bool enableThinking = false,
  }) => _reply(messageJson);

  @override
  void cancelGeneration() {}

  @override
  Future<StoppedTurnRewind> rewindStoppedTurn(
    Map<String, Object?>? partialReply,
  ) async => StoppedTurnRewind.unsupported;

  @override
  SessionMetrics getSessionMetrics() => throw UnimplementedError();

  @override
  NativeLastTurnEnd? get lastTurnEnd => null;

  @override
  int? get lastTurnCode => null;

  @override
  void close() => closed = true;
}

void main() {
  late _FakeConversation first;
  late List<_FakeConversation> reopened;
  late List<String?> reopenJson;
  late RecoveringConversationHandle handle;

  setUp(() {
    first = _FakeConversation();
    reopened = [];
    reopenJson = [];
    handle = RecoveringConversationHandle(
      first,
      reopen: (messagesJson) async {
        reopenJson.add(messagesJson);
        final c = _FakeConversation();
        reopened.add(c);
        return c;
      },
    );
  });

  test(
    'without a seed the first turn runs on the opened conversation',
    () async {
      await handle.chat('turn 3').toList();
      expect(reopenJson, isEmpty);
      expect(first.sent, hasLength(1));
    },
  );

  test('a seeded session rebuilds from the seeded turns before its next '
      'turn', () async {
    handle.seedHistory([
      (role: 'user', text: 'SEEDED USER ONE'),
      (role: 'assistant', text: 'SEEDED REPLY ONE'),
      (role: 'user', text: 'SEEDED USER TWO'),
      (role: 'assistant', text: 'SEEDED REPLY TWO'),
    ]);
    await handle.chat('turn 3').toList();

    expect(first.closed, isTrue, reason: 'the old conversation is dropped');
    expect(first.sent, isEmpty, reason: 'nothing is sent on it');
    expect(reopenJson, hasLength(1));
    final json = reopenJson.single!;
    for (final t in [
      'SEEDED USER ONE',
      'SEEDED REPLY ONE',
      'SEEDED USER TWO',
      'SEEDED REPLY TWO',
    ]) {
      expect(json, contains(t));
    }
    expect(
      json.indexOf('SEEDED USER ONE') < json.indexOf('SEEDED REPLY TWO'),
      isTrue,
      reason: 'turns keep their order',
    );
    expect(reopened.single.sent, hasLength(1));
  });

  test('the turn after a seeded one is not rebuilt again', () async {
    handle.seedHistory([
      (role: 'user', text: 'U'),
      (role: 'assistant', text: 'A'),
    ]);
    await handle.chat('turn 2').toList();
    await handle.chat('turn 3').toList();
    expect(reopenJson, hasLength(1));
    expect(reopened.single.sent, hasLength(2));
  });

  test('seeding a closed handle throws', () {
    handle.close();
    expect(
      () => handle.seedHistory([(role: 'user', text: 'U')]),
      throwsStateError,
    );
  });
}
