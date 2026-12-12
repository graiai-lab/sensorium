import 'dart:async';

import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensorium/services/llm/llm_service.dart';
import 'package:sensorium/services/llm/model_manager.dart';

/// Unloading Gemma closes its engine and waits for the close.
///
/// Until 2026-12-12 unloadModel only dropped the reference, and the engine
/// stayed in flutter_edge_ai's model cache with its memory. On a Pixel 7
/// Gemma held 4.35 GB after a note, and loading the speech models beside it
/// made Android kill 49 processes in 3 s (ossicles
/// harness/phone/pixel7_note_free_again_*).
class _FakeModel implements InferenceModel {
  /// Completes the close; until then close is still running.
  final Completer<void> closing = Completer<void>();
  int closeCalls = 0;
  Object? closeError;

  @override
  Future<void> close() {
    closeCalls++;
    final error = closeError;
    if (error != null) return Future.error(error);
    return closing.future;
  }

  @override
  Future<InferenceModelSession> openSession({
    double? temperature,
    int? randomSeed,
    int? topK,
    double? topP,
    String? loraPath,
    bool? enableVisionModality,
    bool? enableAudioModality,
    String? systemInstruction,
    bool enableThinking = false,
    List<Tool> tools = const [],
    int? maxOutputTokens,
    ResponseFormat? responseFormat,
  }) async => _FakeSession();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements InferenceModelSession {
  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late ModelManager manager;
  late LlmService service;
  late _FakeModel model;

  setUp(() {
    manager = ModelManager()..setStatus(ModelStatus.ready);
    model = _FakeModel();
    service = LlmService(manager, loadedModel: model);
  });

  test('unloadModel returns only once the model has closed', () async {
    var returned = false;
    final unload = service.unloadModel().then((ok) {
      returned = true;
      return ok;
    });
    await pumpEventQueue();

    expect(model.closeCalls, 1);
    expect(returned, isFalse, reason: 'the engine is still being deleted');

    model.closing.complete();
    expect(await unload, isTrue);
    expect(service.isModelLoaded, isFalse);
    expect(manager.status, ModelStatus.downloaded);
  });

  test('unloadModel keeps the model while a note is being written', () async {
    final conversation = await service.openConversation();
    expect(conversation, isNotNull);

    expect(await service.unloadModel(), isFalse);
    expect(model.closeCalls, 0);
    expect(service.isModelLoaded, isTrue);

    await conversation!.close();
    model.closing.complete();
    expect(await service.unloadModel(), isTrue);
    expect(model.closeCalls, 1);
  });

  test('a failed close is reported, not called a success', () async {
    model.closeError = Exception('engine delete failed');

    expect(await service.unloadModel(), isFalse);
    expect(service.debugInfo, contains('engine delete failed'));
  });

  test('unloadModel with nothing loaded leaves the status alone', () async {
    manager.setStatus(ModelStatus.notDownloaded);

    expect(await LlmService(manager).unloadModel(), isTrue);
    expect(manager.status, ModelStatus.notDownloaded);
  });

  test('dispose closes the model', () async {
    service.dispose();
    await pumpEventQueue();

    expect(model.closeCalls, 1);
  });
}
