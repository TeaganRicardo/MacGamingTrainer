import errno
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_resolution import DefaultSaveProvider, SaveProviderContext, SaveResolutionError, resolve_save_files

base = Path(tempfile.mkdtemp(prefix='mgt-save-resolution-'))
saves = base / 'saves'
saves.mkdir()
(saves / 'Profile1.sav').write_bytes(b'p1')
(saves / 'Profile2.sav').write_bytes(b'p2')
(saves / 'activeProfile').write_bytes(b'Profile1')
(saves / 'settings.json').write_bytes(b'not-save')
(saves / 'logs').mkdir()
(saves / 'logs' / 'runtime.log').write_bytes(b'not-save')

spec = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(saves), ('Profile*.sav', 'activeProfile')),),
    provider=None,
    hot_backup=True,
    restore_policy='hotPreferred',
    staged_restore=True,
)
rows = resolve_save_files(spec)
assert [(row.root_id, row.relative_path) for row in rows] == [
    ('main', 'Profile1.sav'),
    ('main', 'Profile2.sav'),
    ('main', 'activeProfile'),
]
assert all(row.source_path.is_file() for row in rows)
assert not any('settings.json' in row.relative_path or 'runtime.log' in row.relative_path for row in rows)

(saves / 'profiles').mkdir()
(saves / 'profiles' / 'slot.sav').write_bytes(b'nested')
nested = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(saves), ('profiles/*.sav',)),),
    provider=None, hot_backup=False, restore_policy='stoppedOnly', staged_restore=False,
)
assert [(row.root_id, row.relative_path) for row in resolve_save_files(nested)] == [('main', 'profiles/slot.sav')]

real = base / 'real'; real.mkdir(); (real / 'Profile1.sav').write_bytes(b'x')
root_link = base / 'root-link'; root_link.symlink_to(real, target_is_directory=True)
unsafe_root = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(root_link), ('Profile*.sav',)),), provider=None,
    hot_backup=False, restore_policy='stoppedOnly', staged_restore=False,
)
try:
    resolve_save_files(unsafe_root)
except SaveResolutionError:
    pass
else:
    raise AssertionError('symlink save root was accepted')

link = saves / 'linked.sav'; link.symlink_to(saves / 'Profile1.sav')
unsafe_file = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(saves), ('linked.sav',)),), provider=None,
    hot_backup=False, restore_policy='stoppedOnly', staged_restore=False,
)
try:
    resolve_save_files(unsafe_file)
except SaveResolutionError:
    pass
else:
    raise AssertionError('symlink save file was accepted')

(saves / 'dynamic.bin').write_bytes(b'dynamic')
context = SaveProviderContext(base)

class Provider(DefaultSaveProvider):
    def resolve(self, roots, declared):
        assert set(roots) == {'main'}
        assert any(row.relative_path == 'Profile1.sav' for row in declared)
        return [('main', 'dynamic.bin'), ('main', 'Profile1.sav'), ('main', 'Profile1.sav')]

provider_spec = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(saves), ('Profile*.sav',)),),
    provider='games.example.save_provider:Provider', hot_backup=True,
    restore_policy='hotPreferred', staged_restore=True,
)

provider_rows = resolve_save_files(provider_spec, provider_loader=lambda target: Provider(context))
assert [(row.root_id, row.relative_path) for row in provider_rows] == [
    ('main', 'Profile1.sav'), ('main', 'dynamic.bin')
]

# Apply can omit a discovered sibling that goes away before Provider rows
# are validated. A Provider claiming an unobserved, missing file still fails.
class DisappearingProvider(DefaultSaveProvider):
    def resolve(self, roots, declared):
        sibling = next(row for row in declared if row.relative_path == 'Profile2.sav')
        sibling.source_path.unlink()
        return super().resolve(roots, declared)


owned = {('main', 'Profile1.sav')}
rows = resolve_save_files(
    provider_spec,
    provider_loader=lambda target: DisappearingProvider(context),
    owned_keys=owned,
)
assert [(row.root_id, row.relative_path) for row in rows] == [('main', 'Profile1.sav')]


class MissingProvider(DefaultSaveProvider):
    def resolve(self, roots, declared):
        return [('main', 'Profile99.sav')]


try:
    resolve_save_files(provider_spec, provider_loader=lambda target: MissingProvider(context), owned_keys=owned)
except SaveResolutionError:
    pass
else:
    raise AssertionError('Apply accepted a missing file that no glob had observed')


# Failure to inspect an observed sibling is not a disappearance. Exercise
# the regular-file metadata read separately from the earlier symlink check.
unreadable = saves / 'Profile2.sav'
unreadable.write_bytes(b'p2')
denial = PermissionError(errno.EACCES, 'save fixture permission denied')
original_is_symlink = Path.is_symlink
original_lstat = Path.lstat


def check_symlink(path):
    return path != unreadable and original_is_symlink(path)


def read_metadata(path):
    if path == unreadable:
        raise denial
    return original_lstat(path)


for scope in (None, owned):
    with patch.object(Path, 'is_symlink', check_symlink), patch.object(Path, 'lstat', read_metadata):
        try:
            resolve_save_files(spec, owned_keys=scope)
        except SaveResolutionError as error:
            assert error.code == 'save_unsafe' and error.presentation == 'host.save.error.unsafe'
            assert error.__cause__ is denial
        else:
            raise AssertionError('permission failure omitted an observed save member')


class EscapeProvider(DefaultSaveProvider):
    def resolve(self, roots, declared):
        return [('main', '../outside.sav')]

(base / 'outside.sav').write_bytes(b'outside')
try:
    resolve_save_files(provider_spec, provider_loader=lambda target: EscapeProvider(context))
except SaveResolutionError:
    pass
else:
    raise AssertionError('provider escaped declared root')

class FailingProvider(DefaultSaveProvider):
    def __init__(self, failure, deferred):
        super().__init__(context)
        self.failure = failure
        self.deferred = deferred

    def resolve(self, roots, declared):
        if self.deferred:
            return self.failed_rows()
        raise self.failure

    def failed_rows(self):
        yield from ()
        raise self.failure

for failure in (RuntimeError('provider read failed'), SaveResolutionError('typed provider failure')):
    for deferred in (False, True):
        provider = FailingProvider(failure, deferred)
        try:
            resolve_save_files(provider_spec, provider_loader=lambda _target: provider)
        except SaveResolutionError as error:
            assert error.code == 'save_unsafe' and error.presentation == 'host.save.error.unsafe'
            if isinstance(failure, SaveResolutionError):
                assert error is failure
            else:
                assert error.__cause__ is failure
        else:
            raise AssertionError('provider failure was not normalized')

print('core_save_resolution_ok')
