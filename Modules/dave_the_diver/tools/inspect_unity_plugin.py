# /// script
# requires-python = ">=3.10"
# dependencies = ["UnityPy==1.25.4"]
# ///
"""Print the registration evidence for an unmodified Unity settings asset. No file writes."""

import argparse
import hashlib
import json
from pathlib import Path
import struct


def evidence(path: Path) -> dict:
    import UnityPy

    data = path.read_bytes()
    source = UnityPy.load(str(path))
    header = source.file.header
    if header.version != 22 or header.endian != "<" or header.file_size != len(data):
        raise ValueError("Unsupported Unity serialization format")
    objects = list(source.objects)
    settings, = [obj for obj in objects if obj.type.name == "BuildSettings"]
    tree = settings.read_typetree()
    name = "MGTDaveUnity"
    if name in tree["preloadedPlugins"]:
        raise ValueError("Use a clean Steam installation or the verified original backup")

    # Emit locations, never game content. Reject a layout the Swift writer cannot preserve.
    def entry(obj):
        row = struct.pack("<qqI", obj.path_id, obj.byte_start - header.data_offset, obj.byte_size)
        table = data[:header.data_offset]
        if table.count(row) != 1:
            raise ValueError("Ambiguous serialized object")
        return table.index(row)

    start = entry(settings)
    after = sorted((obj for obj in objects if obj.byte_start > settings.byte_start), key=entry)
    if [entry(obj) for obj in after] != [start + 24 * i for i in range(1, len(after) + 1)]:
        raise ValueError("Unexpected Unity object order")
    encoded = bytearray(struct.pack("<I", len(tree["preloadedPlugins"])))
    for plugin in tree["preloadedPlugins"]:
        raw = plugin.encode()
        encoded += struct.pack("<I", len(raw)) + raw
        encoded += bytes(-len(encoded) % 4)
    original = settings.get_raw_data()
    if original.count(encoded) != 1:
        raise ValueError("Ambiguous Unity plug-in list")
    count = settings.byte_start + original.index(encoded)
    tree["preloadedPlugins"].append(name)
    settings.save_typetree(tree)
    change = len(settings.data) - settings.byte_size
    if change != 16:
        raise ValueError("Unexpected BuildSettings length change")
    modified = bytearray(data)
    modified[settings.byte_start:settings.byte_start + settings.byte_size] = settings.data
    struct.pack_into(">Q", modified, 24, len(modified))
    struct.pack_into("<I", modified, start + 16, settings.byte_size + change)
    for obj in after:
        struct.pack_into("<Q", modified, entry(obj) + 8, obj.byte_start - header.data_offset + change)

    result = UnityPy.load(bytes(modified))
    by_id = {obj.path_id: obj for obj in result.objects}
    if len(by_id) != len(objects) or by_id[settings.path_id].read_typetree() != tree:
        raise ValueError("BuildSettings verification failed")
    for obj in objects:
        if obj != settings and obj.get_raw_data() != by_id[obj.path_id].get_raw_data():
            raise ValueError("Unrelated Unity object changed")
    return {
        "schemaVersion": 1, "original": hashlib.sha256(data).hexdigest(),
        "prepared": hashlib.sha256(modified).hexdigest(),
        "buildSettingsEntry": start, "followingObjects": len(after),
        "pluginCountOffset": count, "pluginListEnd": count + len(encoded),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("globalgamemanagers", type=Path)
    print(json.dumps(evidence(parser.parse_args().globalgamemanagers), indent=2))
