"""Read authored and edited Hades II journey bytes without consulting the worker's codec."""
from collections import namedtuple
import io
import struct
import zlib

from hades2_raw_corpus import unpack_lz4


class Table:
    """Boolean true and numeric 1 are different Lua keys."""
    def __init__(self, pairs, array_size):
        self.pairs = list(pairs)
        self.array_size = array_size
        self._values = {(isinstance(k, bool), k): v for k, v in self.pairs}

    def __getitem__(self, key):
        return self._values[isinstance(key, bool), key]

    def get(self, key):
        return self._values.get((isinstance(key, bool), key))

    def __contains__(self, key):
        return (isinstance(key, bool), key) in self._values


JourneySave = namedtuple("JourneySave", "timestamp completed_runs roots header")


def read_save(path):
    data = path.read_bytes()
    assert data[:4] == b"SGB1" and struct.unpack_from("<I", data, 4)[0] == zlib.adler32(data[8:]), path
    stream = io.BytesIO(data[8:])

    def fields(layout):
        return struct.unpack(layout, stream.read(struct.calcsize(layout)))

    def sized():
        return stream.read(fields("<I")[0])

    version, flags, timestamp = fields("<HHQ")
    assert version in (17, 18)
    def string():
        return sized().decode("utf-8", "surrogateescape")
    location = string()
    completed, accumulated, shrine, meta = fields("<IIII")
    cosmetics = fields("<I")[0] if version == 18 else None
    easy, hard = fields("<BB")
    notable = tuple(string() for _ in range(fields("<I")[0]))
    header = dict(game_version=version, save_flags=flags, location=location, timestamp=timestamp,
                  completed_runs=completed, accumulated_meta_points=accumulated, active_shrine_points=shrine,
                  meta_upgrade_level=meta, cosmetics_points=cosmetics, easy_mode=easy, hard_mode=hard,
                  notable_lua_data=notable, map_name=string(), next_map_name=string())
    block = sized()
    assert not stream.read(1), path
    # Independently bound this small authored fixture, not arbitrary player saves.
    limit = 64 * 1024
    lua = unpack_lz4(block, limit)
    assert 0 < len(lua) < limit, path
    stream = io.BytesIO(lua)

    def value():
        tag = stream.read(1)
        if tag == b"-":
            return None
        if tag in (b"0", b"1"):
            return tag == b"1"
        if tag == b"N":
            return fields("<d")[0]
        if tag == b"S":
            return sized().decode("utf-8", errors="surrogateescape")
        assert tag == b"T", (path, tag)
        array, hashed = fields("<II")
        return Table(((value(), value()) for _ in range(array + hashed)), array)

    roots = [value() for _ in range(fields("<B")[0])]
    assert not stream.read(1), path
    return JourneySave(timestamp, completed, roots, header)
