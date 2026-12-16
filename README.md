# sensorium

An on-device clinical scribe for Android and Linux, written in Flutter.
Speech recognition and note writing run on the phone. The app's only network
calls download models; audio, transcripts and notes stay on the device.

It is a research prototype, not a medical device, and every note it writes is
a draft for a clinician to read, correct and sign. An Android build (arm64,
Android 11 or later) is on the
[releases page](https://github.com/graiai-lab/sensorium/releases).

## What it does

| Mode | Input | Output |
|---|---|---|
| Conversation | A recorded visit | Transcript, then a draft note (admission H&P, ER, inpatient SOAP, consult, outpatient new and follow-up) |
| Dictation | The clinician dictating | Live text into the note editor |
| Note update | Yesterday's note plus a short dictation ("increase miralax to BID, change Zosyn to meropenem") | The edited note, shown as a diff to accept or reject |
| Code / sim | A recorded resuscitation simulation | Transcript, then a team-level debrief (timeline, ACLS taskwork, teamwork, teaching points) |

After a note is written, an optional step marks the problems, data and risk
in the note for medical decision making (MDM) education. It never suggests
changes to the note.

## How it works

- **Conversation speech recognition**: NVIDIA Parakeet unified 0.6B (int8,
  via sherpa-onnx), with Google MedASR correcting drug names and Qwen3-ASR
  0.6B correcting negations and numbers.
- **Dictation**: Google MedASR (CTC, via sherpa-onnx).
- **Simulation recordings**: Whisper large-v3 (q8_0) on a whisper.cpp fork,
  with Silero VAD.
- **Note writing**: base Gemma 4 E4B (LiteRT-LM, int4), prompted directly with
  the transcript. Outpatient follow-up notes are written section by section;
  the other types in one call.
- **MDM marking**: a BioClinical-ModernBERT token classifier with a CRF
  (ONNX Runtime). The model is not public.

## Status

Measured on a OnePlus 15 (CPH2749, Android 16) and on Linux. Not on an app
store. The benchmark behind the speech-recognition choice is in
[graiai-lab/stapes](https://github.com/graiai-lab/stapes); the benchmarking
app is [graiai-lab/ossicles](https://github.com/graiai-lab/ossicles).

## Build from source

Flutter 3.47 (Dart SDK ^3.10.7).

```bash
flutter pub get
flutter run -d linux     # desktop
flutter test             # unit tests
./tool/check.sh          # the full gate CI runs: format, analyze, tests
```

Models are not in this repository. On first use the app downloads Gemma 4 E4B
from Hugging Face (`litert-community/gemma-4-E4B-it-litert-lm`) and the
speech models (Parakeet unified 0.6B, MedASR, Qwen3-ASR 0.6B) from the
sherpa-onnx conversions on Hugging Face, each pinned to one revision; the
speech files are also checked against their SHA-256
(`lib/services/model_download_service.dart`,
`lib/services/llm/model_manager.dart`). `tool/model_downloads_check_test.dart`
downloads every file and checks it, Gemma included. MedASR is under Google's Health AI
Developer Foundations terms. The Whisper large-v3 q8_0 file has no public
host; build it with the fork's `whisper-quantize`. MDM marking needs the MDM
model, which is not public.

## Licence

AGPL-3.0 (`LICENSE`). Vendored code in `third_party/` keeps its own licence;
see `third_party/README.md`. Data sources and credits are in
`DATA_SOURCES.md`.

## Author

J. Grey Faulkenberry, MD MPH. Also the author of
[FHIR-FLI](https://fhirfli.dev), the Dart and Flutter FHIR libraries.
