#!/usr/bin/env bash
# Vendor sherpa_onnx + sherpa_onnx_android at a pinned upstream tag.
#
# WHY THIS EXISTS
# ---------------
# sherpa_onnx_android 1.12.34-1.12.36 on pub.dev bundle ONNX Runtime 1.23.2,
# whose MLAS KleidiAI SME2 dispatch SIGILLs on Qualcomm Oryon cores (Snapdragon
# 8 Elite / OnePlus 13). See microsoft/onnxruntime#27884.
#
# Upstream sherpa-onnx v1.12.37+ bumped to ORT 1.24.3 which has the SME detection
# fix, but has not yet been published to pub.dev (latest pub version: 1.12.36).
#
# This script pulls the v1.12.38 Dart sources and pre-built Android natives
# directly from the upstream GitHub release, so sensorium can path-dep them
# until pub.dev catches up.
#
# WHEN TO DELETE
# --------------
# When `sherpa_onnx_android` >=1.12.37 is published to pub.dev, revert
# sensorium/pubspec.yaml to pub version pins and `rm -rf third_party/`.
#
# USAGE
# -----
# Run from any directory:
#   sensorium/third_party/fetch_sherpa_onnx.sh
# Idempotent: safe to re-run. Writes into sensorium/third_party/.

set -euo pipefail

SHERPA_TAG="v1.12.38"
ANDROID_TARBALL_SHA256="2e7a90f16b45839e24e295db1d130e67430016c10cc509acfa82b8e89d5b83df"
TARBALL_NAME="sherpa-onnx-${SHERPA_TAG}-android.tar.bz2"
TARBALL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/${SHERPA_TAG}/${TARBALL_NAME}"
REPO_URL="https://github.com/k2-fsa/sherpa-onnx.git"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "[1/5] Downloading ${TARBALL_NAME}..."
curl -fsSL -o "${WORK_DIR}/${TARBALL_NAME}" "${TARBALL_URL}"

echo "[2/5] Verifying SHA256..."
ACTUAL_SHA="$(sha256sum "${WORK_DIR}/${TARBALL_NAME}" | awk '{print $1}')"
if [ "${ACTUAL_SHA}" != "${ANDROID_TARBALL_SHA256}" ]; then
    echo "ERROR: SHA256 mismatch"
    echo "  expected: ${ANDROID_TARBALL_SHA256}"
    echo "  actual:   ${ACTUAL_SHA}"
    exit 1
fi

echo "[3/5] Extracting native libs..."
mkdir -p "${WORK_DIR}/tarball"
tar -xjf "${WORK_DIR}/${TARBALL_NAME}" -C "${WORK_DIR}/tarball"

echo "[4/5] Cloning sherpa-onnx ${SHERPA_TAG} Dart sources..."
git clone --depth 1 --branch "${SHERPA_TAG}" --quiet "${REPO_URL}" "${WORK_DIR}/src"

# Wipe any previous vendored package dirs (but keep this script and README).
rm -rf "${SCRIPT_DIR}/sherpa_onnx" "${SCRIPT_DIR}/sherpa_onnx_android"

# Copy the two Dart packages we need (Android-only; other platforms use pub).
cp -r "${WORK_DIR}/src/flutter/sherpa_onnx" "${SCRIPT_DIR}/sherpa_onnx"
cp -r "${WORK_DIR}/src/flutter/sherpa_onnx_android" "${SCRIPT_DIR}/sherpa_onnx_android"

# Drop pre-built natives into sherpa_onnx_android.
# We deliberately skip libsherpa-onnx-jni.so — the Dart FFI path uses
# libsherpa-onnx-c-api.so directly; jni is for the Kotlin/Java API, unused here.
# This matches exactly what pub.dev's sherpa_onnx_android 1.12.36 shipped.
echo "[5/5] Installing native libs into sherpa_onnx_android..."
for ABI in arm64-v8a armeabi-v7a x86 x86_64; do
    DEST="${SCRIPT_DIR}/sherpa_onnx_android/android/src/main/jniLibs/${ABI}"
    mkdir -p "${DEST}"
    cp "${WORK_DIR}/tarball/jniLibs/${ABI}/libonnxruntime.so" "${DEST}/"
    cp "${WORK_DIR}/tarball/jniLibs/${ABI}/libsherpa-onnx-c-api.so" "${DEST}/"
    cp "${WORK_DIR}/tarball/jniLibs/${ABI}/libsherpa-onnx-cxx-api.so" "${DEST}/"
done

# Patch vendored sherpa_onnx/pubspec.yaml to path-dep sherpa_onnx_android and
# relax federation constraints. Upstream ships ^1.12.38 for all federation
# members, but only Android is path-vendored here; the other platforms still
# resolve to pub.dev (pinned via dependency_overrides in sensorium/pubspec.yaml).
# Without this patch, pub's version solver rejects the mixed setup.
SHERPA_PUBSPEC="${SCRIPT_DIR}/sherpa_onnx/pubspec.yaml"
python3 - "${SHERPA_PUBSPEC}" <<'PYEOF'
import re, sys
path = sys.argv[1]
text = open(path).read()
# Switch sherpa_onnx_android to path dep
text = re.sub(
    r'  sherpa_onnx_android: \^1\.12\.38\n',
    '  sherpa_onnx_android:\n    path: ../sherpa_onnx_android\n',
    text, count=1,
)
# Relax other federation members to >=1.12.36 so pub.dev 1.12.36 can satisfy them
for pkg in ('sherpa_onnx_macos', 'sherpa_onnx_linux', 'sherpa_onnx_windows', 'sherpa_onnx_ios'):
    text = re.sub(
        rf'  {pkg}: \^1\.12\.38\n',
        f'  {pkg}: ">=1.12.36 <2.0.0"\n',
        text, count=1,
    )
open(path, 'w').write(text)
PYEOF

# Write a VERSION manifest so provenance is obvious.
cat > "${SCRIPT_DIR}/sherpa_onnx_android/VENDORED_VERSION" <<EOF
sherpa-onnx upstream tag: ${SHERPA_TAG}
tarball:                  ${TARBALL_NAME}
tarball sha256:           ${ANDROID_TARBALL_SHA256}
ORT version (pinned):     1.24.3
fetched on:               $(date -u +%Y-%m-%dT%H:%M:%SZ)
reason:                   ORT SME SIGILL fix on Snapdragon 8 Elite (Oryon). See microsoft/onnxruntime#27884 and sensorium/third_party/README.md.
EOF

echo
echo "Done. Vendored sherpa_onnx ${SHERPA_TAG} under ${SCRIPT_DIR}/"
echo "Next: run 'flutter pub get' in sensorium/"
