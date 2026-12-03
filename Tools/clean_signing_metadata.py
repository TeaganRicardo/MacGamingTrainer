#!/usr/bin/env python3
import argparse
import ctypes
import errno
import os
import sys
from functools import lru_cache
from pathlib import Path


CLEANUP_XATTRS = frozenset({'com.apple.FinderInfo', 'com.apple.ResourceFork'})
# <sys/xattr.h>: act on a symbolic link itself, never on its target.
XATTR_NOFOLLOW = 0x0001


@lru_cache(maxsize=1)
def _libc():
    # The bundle holds thousands of files; one xattr process per file made each
    # pass take seconds, so read and remove the attributes in this process.
    if sys.platform != 'darwin':
        raise OSError('signing metadata cleanup needs macOS extended attributes')
    libc = ctypes.CDLL(None, use_errno=True)
    libc.listxattr.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int)
    libc.listxattr.restype = ctypes.c_ssize_t
    libc.removexattr.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int)
    libc.removexattr.restype = ctypes.c_int
    return libc


def _raise_errno(path):
    code = ctypes.get_errno()
    raise OSError(code, os.strerror(code), str(path))


def _tree_paths(root):
    yield root
    if root.is_symlink() or not root.is_dir():
        return
    for directory, names, files in os.walk(root, followlinks=False):
        base = Path(directory)
        yield from (base / name for name in names)
        yield from (base / name for name in files)


def _attributes(path):
    libc = _libc()
    encoded = os.fsencode(path)
    while True:
        size = libc.listxattr(encoded, None, 0, XATTR_NOFOLLOW)
        if size < 0:
            _raise_errno(path)
        if size == 0:
            return frozenset()
        names = ctypes.create_string_buffer(size)
        written = libc.listxattr(encoded, names, size, XATTR_NOFOLLOW)
        if written >= 0:
            return frozenset(os.fsdecode(name) for name in names.raw[:written].split(b'\0') if name)
        if ctypes.get_errno() != errno.ERANGE:
            _raise_errno(path)
        # The list grew between the two calls; size it again.


def _remove_attribute(path, name):
    if _libc().removexattr(os.fsencode(path), name.encode('utf-8'), XATTR_NOFOLLOW):
        _raise_errno(path)


def clean_signing_metadata(path, staging_root):
    root = Path(os.path.abspath(path))
    staging = Path(os.path.abspath(staging_root))
    if (not staging.is_dir() or staging.is_symlink() or root.parent != staging
            or root.suffix != '.app' or not root.is_dir() or root.is_symlink()
            or root.resolve().parent != staging.resolve()):
        raise ValueError(f'Cleanup target must be a real .app directly inside staging: {root}')
    for item in _tree_paths(root):
        for name in CLEANUP_XATTRS.intersection(_attributes(item)):
            _remove_attribute(item, name)
        remaining = CLEANUP_XATTRS.intersection(_attributes(item))
        if remaining:
            raise OSError(f'Unable to remove signing metadata from {item}: {sorted(remaining)}')


def main(argv=None):
    parser = argparse.ArgumentParser(
        description='Remove FinderInfo and ResourceFork from a staged signing target.'
    )
    parser.add_argument('path', type=Path)
    parser.add_argument('--staging-root', type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        clean_signing_metadata(args.path, args.staging_root)
    except (OSError, ValueError) as error:
        print(f'Cannot prepare clean signing target: {error}', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
