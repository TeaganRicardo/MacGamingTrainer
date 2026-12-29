#!/usr/bin/env python3
"""Generate the exact stopped inventory bounds from installed Unity v22 assets.

Developer data-generation only. Input is the game's Resources/Data directory,
not an arbitrary downloaded catalog. No raw assets are copied into the pack.
"""
import argparse
from collections import defaultdict
from contextlib import ExitStack
import hashlib
import json
import mmap
from pathlib import Path
import struct

ASSETS = ("sharedassets0.assets", "sharedassets3.assets", "globalgamemanagers.assets")


def u32(buf, pos):
    return struct.unpack_from("<I", buf, pos)[0]


def string(buf, pos):
    length = u32(buf, pos)
    assert 0 <= length < 1000
    pos += 4
    return buf[pos:pos + length].rstrip(b"\0").decode("utf-8"), pos + ((length + 3) & ~3)


def unity_asset(path, stack):
    buf = stack.enter_context(mmap.mmap(stack.enter_context(path.open("rb")).fileno(), 0, access=mmap.ACCESS_READ))
    assert struct.unpack_from(">I", buf, 8)[0] == 22 and buf[16] == 0
    _, size, data = struct.unpack_from(">IQQ", buf, 20)
    assert size == len(buf)
    pos = buf.find(b"\0", 48) + 1
    _, has_tree, count = struct.unpack_from("<i?i", buf, pos)
    pos += 9
    assert not has_tree
    types = []
    for _ in range(count):
        cls, _, script = struct.unpack_from("<i?h", buf, pos)
        pos += 23 + (16 if cls == 114 else 0)
        types.append((cls, script))
    count = u32(buf, pos)
    pos += 4
    objects = {}
    for _ in range(count):
        pos = (pos + 3) & ~3
        pathid, offset, length, tid = struct.unpack_from("<qQIi", buf, pos)
        pos += 24
        assert pathid not in objects and offset + length <= size - data
        objects[pathid] = (data + offset, length, types[tid])
    count = u32(buf, pos)
    pos += 4
    scripts = []
    for _ in range(count):
        fileid = u32(buf, pos)
        pos = (pos + 7) & ~3
        pid = struct.unpack_from("<q", buf, pos)[0]
        pos += 8
        scripts.append((fileid, pid))
    count = u32(buf, pos)
    pos += 4
    externals = []
    for _ in range(count):
        pos = buf.find(b"\0", pos) + 21
        end = buf.find(b"\0", pos)
        externals.append(Path(buf[pos:end].decode()).name)
        pos = end + 1
    return buf, objects, scripts, externals


def descendant_types(metadata):
    buf = metadata.read_bytes()
    assert u32(buf, 4) == 39
    tables = [struct.unpack_from("<III", buf, 8 + i * 12) for i in range(31)]

    def name(idx):
        start = tables[2][0] + idx
        return buf[start:buf.index(b"\0", start)].decode()

    types = []
    for i in range(tables[19][2]):
        start = tables[19][0] + i * 82
        types.append((name(u32(buf, start + 4)), name(u32(buf, start)), u32(buf, start + 8), u32(buf, start + 16)))
    parent = next(t[2] for t in types if t[:2] == ("MaJiang.PlayMaJiang.Player.Offering", "OfferingDisplay"))
    parents = {parent}
    found = {("MaJiang.PlayMaJiang.Player.Offering", "OfferingDisplay")}
    while True:
        new = [(ns, cls, tag) for ns, cls, tag, base in types if base in parents and tag not in parents]
        if not new:
            return found
        for ns, cls, tag in new:
            found.add((ns, cls))
            parents.add(tag)


def extract(root):
    descendants = descendant_types(root / "il2cpp_data/Metadata/global-metadata.dat")
    with ExitStack() as stack:
        assets = {name: unity_asset(root / name, stack) for name in ASSETS}
        buf, objects, _, _ = assets["globalgamemanagers.assets"]
        scripts = {}
        for pid, (start, _, (cls, _)) in objects.items():
            if cls != 115:  # MonoScript
                continue
            _, pos = string(buf, start)
            name, pos = string(buf, pos + 20)
            space, pos = string(buf, pos)
            assembly, _ = string(buf, pos)
            if assembly != "MaJiang":
                continue
            if (space, name) in descendants:
                scripts[pid] = "display"
            elif (space, name) == ("MaJiang.DataConstruct.Offering", "OfferingPayload"):
                scripts[pid] = "payload"
            elif (space, name) == ("MaJiang", "GlobalStaticDataManager"):
                scripts[pid] = "manager"
            elif (space, name) == ("MaJiang.DataConstruct", "GameConfig"):
                scripts[pid] = "config"

        payloads, displays, configs, manager_refs = {}, [], {}, []
        for filename in ASSETS[:2]:
            buf, objects, refs, ext = assets[filename]

            def pointer(pos):
                fileid, pathid = struct.unpack_from("<iq", buf, pos)
                return (filename if fileid == 0 else ext[fileid - 1], pathid)

            for pid, (start, _, (cls, idx)) in objects.items():
                if cls != 114 or idx < 0:
                    continue
                fileid, script = refs[idx]
                if fileid == 0 or ext[fileid - 1] != "globalgamemanagers.assets" or script not in scripts:
                    continue
                assert pointer(start + 16) == ("globalgamemanagers.assets", script)
                _, pos = string(buf, start + 28)
                kind = scripts[script]
                if kind == "config":
                    # Exact GameConfig field order from v39 metadata. The three
                    # limit integers occur at serialized field indices 20/22/24.
                    configs[(filename, pid)] = dict(zip(
                        ("spiritSlots", "spiritStorageSlots", "offeringSlots"),
                        (u32(buf, pos + 4 * i) for i in (20, 22, 24))))
                elif kind == "manager":
                    manager_refs.append(pointer(pos))  # actual _gameConfig PPtr
                elif kind == "payload":
                    item = u32(buf, pos)
                    term, pos = string(buf, pos + 4)
                    _, pos = string(buf, pos + 16)
                    level = u32(buf, pos + 20)  # two LocalizedString tails, usage enum, level
                    payloads[(filename, pid)] = (item, level, term)
                else:
                    count = u32(buf, pos)
                    if 0 < count <= 10:
                        displays.append([pointer(pos + 4 + j * 12) for j in range(count)])
        assert len(set(manager_refs)) == 1
        capacity = configs[manager_refs[0]]
        catalog = defaultdict(set)
        for refs in displays:
            if not all(ref in payloads for ref in refs):
                continue
            rows = [payloads[ref] for ref in refs]
            # Don't confuse a repeated/shared level payload with an editable
            # independent level; retain only exact index->payload correspondence.
            if len({row[0] for row in rows}) == 1 and all(row[1] == i for i, row in enumerate(rows)):
                catalog[str(rows[0][0])].add(tuple(row[2] for row in rows))
        levels = {item: list(next(iter(rows))) for item, rows in catalog.items() if len(rows) == 1}
        hashes = {filename: hashlib.sha256(assets[filename][0]).hexdigest() for filename in ASSETS}
        return {"capacity": capacity, "offeringLevels": levels, "sourceHashes": hashes}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path, help="installed .app/Contents/Resources/Data")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.write_text(json.dumps(extract(args.data), ensure_ascii=False, indent=2, sort_keys=True) + "\n")
