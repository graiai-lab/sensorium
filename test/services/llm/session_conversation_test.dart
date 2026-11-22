import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// A session whose replies are scripted per turn: each entry is the tokens
/// that turn streams, then (when [failAt] names that turn) an exception.
class _ScriptedSession implements InferenceModelSession {
  _ScriptedSession(this.replies, {this.failAt, this.failAfterTokens = 0});

  final List<List<String>> replies;
  final int? failAt;
  final int failAfterTokens;
  int _turn = -1;

  @override
  Future<void> addQueryChunk(Message message) async => _turn++;

  @override
  Stream<String> getResponseAsync() async* {
    final reply = replies[_turn];
    for (var i = 0; i < reply.length; i++) {
      if (_turn == failAt && i == failAfterTokens) {
        throw Exception('RESOURCE_EXHAUSTED: the context window is full');
      }
      yield reply[i];
    }
    if (_turn == failAt && failAfterTokens >= reply.length) {
      throw Exception('RESOURCE_EXHAUSTED: the context window is full');
    }
  }

  @override
  Future<void> stopGeneration() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // va_N685 on flutter_edge_ai 2.6.0 (thalamus harness/runs/
  // phone_multipass_group_gpu_edgeai26_b331ffc.jsonl, 2026-11-19): turn 2
  // failed before its first token, and its section held turn 1's whole
  // 15,136-character text, because a failed turn returned the
  // conversation's running output instead of its own.
  group('a failed turn returns only its own text', () {
    test('failing before any token: empty text, the error kept', () async {
      final service = LlmService(ModelManager());
      final conv = LlmService.conversationOverSession(
        service,
        _ScriptedSession([
          ['Feet ', 'swell.'],
          ['never sent'],
        ], failAt: 1),
      );
      final first = await conv.ask('turn one');
      expect(first.text, 'Feet swell.');
      final second = await conv.ask('turn two');
      expect(second.error, contains('RESOURCE_EXHAUSTED'));
      expect(second.text, '');
      expect(second.tokens, 0);
    });

    test(
      'failing mid-turn: the tokens this turn wrote, nothing earlier',
      () async {
        final service = LlmService(ModelManager());
        final conv = LlmService.conversationOverSession(
          service,
          _ScriptedSession(
            [
              ['Feet ', 'swell.'],
              ['No ', 'smoking', ' ever'],
            ],
            failAt: 1,
            failAfterTokens: 2,
          ),
        );
        await conv.ask('turn one');
        final second = await conv.ask('turn two');
        expect(second.error, isNotNull);
        expect(second.text, 'No smoking');
        expect(second.tokens, 2);
      },
    );
  });
}
