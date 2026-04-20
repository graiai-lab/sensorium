#!/usr/bin/env bash
# Push ASR + NER models to OnePlus 15 (Android 16).
#
# Android 16 blocks direct `adb push` to app storage; uses the run-as
# pipe trick: push to /data/local/tmp/ first, then cat via run-as into
# the app's documents dir.
#
# Prereq: app installed (adb install app-debug.apk), device plugged in,
# usb debugging enabled.
#
# Usage:
#   ./scripts/push_models_to_phone.sh [device_serial]
#   (if no serial given, uses first connected device)

set -euo pipefail

DEVICE="${1:-}"
DEVICE_ARG=""
if [[ -n "$DEVICE" ]]; then
  DEVICE_ARG="-s $DEVICE"
fi

PKG='ai.graiai.sensorium'
APP_MODELS_DIR="/data/user/0/$PKG/app_flutter/models"

GRAIAI="/home/grey/dev/graiai"
OSSICLES_MODELS="$GRAIAI/ossicles/assets/models"
LENS_SERVER="$GRAIAI/lens/server/models"

# src_path, dest_name
FILES=(
  # Conversation ASR: Parakeet-TDT 0.6B v2 (replaced whisper+sensevoice 2026-04-20)
  "$OSSICLES_MODELS/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/encoder.int8.onnx|parakeet-tdt-0.6b-v2-encoder.int8.onnx"
  "$OSSICLES_MODELS/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/decoder.int8.onnx|parakeet-tdt-0.6b-v2-decoder.int8.onnx"
  "$OSSICLES_MODELS/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/joiner.int8.onnx|parakeet-tdt-0.6b-v2-joiner.int8.onnx"
  "$OSSICLES_MODELS/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8/tokens.txt|parakeet-tdt-0.6b-v2-tokens.txt"

  # Dictation ASR: MedASR
  "$OSSICLES_MODELS/sherpa-onnx-medasr-ctc-en-int8-2025-12-25/model.int8.onnx|medasr.onnx"
  "$OSSICLES_MODELS/sherpa-onnx-medasr-ctc-en-int8-2025-12-25/tokens.txt|medasr-tokens.txt"

  # MDM NER
  "$LENS_SERVER/mdm-ner.onnx|mdm-ner.onnx"
  "$LENS_SERVER/mdm-ner.onnx.data|mdm-ner.onnx.data"
  "$LENS_SERVER/tokenizer.json|mdm-ner-tokenizer.json"
)

echo "Ensuring app models dir exists on device..."
adb $DEVICE_ARG shell run-as $PKG mkdir -p "$APP_MODELS_DIR"

for entry in "${FILES[@]}"; do
  src="${entry%%|*}"
  dst="${entry##*|}"
  if [[ ! -f "$src" ]]; then
    echo "SKIP (missing): $src" >&2
    continue
  fi
  size_mb=$(du -m "$src" | cut -f1)
  echo "Pushing $dst (${size_mb} MB)..."
  adb $DEVICE_ARG push "$src" "/data/local/tmp/$dst"
  adb $DEVICE_ARG shell "cat /data/local/tmp/$dst | run-as $PKG sh -c 'cat > $APP_MODELS_DIR/$dst'"
  adb $DEVICE_ARG shell rm "/data/local/tmp/$dst"
done

echo
echo "Installed files on device:"
adb $DEVICE_ARG shell run-as $PKG ls -la "$APP_MODELS_DIR"
