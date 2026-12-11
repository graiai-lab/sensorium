# third_party/

Vendored upstream dependencies, and the notices for one that is not. **Delete a vendored copy as soon as pub.dev catches up.**

## Licences

The repository's own code is AGPL-3.0 (`../LICENSE`). Code vendored here keeps
its upstream licence:

| Directory | Upstream | Licence file |
|---|---|---|
| `onnxruntime/` (notices only) for the `libonnxruntime.so` the pub.dev `sherpa_onnx_android_*` 2.0.3 packages ship | ONNX Runtime 1.28.2, MIT | `LICENSE`, `ThirdPartyNotices.txt` (from the v1.28.2 tag) |
| `whisper_android/`, `whisper_native/` (ggml, whisper headers and libraries) | Dokotela/whisper.cpp fork of ggml-org/whisper.cpp, MIT | `LICENSE`, `LICENSE-whisper.cpp` |
| `whisper_native/include/ort/`, `lens/src/onnxruntime_*.h` | ONNX Runtime headers, MIT | `LICENSE-onnxruntime` |
| `flutter_edge_ai_litertlm/` | flutter_edge_ai_litertlm 1.20.2 (Sasha Denisov; formerly flutter_gemma_litertlm), MIT | `LICENSE` |

`lens/` and the `sensorium_*_shim` sources are ours (AGPL-3.0).

## sherpa-onnx: from pub.dev, no longer vendored

sherpa-onnx comes from pub.dev, pinned exactly in `pubspec.yaml` (2.0.3, since
2026-12-10): every conversation-ASR number was measured on that version
(ossicles). On Android it resolves to one package per ABI
(`sherpa_onnx_android_arm64`, `_armeabi`, `_x86`, `_x86_64`), each shipping
ONNX Runtime 1.28.2 as `libonnxruntime.so`.

From 2026-04 to 2026-12-10 this folder vendored upstream v1.12.38 for ONNX
Runtime 1.24.3, the first with the fix for a SIGILL on Qualcomm Oryon cores
(Snapdragon 8 Elite, OnePlus 13): ORT 1.23.2, bundled by pub.dev
`sherpa_onnx_android` 1.12.34 to 1.12.36, ran KleidiAI SME2 kernels that MLAS
wrongly enabled on Oryon (microsoft/onnxruntime#27884;
k2-fsa/sherpa-onnx#3490). 1.28.2 is past that fix. `onnxruntime/` keeps the
licence and third-party notices for the runtime the APK ships.

## whisper_android / whisper_native (sim mode, SPEC Stage 8)

Prebuilt `.so` set from the whisper.cpp fork (Dokotela/whisper.cpp, branch
`dtw-seek`) + two C shims. Rebuild with `./build_whisper.sh` after ANY fork
change — the whisper shim compiles against the PINNED headers vendored here,
and header/lib drift silently corrupts `whisper_full_params`.

- `sensorium_whisper_shim` — flat C surface over `whisper_full` (decode params
  baked in; links the vendored whisper libs).
- `sensorium_silero_shim` — faster-whisper-exact silero **v6** VAD probs. Has
  NO link-time ORT dependency: it dlopens the `libonnxruntime.so` sherpa
  already bundles and resolves the API via `OrtGetApiBase` version fallback.

## ONNX Runtime coupling rules (READ BEFORE TOUCHING ANY ORT USER)

One process, ONE ONNX Runtime: the copy the pub.dev sherpa-onnx Android
packages ship (1.28.2 with sherpa-onnx 2.0.3). It is not always aligned with
the newest upstream ORT.

- `lens_ort` (MDM NER) **links** that exact .so at build time — Android's
  linker enforces the `VERS_x.y.z` symbol-version tag, so a sherpa ORT bump
  REQUIRES rebuilding lens_ort (memory: `lens_ort_symbol_version_coupling.md`,
  2026-04-17 failure). `android/app/CMakeLists.txt` finds the .so through
  `.dart_tool/package_config.json`, so the build always links the copy pub
  resolved.
- `sensorium_silero_shim` **dlopens** it at runtime — version-agnostic by
  construction, nothing to rebuild on a sherpa bump (models must stay within
  the bundled ORT's IR/opset support: silero v6 = IR 8, fine).
- The `vad` pub package (conversation mode) bundles its OWN
  `libonnxruntime4j_jni` (Java API) and relies on gradle `pickFirst` when
  sonames collide — which copy wins is packaging-order roulette. Do NOT add
  more ORT-bundling packages; if the vad package ever loads the wrong copy,
  vendor it instead of adding pickFirst rules.
- Whisper (sim ASR) is ggml — zero ORT surface, immune to all of the above.

## flutter_edge_ai_litertlm (one patch: seed a session's history)

A byte copy of pub.dev `flutter_edge_ai_litertlm` 1.20.2 (2026-11-17; archive
sha256 46a1882bb0ee3f6d8c581f2811b7a27c9568602f543ed4e89bd0dfa031c2556f;
LiteRT-LM 0.19, native-v0.19.1-c; the package was `flutter_gemma_litertlm`
until 1.8.6) plus ONE patch, marked `SENSORIUM PATCH` in
`lib/flutter_edge_ai_litertlm.dart` and `lib/src/ffi/ffi_inference_model.dart`.
The byte copy is its own commit, so `git diff <that commit> -- third_party/`
shows the patch alone.

### The patch

`FfiInferenceModelSession.seedHistory(turns)` replaces an `openSession`
session's history with completed turns (user and assistant text), so the
next turn rebuilds the native conversation from them. It is how a note
killed mid-way carries on at its next turn with the history an
uninterrupted run would have had (PLAN.md 16.5b). The library export of
`FfiInferenceModelSession` lets the app reach it.

Since 1.20.0 an `openSession` session is backed either natively
(`RecoveringConversationHandle`, one native conversation per session, where
LiteRT-LM 0.19 is verified) or virtually (`_VirtualConversationHandle`, history
in Dart, as on 0.18). The patch covers both. Native: the seeded turns replace
the handle's history and mark it for recovery, so its next turn goes through
the library's own `_recover` -> `_rebuild`, which reopens the conversation with
the history as a `messages_json` preface. Virtual: as before, history replaced
and the live shared conversation released. Tested over fake conversations in
`test/third_party/seed_history_test.dart` (fails with the patch's recovery
mark removed).

### The cancel patch is gone

1.6.1 carried a second patch: after `stopGeneration()` mid-turn, every
later send on that conversation returned nothing (measured 2026-09-17 on the
OnePlus with `/cancel-probe`). Upstream fixed it (1.8.1, #325), rewinds a
stopped turn in place since 1.15.0, and since 1.20.0 recovers native
`openSession` sessions the same way. Re-measured on the OnePlus with
`/cancel-probe` on 1.20.2 (2026-11-19, va_L538, stop at token 30 of turn 1,
`tool/cancel_probe_arms.sh`):

| arm | turn 1 | turn 2 | turn 3 |
|---|---|---|---|
| openChat, no stop | 164 tok, 42.6 s | 88 tok, 9.6 s | 28 tok, 4.2 s |
| openChat, stop | 31 tok, 32.2 s | 134 tok, 13.5 s | 28 tok, 4.2 s |
| createChat, stop | 31 tok, 30.1 s | 134 tok, 15.4 s | 28 tok, 4.2 s |

No errors. A stopped turn no longer kills the conversation on either path
(on 1.6.1 unpatched, turns 2 and 3 returned 0 tokens).

### Upstream

No history-seeding API in 1.20.2 (`_history` is private to the session
handles). When one appears, use it and delete this copy.
