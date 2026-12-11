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

SERIAL="${1:-${ANDROID_SERIAL:?pass the device serial or set ANDROID_SERIAL}}"
ADB=(adb -s "$SERIAL")
PACKAGE="ai.graiai.sensorium"
APP_DIR="/data/user/0/${PACKAGE}/app_flutter"
MODELS_DIR="${APP_DIR}/models"

GRAIAI=/home/grey/dev/graiai
# Parakeet unified + MedASR + Qwen3-ASR: the conversation fusion measured
# best on 2026-12-10 (ossicles fusion sweep). The same files the app's
# download list fetches; Qwen3-ASR at its 2026-03-25 revision.
PARAKEET=${GRAIAI}/ossicles/assets/models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming
# MedASR int8: the file the app's download list fetches (Grey 2026-12-09: no
# measured benefit from the full model.onnx, which this used to push).
MEDASR=${GRAIAI}/ossicles/assets/models/sherpa-onnx-medasr-ctc-en-int8-2025-12-25
QWEN3=${GRAIAI}/ossicles/assets/models/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25
LENS=${GRAIAI}/lens/server/models
WHISPER=${GRAIAI}/whisper.cpp/models

# Gemma MUST be the official HF artifact (litert-community/
# gemma-4-E4B-it-litert-lm). The thalamus checkpoints/ litertlm files are
# FINE-TUNED exports (from checkpoints/r3/merged) — pushing one of those
# on 2026-07-20 made note generation duplicate sections and tank quality
# ("all fine-tuning made Gemma worse"). Verified by sha256 below; re-download:
#   curl -L -o $GEMMA https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm
# NOTE 2026-07-22: deployment artifacts now live in ${GRAIAI}/models/ —
# never inside a training/checkpoints dir (thalamus/checkpoints was
# cleaned and took the previous copy with it).
GEMMA=${GRAIAI}/models/gemma-4-E4B-it.litertlm
GEMMA_SHA256=0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0

# "local_path dest_dir dest_name" triples (models/ unless noted; the Gemma
# litertlm sits in the app_flutter root where ModelManager scans for it). A
# dest_name may name a subfolder (Qwen3-ASR's tokenizer).
FILES=(
  "${PARAKEET}/encoder.int8.onnx ${MODELS_DIR} parakeet-unified-0.6b-encoder.int8.onnx"
  "${PARAKEET}/decoder.int8.onnx ${MODELS_DIR} parakeet-unified-0.6b-decoder.int8.onnx"
  "${PARAKEET}/joiner.int8.onnx ${MODELS_DIR} parakeet-unified-0.6b-joiner.int8.onnx"
  "${PARAKEET}/tokens.txt ${MODELS_DIR} parakeet-unified-0.6b-tokens.txt"
  "${MEDASR}/model.int8.onnx ${MODELS_DIR} medasr.onnx"
  "${MEDASR}/tokens.txt ${MODELS_DIR} medasr-tokens.txt"
  "${QWEN3}/conv_frontend.onnx ${MODELS_DIR} qwen3-asr-0.6b-conv_frontend.onnx"
  "${QWEN3}/encoder.int8.onnx ${MODELS_DIR} qwen3-asr-0.6b-encoder.int8.onnx"
  "${QWEN3}/decoder.int8.onnx ${MODELS_DIR} qwen3-asr-0.6b-decoder.int8.onnx"
  "${QWEN3}/tokenizer/vocab.json ${MODELS_DIR} qwen3-asr-0.6b-tokenizer/vocab.json"
  "${QWEN3}/tokenizer/merges.txt ${MODELS_DIR} qwen3-asr-0.6b-tokenizer/merges.txt"
  "${QWEN3}/tokenizer/tokenizer_config.json ${MODELS_DIR} qwen3-asr-0.6b-tokenizer/tokenizer_config.json"
  "${WHISPER}/ggml-large-v3-q8_0.bin ${MODELS_DIR} ggml-large-v3-q8_0.bin"
  "${LENS}/mdm-ner.onnx ${MODELS_DIR} mdm-ner.onnx"
  "${LENS}/mdm-ner.onnx.data ${MODELS_DIR} mdm-ner.onnx.data"
  "${LENS}/tokenizer.json ${MODELS_DIR} mdm-ner-tokenizer.json"
  "${LENS}/crf_transitions.json ${MODELS_DIR} mdm-ner-crf.json"
  "${GEMMA} ${APP_DIR} gemma-4-E4B-it.litertlm"
)

"${ADB[@]}" get-state >/dev/null || { echo "ERROR: device ${SERIAL} not connected"; exit 1; }

if [ -f "$GEMMA" ]; then
    echo "Verifying Gemma sha256 (guards against pushing a fine-tuned export)..."
    ACTUAL=$(sha256sum "$GEMMA" | cut -d' ' -f1)
    if [ "$ACTUAL" != "$GEMMA_SHA256" ]; then
        echo "ERROR: $GEMMA sha256 $ACTUAL != official $GEMMA_SHA256" >&2
        echo "Refusing to push a non-official Gemma model." >&2
        exit 1
    fi
    echo "  Gemma hash OK"
fi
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
    tmp_name="${dest_name//\//_}"
    "${ADB[@]}" shell run-as "$PACKAGE" mkdir -p "$(dirname "${dest_dir}/${dest_name}")"
    "${ADB[@]}" push "$local_path" "/data/local/tmp/${tmp_name}"
    "${ADB[@]}" shell "cat /data/local/tmp/${tmp_name} | run-as $PACKAGE sh -c 'cat > ${dest_dir}/${dest_name}'"
    "${ADB[@]}" shell "rm -f /data/local/tmp/${tmp_name}"
    device_size=$("${ADB[@]}" shell "run-as $PACKAGE stat -c%s ${dest_dir}/${dest_name}" | tr -d '\r')
    if [ "$device_size" = "$local_size" ]; then
        echo "  VERIFIED: ${dest_name}"
    else
        echo "  SIZE MISMATCH: ${dest_name} local=${local_size} device=${device_size}" >&2
        exit 1
    fi
done

echo "All models pushed and size-verified."
