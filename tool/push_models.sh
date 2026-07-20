#!/bin/bash
# Push the full sensorium model set into the app's internal storage.
#
# Use after a fresh install or any app-data wipe. KNOWN GOTCHA: running
# `flutter test integration_test/... -d <device>` UNINSTALLS the app when
# the test finishes, deleting all app data (models, encounters, settings).
# This script restores the models (encounters are gone for good).
#
# Requires a DEBUGGABLE build installed (run-as); install app-debug.apk
# first if a release build is on the phone, push, then install -r release.
#
# Android scoped storage: direct adb push into app storage fails, so each
# file goes to /data/local/tmp then through a run-as cat pipe.
#
# Usage: tool/push_models.sh [serial]

set -euo pipefail

SERIAL="${1:-3C15B1003EJ00000}"
ADB=(adb -s "$SERIAL")
PACKAGE="ai.graiai.sensorium"
APP_DIR="/data/user/0/${PACKAGE}/app_flutter"
MODELS_DIR="${APP_DIR}/models"

GRAIAI=/home/grey/dev/graiai
PARAKEET=${GRAIAI}/ossicles/assets/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8
MEDASR=${GRAIAI}/ossicles/assets/models/sherpa-onnx-medasr-ctc-en-2025-12-25
PARAFORMER=${GRAIAI}/ossicles/assets/models/sherpa-onnx-paraformer-en-2024-03-09
LENS=${GRAIAI}/lens/server/models
WHISPER=${GRAIAI}/whisper.cpp/models
GEMMA=${GRAIAI}/thalamus/checkpoints/gemma4_e4b_litertlm/model.litertlm

# "local_path dest_dir dest_name" triples (models/ unless noted; the Gemma
# litertlm sits in the app_flutter root where ModelManager scans for it).
FILES=(
  "${PARAKEET}/encoder.int8.onnx ${MODELS_DIR} parakeet-tdt-0.6b-v2-encoder.int8.onnx"
  "${PARAKEET}/decoder.int8.onnx ${MODELS_DIR} parakeet-tdt-0.6b-v2-decoder.int8.onnx"
  "${PARAKEET}/joiner.int8.onnx ${MODELS_DIR} parakeet-tdt-0.6b-v2-joiner.int8.onnx"
  "${PARAKEET}/tokens.txt ${MODELS_DIR} parakeet-tdt-0.6b-v2-tokens.txt"
  "${MEDASR}/model.onnx ${MODELS_DIR} medasr.onnx"
  "${MEDASR}/tokens.txt ${MODELS_DIR} medasr-tokens.txt"
  "${PARAFORMER}/model.int8.onnx ${MODELS_DIR} paraformer-en.int8.onnx"
  "${PARAFORMER}/tokens.txt ${MODELS_DIR} paraformer-en-tokens.txt"
  "${WHISPER}/ggml-large-v3-q8_0.bin ${MODELS_DIR} ggml-large-v3-q8_0.bin"
  "${LENS}/mdm-ner.onnx ${MODELS_DIR} mdm-ner.onnx"
  "${LENS}/mdm-ner.onnx.data ${MODELS_DIR} mdm-ner.onnx.data"
  "${LENS}/tokenizer.json ${MODELS_DIR} mdm-ner-tokenizer.json"
  "${LENS}/crf_transitions.json ${MODELS_DIR} mdm-ner-crf.json"
  "${GEMMA} ${APP_DIR} gemma-4-E4B-it.litertlm"
)

"${ADB[@]}" get-state >/dev/null || { echo "ERROR: device ${SERIAL} not connected"; exit 1; }
"${ADB[@]}" shell run-as "$PACKAGE" mkdir -p "$MODELS_DIR"

for entry in "${FILES[@]}"; do
    read -r local_path dest_dir dest_name <<< "$entry"
    if [ ! -f "$local_path" ]; then
        echo "MISSING LOCAL FILE: $local_path — SKIPPED" >&2
        continue
    fi
    local_size=$(stat -c%s "$local_path")
    device_size=$("${ADB[@]}" shell "run-as $PACKAGE stat -c%s ${dest_dir}/${dest_name}" 2>/dev/null | tr -d '\r' || true)
    if [ "$device_size" = "$local_size" ]; then
        echo "OK (already present): ${dest_name} (${local_size} bytes)"
        continue
    fi
    echo "PUSH: ${dest_name} (${local_size} bytes)"
    "${ADB[@]}" push "$local_path" "/data/local/tmp/${dest_name}"
    "${ADB[@]}" shell "cat /data/local/tmp/${dest_name} | run-as $PACKAGE sh -c 'cat > ${dest_dir}/${dest_name}'"
    "${ADB[@]}" shell "rm -f /data/local/tmp/${dest_name}"
    device_size=$("${ADB[@]}" shell "run-as $PACKAGE stat -c%s ${dest_dir}/${dest_name}" | tr -d '\r')
    if [ "$device_size" = "$local_size" ]; then
        echo "  VERIFIED: ${dest_name}"
    else
        echo "  SIZE MISMATCH: ${dest_name} local=${local_size} device=${device_size}" >&2
        exit 1
    fi
done

echo "All models pushed and size-verified."
