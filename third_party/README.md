# third_party/

Vendored upstream dependencies. **Delete as soon as pub.dev catches up.**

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
