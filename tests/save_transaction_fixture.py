"""Inject a disk-operation fault while leaving the actual save transaction in use."""

from contextlib import contextmanager
from unittest.mock import patch

from core.save_restore import _SaveFileChange


@contextmanager
def intercept_save_mutations(interceptor):
    install = _SaveFileChange.install
    rollback = _SaveFileChange.rollback

    def install_file(change, key, progress):
        return interceptor(change.destination, lambda: install(change, key, progress))

    def rollback_file(change, has_checkpoint):
        return interceptor(change.destination, lambda: rollback(change, has_checkpoint))

    with patch.object(_SaveFileChange, 'install', install_file), patch.object(_SaveFileChange, 'rollback', rollback_file):
        yield
