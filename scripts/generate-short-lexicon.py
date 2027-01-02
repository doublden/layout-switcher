#!/usr/bin/env python3
"""Extract 2–5 letter frequencies from wordfreq small cB lists (CC BY-SA 4.0).
The upstream gzipped MessagePack inputs must be supplied locally; no network.
Only the limited MessagePack types in these data files are accepted.
"""
import argparse
import gzip
import pathlib
import re

class Reader:
    def __init__(self, data):
        self.data = data
        self.pos = 0
    def read(self, n):
        if n < 0 or self.pos+n > len(self.data):
            raise ValueError("Truncated MessagePack")
        result = self.data[self.pos:self.pos+n]
        self.pos += n
        return result
    def number(self, n):
        return int.from_bytes(self.read(n), 'big')
    def unpack(self):
        x = self.number(1)
        if x < 0x80: return x
        if 0x80 <= x < 0x90: return {self.unpack(): self.unpack() for _ in range(x-0x80)}
        if 0x90 <= x < 0xA0: return [self.unpack() for _ in range(x-0x90)]
        if 0xA0 <= x < 0xC0: return self.read(x-0xA0).decode('utf-8')
        if x in (0xCC,0xCD,0xCE): return self.number({0xCC:1,0xCD:2,0xCE:4}[x])
        if x in (0xD9,0xDA,0xDB): return self.read(self.number({0xD9:1,0xDA:2,0xDB:4}[x])).decode('utf-8')
        if x in (0xDC,0xDD): return [self.unpack() for _ in range(self.number(2 if x==0xDC else 4))]
        raise ValueError(f"Unsupported MessagePack value {x:02x}")

def extract(lang, src, dest):
    reader = Reader(gzip.decompress(src.read_bytes()))
    data = reader.unpack()
    if reader.pos != len(reader.data) or data[0] != {'format':'cB','version':1}:
        raise ValueError("Unexpected wordfreq format")
    pattern = re.compile(r'[a-z]{2,5}' if lang == 'en' else r'[а-яё]{2,5}')
    results = {}
    for index, words in enumerate(data[1:]):
        for word in words:
            if pattern.fullmatch(word):
                results[word] = max(results.get(word, 0), 900-index)
    dest.write_text(''.join(f'{word}\t{score}\n' for word, score in sorted(results.items())), encoding='utf-8')
    print(f'{lang}: {len(results)} short entries')

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--input', type=pathlib.Path, required=True)
    parser.add_argument('--output', type=pathlib.Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    for lang in ('en', 'ru'):
        extract(lang, args.input/f'small_{lang}.msgpack.gz', args.output/f'{lang}-short-frequencies.tsv')
