"""Metadata policy for Trainer-owned save copies."""

import errno
import ctypes
import os
from pathlib import Path
import shutil
import stat
import sys

_LOCKING_FLAGS = sum(
    getattr(stat, name, 0)
    for name in (
        'UF_IMMUTABLE',
        'SF_IMMUTABLE',
        'UF_APPEND',
        'SF_APPEND',
        'UF_NOUNLINK',
        'SF_NOUNLINK',
    )
)
if hasattr(os, 'chflags'):
    _fchflags = ctypes.CDLL(None, use_errno=True).fchflags
    _fchflags.argtypes = (ctypes.c_int, ctypes.c_uint)
    _fchflags.restype = ctypes.c_int

if sys.platform == 'darwin':
    # Python's os xattr API is unavailable on macOS. Use only descriptor-bound
    # sys/xattr.h operations, including for the native binary Finder tag value.
    _libc = ctypes.CDLL(None, use_errno=True)
    _flistxattr = _libc.flistxattr
    _flistxattr.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int)
    _flistxattr.restype = ctypes.c_ssize_t
    _fgetxattr = _libc.fgetxattr
    _fgetxattr.argtypes = (
        ctypes.c_int,
        ctypes.c_char_p,
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.c_uint32,
        ctypes.c_int,
    )
    _fgetxattr.restype = ctypes.c_ssize_t
    _fsetxattr = _libc.fsetxattr
    _fsetxattr.argtypes = _fgetxattr.argtypes
    _fsetxattr.restype = ctypes.c_int


def _set_flags(descriptor, flags):
    if _fchflags(descriptor, flags) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def _native_xattr_bytes(read):
    size = read(None, 0)
    if size < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    if size == 0:
        return b''
    buffer = ctypes.create_string_buffer(size)
    count = read(buffer, size)
    if count < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    return buffer.raw[:count]


def _darwin_listxattr(descriptor):
    names = _native_xattr_bytes(lambda buffer, size: _flistxattr(descriptor, buffer, size, 0))
    return names.split(b'\0')[:-1]


def _darwin_getxattr(descriptor, name):
    return _native_xattr_bytes(lambda buffer, size: _fgetxattr(descriptor, name, buffer, size, 0, 0))


def _darwin_setxattr(descriptor, name, value):
    if _fsetxattr(descriptor, name, ctypes.create_string_buffer(value), len(value), 0, 0) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def _copy_xattrs(source_fd, destination_fd):
    if sys.platform == 'darwin':
        listxattr, getxattr, setxattr = _darwin_listxattr, _darwin_getxattr, _darwin_setxattr
    elif hasattr(os, 'listxattr'):
        listxattr, getxattr, setxattr = os.listxattr, os.getxattr, os.setxattr
    else:
        return
    try:
        names = listxattr(source_fd)
    except OSError as error:
        # A filesystem without source attributes has nothing to copy. Once an
        # attribute is enumerated, any read/write failure must abort the copy.
        if error.errno in (errno.ENOTSUP, errno.EOPNOTSUPP):
            return
        raise
    for name in names:
        setxattr(destination_fd, name, getxattr(source_fd, name))


def copy_save_metadata(source_fd, destination_fd, *, timestamps=None):
    """Preserve ordinary metadata, excluding flags that lock owned artifacts.

    Backups and restores retain source timestamps. Edits supply the generated
    byte file's timestamps while taking other metadata from the pre-write copy.
    """
    metadata = os.fstat(source_fd)
    _copy_xattrs(source_fd, destination_fd)
    os.fchmod(destination_fd, stat.S_IMODE(metadata.st_mode))
    if hasattr(os, 'chflags'):
        _set_flags(destination_fd, metadata.st_flags & ~_LOCKING_FLAGS)
    os.utime(destination_fd, ns=timestamps if timestamps is not None else (metadata.st_atime_ns, metadata.st_mtime_ns))


def copy_owned_save_file(source, destination, *, sync=False):
    with Path(source).open('rb') as original:
        copy_owned_save_contents(original, destination, sync=sync)


def copy_owned_save_contents(original, destination, *, sync=False):
    with Path(destination).open('xb') as copied:
        shutil.copyfileobj(original, copied)
        copied.flush()
        copy_save_metadata(original.fileno(), copied.fileno())
        if sync:
            os.fsync(copied.fileno())


def _clear_owned_locking_flags(descriptor):
    metadata = os.fstat(descriptor)
    if metadata.st_flags & _LOCKING_FLAGS:
        _set_flags(descriptor, metadata.st_flags & ~_LOCKING_FLAGS)
    if not stat.S_ISDIR(metadata.st_mode):
        return
    for name in os.listdir(descriptor):
        item = os.stat(name, dir_fd=descriptor, follow_symlinks=False)
        if not (stat.S_ISDIR(item.st_mode) or stat.S_ISREG(item.st_mode)):
            continue
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        if stat.S_ISDIR(item.st_mode):
            flags |= os.O_DIRECTORY
        child = os.open(name, flags, dir_fd=descriptor)
        try:
            _clear_owned_locking_flags(child)
        finally:
            os.close(child)


def remove_owned_save_tree(path):
    # Old private copies can carry source flags. Bind every flag change to a
    # non-symlink descriptor so a replaced staging name cannot unlock a target.
    if hasattr(os, 'chflags'):
        descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            _clear_owned_locking_flags(descriptor)
        finally:
            os.close(descriptor)
    shutil.rmtree(path)
