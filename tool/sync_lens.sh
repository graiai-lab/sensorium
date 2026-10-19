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
[ -z "$(cd "$SRC" && git status --porcelain .)" ] || {
  echo "lens/dart has uncommitted changes: commit them first"; exit 1; }
# VENDORED.md is this repo's note about the copy, not a lens file: keep it
NOTE=$(mktemp)
cp "$DEST/VENDORED.md" "$NOTE"
rm -rf "$DEST"
mkdir -p "$DEST"
(cd "$SRC" && git ls-files .) | while read -r f; do
  mkdir -p "$DEST/$(dirname "$f")"
  cp "$SRC/$f" "$DEST/$f"
done
sha=$(cd "$SRC" && git rev-parse --short=11 HEAD)
sed -E "s/commit \`[0-9a-f]+\`, on\$/commit \`$sha\`, on/; s/^[0-9]{4}-[0-9]{2}-[0-9]{2}\. The [0-9]+ files git tracks/$(date +%F). The $(cd "$SRC" && git ls-files . | wc -l) files git tracks/; s/files git tracks there, [0-9]+ KB/files git tracks there, $(du -sk --exclude=VENDORED.md "$DEST" | cut -f1) KB/" \
  "$NOTE" > "$DEST/VENDORED.md"
rm -f "$NOTE"
grep -q "commit \`$sha\`" "$DEST/VENDORED.md" || { echo "VENDORED.md commit not rewritten"; exit 1; }
echo "copied $(find "$DEST" -type f | wc -l) files from lens $sha; VENDORED.md names it"
