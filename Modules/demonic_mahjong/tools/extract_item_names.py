#!/usr/bin/env python3
"""Extract only bilingual item name terms from the installed Unity serialized asset.

Developer data-generation tool; not used by the build, Worker or game runtime.
Pass the exact installed Resources/Data/sharedassets0.assets as the argument.
"""
import argparse
from collections import defaultdict
import hashlib
import json
import mmap
from pathlib import Path
import re
import struct

TERM = re.compile(rb"(LingYong|Offering|Relic)/Individual/([0-9]+)_([0-9a-f]{32})/Name")


def names_from_asset(path):
    matches = defaultdict(set)

    def u32(buf, offset):
        return struct.unpack_from("<I", buf, offset)[0]

    with path.open("rb") as source, mmap.mmap(source.fileno(), 0, access=mmap.ACCESS_READ) as buf:
        for match in TERM.finditer(buf):
            start, _ = match.span()
            term = match.group()
            if start < 4 or start % 4 or not len(term) <= u32(buf, start - 4) <= len(term) + 3:
                continue
            offset = start + ((u32(buf, start - 4) + 3) & ~3)
            if u32(buf, offset) != 0 or u32(buf, offset + 4) != 7:
                continue  # Not the serialized I2 term translation list.
            pos = offset + 8
            translations = []
            for _ in range(7):
                length = u32(buf, pos)
                pos += 4
                if length > 1000 or pos + length > len(buf):
                    break
                try:
                    translations.append(buf[pos:pos + length].decode("utf-8"))
                except UnicodeDecodeError:
                    break
                pos += (length + 3) & ~3
            if len(translations) == 7 and all(translations[:2]):
                matches[term.decode("ascii")].add(tuple(translations[:2]))
        digest = hashlib.sha256(buf).hexdigest()

    # Some serialized name keys are reused for conflicting text. Do not
    # manufacture a name by taking whichever record happened to come last.
    result = {
        key: dict(zip(("zh-CN", "en"), next(iter(values))))
        for key, values in matches.items() if len(values) == 1
    }
    return result, digest, sorted(k for k, v in matches.items() if len(v) != 1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    names, digest, conflicts = names_from_asset(args.asset)
    args.output.write_text(json.dumps(names, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n")
    print("source SHA-256:", digest)
    print("unique bilingual names:", len(names))
    print("omitted conflicting name terms:", conflicts)
