#!/bin/bash
# Build liblens_ort.so for desktop tests, against /usr/local/lib/libonnxruntime.so.
# The tests load ./liblens_ort.so from lens/dart. Android builds happen in the app.
set -euo pipefail
cd "$(dirname "$0")/.."
gcc -shared -fPIC -O2 -Wall -Isrc src/lens_ort.c \
  -L/usr/local/lib -lonnxruntime -lpthread -Wl,-rpath,/usr/local/lib \
  -o liblens_ort.so
readelf -Ws --dyn-syms liblens_ort.so | grep -E 'UND OrtGetApiBase'
