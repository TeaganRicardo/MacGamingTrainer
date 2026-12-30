#!/usr/bin/env python3
"""Extract actual RelicId -> I2 name keys from exact installed Unity objects."""
import argparse
from collections import defaultdict
from contextlib import ExitStack
import json
from pathlib import Path
import struct

from extract_saved_inventory_catalog import ASSETS, unity_asset, string, u32, descendant_types


def extract(root: Path):
    # Same v39 metadata hierarchy traversal as the existing Offering catalog,
    # with a different explicit base class.
    descendants = descendant_types(root / "il2cpp_data/Metadata/global-metadata.dat",
                                   ("MaJiang.PlayMaJiang.Player.Relic", "RelicDisplay"))
    with ExitStack() as stack:
        assets = {name: unity_asset(root / name, stack) for name in ASSETS}
        buf, objects, _, _ = assets["globalgamemanagers.assets"]
        scripts = set()
        for pid, (start, _, (cls, _)) in objects.items():
            if cls != 115:
                continue
            _, pos = string(buf, start)
            name, pos = string(buf, pos + 20)
            space, pos = string(buf, pos)
            assembly, _ = string(buf, pos)
            if assembly == "MaJiang" and (space, name) in descendants:
                scripts.add(pid)
        rows = defaultdict(set)
        for filename in ASSETS[:2]:
            buf, objects, refs, ext = assets[filename]
            for _, (start, length, (cls, idx)) in objects.items():
                if cls != 114 or idx < 0:
                    continue
                fileid, script = refs[idx]
                if fileid == 0 or ext[fileid - 1] != "globalgamemanagers.assets" or script not in scripts:
                    continue
                assert struct.unpack_from("<iq", buf, start + 16) == (fileid, script)
                _, pos = string(buf, start + 28)
                # Exact base serialized fields: enum displayId, then
                # LocalizedString displayNameTerm/mTerm.
                item_id = u32(buf, pos)
                term, _ = string(buf, pos + 4)
                if item_id > 0 and term.startswith("Relic/") and term.endswith("/Name"):
                    rows[item_id].add(term)
                elif item_id > 0 and term.startswith("Relic/Name/"):
                    rows[item_id].add(term)
        return {str(id): next(iter(terms)) for id, terms in rows.items() if len(terms) == 1}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.write_text(json.dumps(extract(args.data), ensure_ascii=False, indent=2, sort_keys=True) + "\n")
