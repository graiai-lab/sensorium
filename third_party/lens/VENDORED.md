# lens, vendored

Copied from `graiai-lab/lens`, path `dart/`, commit `d7137ba6ef6`, on
2026-10-18. The 31 files git tracks there, 1076 KB. Nothing else: the 87 MB in
that directory is gitignored build output, mostly three Dart test-runner
snapshots of about 24 MB each, one per SDK version.

## Why it is here

`pubspec.yaml` used to say `lens: path: ../lens/dart`, the only one of
sensorium's five path dependencies that pointed OUTSIDE this repo. The other
four were, on 2026-10-18, `third_party/flutter_gemma_litertlm`,
`third_party/sherpa_onnx`, `third_party/sherpa_onnx_android` and
`third_party/whisper_android` (the sherpa-onnx pair went back to pub.dev on
2026-12-10).

That one line meant a second private repo had to be checked out beside this
one for `flutter pub get` to resolve, so nothing built without it, tests
included. Every CI run failed at that checkout from 2026-09-24 to 2026-10-06,
eight in a row, each in 10 to 16 seconds, because the automatic GITHUB_TOKEN
only covers the repo being built and the `GRAIAI_REPO_TOKEN` secret the
workflow asked for was never created. No run ever reached Flutter or the gate.

Thalamus is NOT a build dependency and never was: `tool/sync_note_types.sh`
copies the note types into `assets/`, and `tool/check.sh` skips the parity
step when thalamus is absent. Cochlea and ossicles are not referenced at all.
lens was the single reason CI needed a second repo.

## Re-syncing

This copy does not follow lens automatically. When `lens/dart` changes, re-run

    tool/sync_lens.sh

which copies exactly the files git tracks there and rewrites the commit above.
That is the same arrangement `sync_note_types.sh` already has with thalamus.

## The native library

`liblens_ort.so` and `liblens_ort_arm64.so` are NOT tracked in lens either —
`.gitignore` line 7 is `*.so`. A fresh checkout of lens never had them. They
are built from `src/lens_ort.c` by `tool/build_desktop_lib.sh` and
`linux/CMakeLists.txt`, which links against the onnxruntime that sherpa-onnx
already bundles.
