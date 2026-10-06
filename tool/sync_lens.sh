#!/bin/bash
# Re-copy third_party/lens from a lens checkout. Copies exactly the files git
# tracks there, nothing else: the working directory also holds ~87 MB of
# gitignored build output and two untracked .so files.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:-$HERE/../../lens/dart}"
DEST="$HERE/../third_party/lens"
[ -d "$SRC/.git" ] || [ -d "$SRC/../.git" ] || {
  echo "not a lens checkout: $SRC"; exit 1; }
rm -rf "$DEST"
mkdir -p "$DEST"
(cd "$SRC" && git ls-files .) | while read -r f; do
  mkdir -p "$DEST/$(dirname "$f")"
  cp "$SRC/$f" "$DEST/$f"
done
sha=$(cd "$SRC" && git rev-parse --short HEAD)
echo "copied $(find "$DEST" -type f | wc -l) files from lens $sha"
echo "update the commit in third_party/lens/VENDORED.md to $sha"
