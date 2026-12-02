#!/usr/bin/env python3
"""Build a compact offline dictionary from the ECDICT CSV.

Source: https://github.com/skywind3000/ECDICT  (ecdict.csv, MIT licence)
The full CSV is ~63 MB / 770k entries. This script keeps the most useful
entries (exam vocabulary + high-frequency words with phonetics) and emits a
small JSON that ships inside the app bundle.

Usage:
    python3 tools/build_local_dict.py /path/to/ecdict.csv Resources/local_dict.json
"""

import csv
import json
import re
import sys

MAX_ENTRIES = 55000
WORD_RE = re.compile(r"^[A-Za-z][A-Za-z'\-]*$")
FORM_KEYS = {"p", "i", "d", "3", "s", "0", "r", "t"}


def frequency(value: str) -> int:
    try:
        n = int(value.strip())
        return n if n > 0 else 10**9
    except (ValueError, AttributeError):
        return 10**9


def main(source_path: str, output_path: str) -> None:
    rows = []
    with open(source_path, encoding="utf-8", newline="") as handle:
        for row in csv.DictReader(handle):
            word = row["word"].strip()
            if not WORD_RE.match(word):
                continue
            translation = row["translation"].strip()
            if not translation:
                continue
            phonetic = row["phonetic"].strip()
            tag = row["tag"].strip()
            # Exam words first, then high-frequency words, then entries with phonetics.
            score = (0 if tag else 1, frequency(row["frq"]), 0 if phonetic else 1)
            rows.append(
                (
                    score,
                    word.lower(),
                    {"p": phonetic, "t": translation, "g": tag},
                    row["exchange"].strip(),
                )
            )

    rows.sort(key=lambda item: item[0])
    rows = rows[:MAX_ENTRIES]

    entries = {}
    for _, word, entry, _ in rows:
        entries[word] = entry

    # Map inflected forms (ran, running, runs, children...) back to the base word.
    forms = {}
    for _, word, _, exchange in rows:
        if not exchange:
            continue
        for part in exchange.split("/"):
            if ":" not in part:
                continue
            key, value = part.split(":", 1)
            if key not in FORM_KEYS:
                continue
            value = value.strip().lower()
            if WORD_RE.match(value) and value != word and value not in entries:
                forms.setdefault(value, word)

    payload = {
        "v": 1,
        "source": "ECDICT (github.com/skywind3000/ECDICT)",
        "count": len(entries),
        "entries": entries,
        "forms": forms,
    }
    with open(output_path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False, separators=(",", ":"))

    print(f"wrote {output_path}: {len(entries)} entries, {len(forms)} inflected forms")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("usage: build_local_dict.py <ecdict.csv> <local_dict.json>", file=sys.stderr)
        sys.exit(1)
    main(sys.argv[1], sys.argv[2])
