#!/usr/bin/env python3
"""Create the local character-language model from FrequencyWords 2018 lists.

The generated EN/RU word and character-ngram data is CC BY-SA 4.0.
See Resources/LanguageModel/ATTRIBUTION.txt.
No network use. Input format: one word and corpus occurrence count per line.
"""
import argparse
import collections
import math
import pathlib
import re

ALPHABET = {
    "en": re.compile(r"[a-z]+"),
    "ru": re.compile(r"[а-яё]+"),
}

def generate(language, source, destination):
    words = {}
    for line in source.read_text(encoding="utf-8").splitlines():
        fields = line.strip().split()
        if len(fields) != 2:
            continue
        word, raw = fields
        word = word.lower()
        if not ALPHABET[language].fullmatch(word) or not raw.isdigit() or len(word) > 32:
            continue
        words[word] = max(words.get(word, 0), int(raw))
    ranked = sorted(words.items(), key=lambda item: (-item[1], item[0]))

    # A tempered count limits the dominance of a handful of function words,
    # while retaining modern usage-frequency information.
    counts = collections.Counter()
    for word, frequency in ranked:
        weight = max(1, round(frequency ** 0.35 * 10))
        padded = "^" + word + "$"
        for n in range(1, 5):
            for i in range(len(padded) - n + 1):
                counts[padded[i:i+n]] += weight

    lexicon = destination / f"{language}-words.tsv"
    lexicon.write_text("".join(f"{word}\t{frequency}\n" for word, frequency in ranked), encoding="utf-8")
    ngrams = destination / f"{language}-ngrams.tsv"
    ngrams.write_text("".join(f"{gram}\t{count}\n" for gram, count in sorted(counts.items())), encoding="utf-8")
    print(f"{language}: {len(ranked)} words; {len(counts)} character ngrams")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--english", type=pathlib.Path, required=True)
    parser.add_argument("--russian", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path, default=pathlib.Path("Resources/LanguageModel"))
    arguments = parser.parse_args()
    arguments.output.mkdir(parents=True, exist_ok=True)
    generate("en", arguments.english, arguments.output)
    generate("ru", arguments.russian, arguments.output)

if __name__ == "__main__":
    main()
