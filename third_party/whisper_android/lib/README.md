# whisper_android

No Dart code here on purpose. This package only ships the prebuilt whisper.cpp
fork `.so` files via the ffiPlugin mechanism. The Dart FFI surface lives in the
app at `lib/services/asr/whisper_bindings.dart`, which binds against the C shim
(`third_party/whisper_native/`), not against libwhisper directly.
