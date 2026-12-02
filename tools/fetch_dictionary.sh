#!/usr/bin/env bash
# Download ECDICT and build the compact offline dictionary that ships in the app.
#
# Source: https://github.com/skywind3000/ECDICT  (ecdict.csv, MIT licence)
# The full CSV is ~66 MB / 770k entries. tools/build_local_dict.py keeps the most
# useful ones (exam vocabulary + high-frequency words with phonetics) and emits
# a ~5 MB JSON that goes into the app bundle.
#
# Usage:  bash tools/fetch_dictionary.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CSV="$ROOT/Resources/ecdict.csv"
OUT="$ROOT/Resources/local_dict.json"
URL="https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv"

if [ -f "$OUT" ] && [ "${FORCE:-0}" != "1" ]; then
  echo "offline dictionary already present: $OUT"
  exit 0
fi

if [ ! -f "$CSV" ]; then
  echo "downloading ECDICT (~66 MB)..."
  curl -L --fail --progress-bar -o "$CSV" "$URL"
fi

# A GitHub error page would poison the CSV, so sanity check it first.
if ! head -c 200 "$CSV" | grep -q "word,translation"; then
  echo "error: $CSV does not look like an ECDICT CSV" >&2
  exit 1
fi

echo "building compact dictionary..."
python3 "$ROOT/tools/build_local_dict.py" "$CSV" "$OUT"

rm -f "$CSV"
echo "done: $OUT ($(du -h "$OUT" | cut -f1))"
