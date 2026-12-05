"""History browsing and individual edits scale with the physical saved records."""
MGT_TEST_OWNER = "hades2"

from contextlib import contextmanager
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))
from games.hades2 import save_advanced, save_history
from games.hades2.save_document import LuaTable
from games.hades2.save_workspace import Hades2SaveWorkspace


def table(entries):
    entries = list(entries.items()) if isinstance(entries, dict) else list(entries)
    return LuaTable(0, len(entries), entries)


class Visits(list):
    """Count physical entries consumed by lookups, iteration and projection."""
    def __init__(self, entries, counter):
        super().__init__(entries)
        self.counter = counter

    def __iter__(self):
        for entry in super().__iter__():
            self.counter[0] += 1
            yield entry


def count_entries(root):
    counter = [0]

    def wrap(value):
        if isinstance(value, LuaTable):
            for _, child in value.entries():
                wrap(child)
            value._entries = Visits(value.entries(), counter)

    wrap(root)
    return counter


@contextmanager
def measured(counter, counts, name):
    counter[0] = 0
    yield
    counts[name] = counter[0]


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

    def sample(self, runs, traits):
        workspace, root = self.workspace(runs, traits)
        counter = count_entries(root)
        counts = {}
        identity = 'history:run:' + str(runs) + ':GameplayTime'
        with measured(counter, counts, 'rows'):
            rows = save_history.rows(root, 'en', game_path=self.game)
            self.assertEqual(len(rows), runs * (traits + 6) + 1)
        with measured(counter, counts, 'query'):
            page = workspace.query(domain='entities', scope='records', language='en', limit=100)
            self.assertGreaterEqual(page['total'], runs)
        with measured(counter, counts, 'descriptor'):
            for _ in range(3):
                info = save_history.descriptor(root, identity, game_path=self.game)
                self.assertEqual(info['before'], 123.5)
        path = ['GameState', 'RunHistory', runs, 'GameplayTime']
        with measured(counter, counts, 'detail'):
            detail = workspace.investigate(save_advanced.entry_id(path, 1), language='en')
            self.assertEqual(detail['typedValue'], {'luaType': 'number', 'value': 123.5})
        with measured(counter, counts, 'stage'):
            for value in (17.25, 18.25, 19.25):
                result = workspace.stage(identity, 'set', value)
                self.assertEqual(result['actionCount'], 1)
        with measured(counter, counts, 'review'):
            for _ in range(3):
                result = workspace.review(language='en')
                self.assertEqual(result['actions'][0]['after'], 19.25)
        self.assertEqual(save_advanced.resolve_path(root, path), 123.5)
        return counts

    def test_history_work_is_linear_as_the_number_of_runs_and_lifetime_traits_grows(self):
        previous = None
        for runs in (32, 64, 128):
            counts = self.sample(runs, 16)
            print('history physical visits', runs, counts)
            if previous:
                for operation, visits in counts.items():
                    with self.subTest(runs=runs, operation=operation):
                        self.assertLessEqual(visits, previous[operation] * 2.2 + 100)
            previous = counts

    def test_history_work_is_linear_as_a_run_contains_more_traits(self):
        previous = None
        for traits in (32, 64, 128):
            counts = self.sample(2, traits)
            if previous:
                for operation, visits in counts.items():
                    with self.subTest(traits=traits, operation=operation):
                        self.assertLessEqual(visits, previous[operation] * 2.2 + 100)
            previous = counts

    def test_individual_descriptor_does_not_project_unrelated_trait_values(self):
        workspace, root = self.workspace(64, 16)
        history = root['GameState']['RunHistory']
        selected = history[64]
        counters = []
        for _, run in history.entries():
            counter = [0]
            run['TraitCache']._entries = Visits(run['TraitCache'].entries(), counter)
            counters.append(counter)
        result = save_history.descriptor(root, 'history:run:64:RunResult', game_path=self.game)
        self.assertEqual(result['before'], 777)
        self.assertIn('777', result['choices'])
        self.assertTrue(all(counter[0] == 0 for counter in counters))
        workspace.stage('history:run:64:RunResult', 'setEnum', '1')
        self.assertEqual(workspace.review()['actions'][0]['before'], 777)
        self.assertEqual(selected['RunResult'], 777)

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

    def test_exact_ids_and_typed_parent_ambiguity_remain_enforced(self):
        workspace, root = self.workspace(2, 2)
        for identity in ('history:run:01:RunResult', 'history:run:1.0:RunResult',
                         'history:run:0:RunResult', 'history:run:1:FutureStat',
                         'history:trait:Trait0:FutureStat', 'history:gathering:fishing:ExorcismFails'):
            self.assertIsNone(save_history.descriptor(root, identity, game_path=self.game), identity)
        history = root['GameState']['RunHistory']
        history._entries.append((1.0, history[1]))
        history.hash_size += 1
        rows = save_history.rows(root, 'en', game_path=self.game)
        run = [row for row in rows if row['entityId'] == 'history:run:1']
        self.assertTrue(run)
        self.assertTrue(all(row['reasonCode'] == 'ambiguousHistoryPath' for row in run))
        with self.assertRaises(ValueError):
            workspace.stage('history:run:1:RunResult', 'setEnum', '1')
        self.assertEqual(save_history.descriptor(root, 'history:run:2:RunResult')['before'], 777)

    def test_selected_rows_preserve_localized_names_and_literal_identity_separators(self):
        workspace, root = self.workspace(2, 2)
        state = root['GameState']
        identifier = '神祇:Trait:UseCount'
        state['RunHistory'][1]['TraitCache'][identifier] = 3
        state['LifetimeTraitStats'][identifier] = table({'UseCount': 5})
        state['FishCaught'][identifier] = 7
        for language, label in (('en', 'Historic Name'), ('zh-CN', '历史名')):
            (self.game / ('History.' + language + '.sjson')).write_text(
                'Id = "' + identifier + '" DisplayName = "' + label + '"', encoding='utf-8')
            selected = {
                'history:run:1:trait:' + identifier,
                'history:trait:' + identifier + ':UseCount',
                'history:collection:FishCaught:' + identifier,
            }
            for row in save_history.rows(root, language, game_path=self.game):
                if row['id'] in selected:
                    actual = save_history.entry_row(root, row['id'], language, game_path=self.game)
                    self.assertEqual(actual, row)
                    self.assertIn(label, row['name'] + row['entityName'])
                    self.assertEqual(save_history.descriptor(root, row['id'], game_path=self.game)['path'], row['path'])
            for identity in selected:
                review = workspace.stage(identity, 'set', 12, language=language)
                action = next(action for action in review['actions'] if action['id'] == identity)
                self.assertIn(label, action['name'] + action['entityName'])

    def test_non_numeric_and_duplicate_record_keys_keep_their_owner_unavailable(self):
        _, root = self.workspace(2, 2)
        state = root['GameState']
        history = state['RunHistory']
        history._entries.append((True, table({'RunResult': 1})))
        history.hash_size += 1
        row = save_history.entry_row(root, 'history:unavailable:RunHistory', game_path=self.game)
        self.assertFalse(row['editable'])
        self.assertEqual(row['reasonCode'], 'unsupportedHistoryOwner')
        self.assertIsNone(save_history.descriptor(root, 'history:run:1:RunResult', game_path=self.game))
        stats = state['LifetimeTraitStats']
        stats._entries.append(('Trait0', stats['Trait0']))
        stats.hash_size += 1
        with self.assertRaises(ValueError):
            save_history.descriptor(root, 'history:trait:Trait0:UseCount', game_path=self.game)
        self.assertEqual(save_history.descriptor(root, 'history:trait:Trait1:UseCount')['before'], 1)


if __name__ == '__main__':
    unittest.main()
