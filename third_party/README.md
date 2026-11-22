# third_party/

Vendored upstream dependencies. **Delete as soon as pub.dev catches up.**

## Licences

The repository's own code is AGPL-3.0 (`../LICENSE`). Code vendored here keeps
its upstream licence:

| Directory | Upstream | Licence file |
|---|---|---|
| `sherpa_onnx/`, `sherpa_onnx_android/` | k2-fsa/sherpa-onnx v1.12.38, Apache-2.0 | `LICENSE` |
| `sherpa_onnx_android/` prebuilt `libonnxruntime.so` | ONNX Runtime 1.24.3, MIT | `LICENSE-onnxruntime`, `ThirdPartyNotices-onnxruntime.txt` |
| `whisper_android/`, `whisper_native/` (ggml, whisper headers and libraries) | Dokotela/whisper.cpp fork of ggml-org/whisper.cpp, MIT | `LICENSE`, `LICENSE-whisper.cpp` |
| `whisper_native/include/ort/`, `lens/src/onnxruntime_*.h` | ONNX Runtime headers, MIT | `LICENSE-onnxruntime` |
| `flutter_gemma_litertlm/` | flutter_gemma (Sasha Denisov), MIT | `LICENSE` |

`lens/` and the `sensorium_*_shim` sources are ours (AGPL-3.0).

## sherpa_onnx / sherpa_onnx_android

**Pinned to upstream tag v1.12.38** to get ONNX Runtime 1.24.3, which fixes a
SIGILL crash on Qualcomm Oryon cores (Snapdragon 8 Elite / OnePlus 13).

### The bug
ORT 1.23.2 — bundled by `sherpa_onnx_android` 1.12.34–1.12.36 on pub.dev — links
KleidiAI with SME2 GEMM kernels. MLAS's SME detection wrongly returns true on
Oryon, then executes `smstart` and SIGILLs at offset `0x766968` in
`libonnxruntime.so`.

References:
- microsoft/onnxruntime#27884 — crash confirmed, fixed in 1.24.4 (and 1.24.3,
  per zero MLAS diff between 1.24.3 and 1.24.4)
- k2-fsa/sherpa-onnx#3490 — ORT bump request, closed 2026-04-09
- `memory/sherpa_onnx_sme_fix.md` — root-cause analysis

### Why vendor instead of upgrade
Upstream sherpa-onnx v1.12.37+ already pins ORT 1.24.3, but hasn't been
published to pub.dev yet (latest there: 1.12.36). Rather than build sherpa-onnx
from source ourselves (maintenance burden, NDK toolchain, ABI drift risk), we
vendor the exact pre-built artifacts upstream ships on GitHub releases.

### How to update / refresh
```
./fetch_sherpa_onnx.sh
```
Idempotent. Reads the pinned tag + SHA256 from inside the script.

To bump to a newer upstream tag: edit `SHERPA_TAG` and `ANDROID_TARBALL_SHA256`
at the top of `fetch_sherpa_onnx.sh`, re-run, verify with the test matrix in
`memory/sherpa_onnx_sme_fix.md`.

### When to delete
Once `sherpa_onnx_android >= 1.12.37` is on pub.dev:
1. Revert `sensorium/pubspec.yaml` to pub version pins for `sherpa_onnx` and
   `sherpa_onnx_android`.
2. Remove the `dependency_overrides` block (if still present).
3. `rm -rf sensorium/third_party/sherpa_onnx sensorium/third_party/sherpa_onnx_android`
4. `flutter pub get` + full test matrix on the OnePlus 13.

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

One process, ONE ONNX Runtime: the copy vendored by sherpa_onnx_android
(1.24.3). It is not always aligned with the newest upstream ORT.

- `lens_ort` (MDM NER) **links** that exact .so at build time — Android's
  linker enforces the `VERS_x.y.z` symbol-version tag, so a sherpa ORT bump
  REQUIRES rebuilding lens_ort (memory: `lens_ort_symbol_version_coupling.md`,
  2026-04-17 failure).
- `sensorium_silero_shim` **dlopens** it at runtime — version-agnostic by
  construction, nothing to rebuild on a sherpa bump (models must stay within
  the bundled ORT's IR/opset support: silero v6 = IR 8, fine).
- The `vad` pub package (conversation mode) bundles its OWN
  `libonnxruntime4j_jni` (Java API) and relies on gradle `pickFirst` when
  sonames collide — which copy wins is packaging-order roulette. Do NOT add
  more ORT-bundling packages; if the vad package ever loads the wrong copy,
  vendor it like sherpa instead of adding pickFirst rules.
- Whisper (sim ASR) is ggml — zero ORT surface, immune to all of the above.

## flutter_gemma_litertlm (one patch: rebuild a conversation after a mid-flight cancel)

A byte copy of pub.dev `flutter_gemma_litertlm` 1.6.1 plus ONE patch in
`lib/src/ffi/litert_lm_client.dart`, marked `SENSORIUM PATCH`.

### The bug

Measured on the OnePlus (Android, CPU, Gemma 4 E4B), 2026-09-17, with
`/cancel-probe` (`lib/screens/cancel_probe_screen.dart`), va_L538, stop at
token 30 of turn 1:

| arm | turn 2 | turn 3 |
|---|---|---|
| `createChat`, no stop | 89 tokens, 11.1 s | 28 tokens, 5.0 s |
| `createChat`, stop | 0 tokens, 12 ms, no error | 0 tokens, 2 ms, no error |
| `openChat`, stop, unpatched | 0 tokens, 9 ms, no error | 0 tokens, 1 ms, no error |
| `openChat`, stop, **patched** | 145 tokens, 52.0 s | 28 tokens, 5.0 s |

After `stopGeneration()` lands mid-generation, every later send on the same
native conversation ends at once with no tokens and no error. In the
multipass note that silently dropped every section after a loop-guard stop
(phone run 2026-09-13/17: va_P829 kept 1 section of 8, va_Y484 lost Data,
Assessment and Plan and Reason for Visit).

### The patch

`openChat`/`openSession` sessions keep their history in Dart with user and
assistant roles and replay it whenever the shared native conversation is
rebuilt. The patch marks a virtual turn that was cancelled while in flight,
and at that turn's cleanup deletes the native conversation, so the next turn
rebuilds from history. The rebuild re-prefills the transcript (the 52 s
above against 11 s). An idle cancel, which the library issues after every
finished turn, is not counted.

`createChat` holds one native conversation and no Dart-side history, so it
cannot be repaired this way; multipass must use `openChat`.

### Upstream

Not fixed as of 1.6.4 (`litert_lm_client.dart` and `ffi_inference_model.dart`
are byte-identical to 1.6.1). Adjacent report: google-ai-edge/LiteRT-LM#2422,
"Mid-stream `CancelProcess()` wedges the single-session slot". NOT YET
REPORTED to DenisovAV/flutter_gemma.

### When to delete

When a published flutter_gemma_litertlm passes the `openChat` stop arm of
`/cancel-probe` unpatched. Logs: `fusion_debug/cancel_probe/` (gitignored).
