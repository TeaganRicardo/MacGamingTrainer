"""Read authored and edited Hades II journey bytes without consulting the worker's codec."""
from collections import namedtuple
import io
import struct
import zlib

from hades2_raw_corpus import unpack_lz4


class Table:
    """Boolean true and numeric 1 are different Lua keys."""
    def __init__(self, pairs):
        self._values = {(isinstance(k, bool), k): v for k, v in pairs}

    def __getitem__(self, key):
        return self._values[isinstance(key, bool), key]

    def get(self, key):
        return self._values.get((isinstance(key, bool), key))

    def __contains__(self, key):
        return (isinstance(key, bool), key) in self._values


JourneySave = namedtuple("JourneySave", "timestamp completed_runs roots")


def read_save(path):
    data = path.read_bytes()
    assert data[:4] == b"SGB1" and struct.unpack_from("<I", data, 4)[0] == zlib.adler32(data[8:]), path
    stream = io.BytesIO(data[8:])

    def fields(layout):
        return struct.unpack(layout, stream.read(struct.calcsize(layout)))

    def sized():
        return stream.read(fields("<I")[0])

    version, _, timestamp = fields("<HHQ")
    assert version == 18
    sized()  # location
    completed, *_ = fields("<IIIIIBB")
    for _ in range(fields("<I")[0] + 2):  # notable roots, current and next map
        sized()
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
        count = sum(fields("<II"))
        return Table((value(), value()) for _ in range(count))

    roots = [value() for _ in range(fields("<B")[0])]
    assert not stream.read(1), path
    return JourneySave(timestamp, completed, roots)
