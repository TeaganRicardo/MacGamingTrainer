"""Loaded Hades resident content cannot silently reuse a stale game module."""
import hashlib
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'tests'))

from core.adapter import AdapterError
from games.hades.lldb_worker import HadesLLDBWorker
from hades_lua_fixture import PersistentGameLua


class ResidentContentIdentity(unittest.TestCase):
    def test_hades_same_content_retains_resident_and_changed_content_requires_restart(self):
        game = PersistentGameLua()
        game.attach(42, '/fixture/Hades')
        original = HadesLLDBWorker(game)
        original.dispatch('status', {})
        game.native('local resident=MacGamingTrainerHades; '
                    'GameState.fixtureResident=resident; '
                    'local status=resident.status; '
                    'resident.status=function() GameState.fixtureObserved=true; return status() end')
        restarted_backend = HadesLLDBWorker(game)
        restarted_backend.dispatch('status', {})
        self.assertEqual(game.value('MacGamingTrainerHades==GameState.fixtureResident'), 'true')
        changed_source = (ROOT / 'Modules/hades/backend/runtime.lua').read_text() + '\n-- updated local build\n'
        with patch('games.hades.lldb_worker.Path.read_text', return_value=changed_source):
            updated_backend = HadesLLDBWorker(game)
        game.native('GameState.fixtureObserved=nil')
        with self.assertRaises(AdapterError) as raised:
            updated_backend.dispatch('status', {})
        self.assertEqual(raised.exception.code, 'restart_required')
        self.assertEqual(game.value('GameState.fixtureObserved==nil'), 'true')
        self.assertEqual(game.value('MacGamingTrainerHades==GameState.fixtureResident'), 'true')
        game.lua_reset()
        updated_backend.dispatch('status', {})
        self.assertEqual(game.value('MacGamingTrainerHades.revision'),
                         hashlib.sha256(changed_source.encode('utf-8')).hexdigest())


if __name__ == '__main__':
    unittest.main()
