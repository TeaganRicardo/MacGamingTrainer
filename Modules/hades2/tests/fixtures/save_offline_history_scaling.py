"""Legacy history review observes in-place changes to the same Lua document."""

from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest

from games.hades2 import save_history
from games.hades2.save_document import LuaTable
from games.hades2.save_workspace import Hades2SaveWorkspace


def table(entries):
    entries = list(entries.items()) if isinstance(entries, dict) else list(entries)
    return LuaTable(0, len(entries), entries)


class HistoryScalingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mgt-history-scaling-')
        self.addCleanup(self.temp.cleanup)
        self.game = Path(self.temp.name)

    def workspace(self, runs, traits):
        history = table((index, table({
            'RunResult': 777 if index == runs else 2,
            'GameplayTime': 123.5,
            'ShrinePointsCache': 4,
            'TraitCache': table(('Trait' + str(trait), trait) for trait in range(traits)),
        })) for index in range(1, runs + 1))
        lifetime = table(('Trait' + str(index), table({'UseCount': index, 'ClearCount': 1}))
                         for index in range(runs))
        root = table({'GameState': table({'RunHistory': history, 'LifetimeTraitStats': lifetime,
                      'FishCaught': table(('Fish' + str(index), 1) for index in range(runs)),
                      'Resources': table({}), 'Flags': table({})}), 'CurrentRun': table({})})
        session = SimpleNamespace(document=SimpleNamespace(lua_state=root), relative_path='Profile1.sav')
        return Hades2SaveWorkspace(session, 'Profile1', game_path=self.game), root

    def test_lookup_observes_replaced_values_and_new_duplicates_between_requests(self):
        workspace, root = self.workspace(2, 2)
        run = root['GameState']['RunHistory'][1]
        identity = 'history:run:1:GameplayTime'
        self.assertEqual(save_history.descriptor(root, identity)['before'], 123.5)
        run['GameplayTime'] = 44
        self.assertEqual(save_history.descriptor(root, identity)['before'], 44)
        workspace.stage(identity, 'set', 12)
        run._entries.append(('GameplayTime', 55))
        run.hash_size += 1
        with self.assertRaises(ValueError):
            save_history.descriptor(root, identity)
        with self.assertRaises(ValueError):
            workspace.review()
        row = next(row for row in save_history.rows(root, 'en') if row['id'] == identity)
        self.assertFalse(row['editable'])
        self.assertEqual(row['reasonCode'], 'ambiguousHistoryPath')
