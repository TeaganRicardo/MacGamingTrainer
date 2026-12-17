"""Independent legacy Hades workspace model cases, sharing only fixture helpers."""

from pathlib import Path
import tempfile

from games.hades import save_values as values
from games.hades.save_document import HadesSaveDocument
from games.hades.save_owners import NATIVE_OWNERS
from games.hades.save_workspace import HadesSaveWorkspace, logical, physical
from generate_hades_save_catalog import extract_scenes
from hades_save import Entries, build_save, root_state
from hades_save_comparison import environment


def entry(workspace, keys):
    return values.identifier(physical(workspace.document, keys), workspace.baseline_generation)


def check_authority():
    """Captured controls cannot cross a verified Hades document baseline."""
    def rejects(action):
        try: action()
        except ValueError: return
        raise AssertionError('A stale control crossed its captured document baseline')


    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-authority-') as temporary:
        saves, service = environment(Path(temporary))
        native = root_state()
        native['GameState']['UnknownFutureField'] = {'A': 1, 'B': 2, 'C': 3}
        (saves / 'Profile1.sav').write_bytes(build_save(state=native))
        source = {'rootId': 'main', 'relativePath': 'Profile1.sav'}
        target = {'rootId': 'main', 'relativePath': 'Profile2.sav'}
        workspace = HadesSaveWorkspace.open(service, source=source, target=target)
        independent = HadesSaveWorkspace.open(service, source=source, target=target)
        original_source_hash = workspace.session.source_sha256
        old_generation = workspace.baseline_generation
        old_parent = entry(workspace, ('GameState', 'UnknownFutureField'))
        old_a = entry(workspace, ('GameState', 'UnknownFutureField', 'A'))
        old_b = entry(workspace, ('GameState', 'UnknownFutureField', 'B'))
        old_b_row = workspace.detail(old_b)['row']
        assert old_b_row['baselineGeneration'] == old_generation
        workspace.stage(old_a, 'unset', baseline_generation=old_generation)
        receipt = workspace.apply(baseline_generation=old_generation)
        new_generation = receipt['baselineGeneration']
        assert new_generation != old_generation and new_generation == workspace.summary()['baselineGeneration']
        assert workspace.query(domain='advanced')['baselineGeneration'] == new_generation
        assert workspace.review()['baselineGeneration'] == new_generation
        assert workspace.session.source_sha256 == original_source_hash
        installed = HadesSaveDocument.load(saves / 'Profile2.sav').lua_state['GameState']['UnknownFutureField']
        assert installed.entries() == (('B', 2), ('C', 3))

        # This is the queue order of the escaped UI bug: Apply removes A, then an
        # already rendered B control arrives with B's old occurrence index.
        rejects(lambda: workspace.stage(old_b_row['id'], 'set', values.typed(99),
                                        baseline_generation=old_b_row['baselineGeneration']))
        assert workspace.review()['count'] == 0
        rejects(lambda: workspace.stage(old_b, 'set', values.typed(99), baseline_generation=new_generation))
        rejects(lambda: workspace.detail(old_b))
        rejects(lambda: workspace.query(domain='advanced', parentId=old_parent))
        rejects(lambda: workspace.stage('resource:MetaPoints', 'set', values.typed(99), baseline_generation=old_generation))
        rejects(lambda: workspace.set_target(source, baseline_generation=old_generation))
        rejects(lambda: workspace.cancel(baseline_generation=old_generation))
        rejects(lambda: workspace.unstage(old_b, baseline_generation=old_generation))
        rejects(lambda: workspace.apply(baseline_generation=old_generation))
        rejects(lambda: workspace.stage('resource:MetaPoints', 'set', values.typed(99), baseline_generation=None))
        assert workspace.session.target == target

        # A replacement can reorder every child without closing the workspace.
        fresh_b = entry(workspace, ('GameState', 'UnknownFutureField', 'B'))
        replacement = {'luaType': 'table', 'arraySize': 0, 'hashSize': 1, 'entries': [
            {'key': values.typed('Replacement'), 'value': values.typed(17)}]}
        workspace.stage(entry(workspace, ('GameState', 'UnknownFutureField')), 'set', replacement,
                        baseline_generation=new_generation)
        second = workspace.apply(baseline_generation=new_generation)
        assert second['baselineGeneration'] not in (old_generation, new_generation)
        rejects(lambda: workspace.stage(fresh_b, 'set', values.typed(77), baseline_generation=new_generation))
        assert workspace.review()['count'] == 0
        installed = HadesSaveDocument.load(saves / 'Profile2.sav').lua_state['GameState']['UnknownFutureField']
        assert installed.entries() == (('Replacement', 17),)
        assert workspace.session.source_sha256 == original_source_hash

        # A different editor has a distinct baseline even over identical bytes.
        assert independent.baseline_generation not in (old_generation, new_generation, second['baselineGeneration'])
        rejects(lambda: independent.stage(old_b, 'set', values.typed(66), baseline_generation=old_generation))
        rejects(lambda: independent.stage(old_b, 'set', values.typed(66), baseline_generation=independent.baseline_generation))
        assert independent.review()['count'] == 0
        independent.stage(entry(independent, ('GameState', 'UnknownFutureField', 'B')), 'set', values.typed(22),
                          baseline_generation=independent.baseline_generation)
        assert independent.review()['count'] == 1 and workspace.review()['count'] == 0

    print('hades_save_editor_baseline_authority_and_stale_control_non_redirect_ok')


def check_conflicts():
    """Hades I basket conflicts include the opposite side of a parent entry."""
    def stage(workspace, path, operation, value=None):
        identifier = values.identifier(path, workspace.baseline_generation) if isinstance(path, tuple) else path
        return workspace.stage(identifier, operation, value, baseline_generation=workspace.baseline_generation)


    def rejects_overlap(workspace, action):
        before = workspace.review()
        try:
            action()
        except ValueError as error:
            assert 'overlap' in str(error)
        else:
            raise AssertionError('An ancestor key and its value descendant entered the same basket')
        assert workspace.review() == before


    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-conflicts-') as temporary:
        saves, service = environment(Path(temporary))
        source = {'rootId': 'main', 'relativePath': 'Profile1.sav'}
        target = {'rootId': 'main', 'relativePath': 'Profile2.sav'}
        original_source = (saves / 'Profile1.sav').read_bytes()
        original_target = (saves / 'Profile2.sav').read_bytes()

        for operation, replacement in (('unset', None), ('set', values.typed('RenamedOwner'))):
            for parent_first in (False, True):
                workspace = HadesSaveWorkspace.open(service, source=source, target=target)
                parent = physical(workspace.document, ('GameState', 'UnknownFutureField'))
                key = parent[:-1] + (parent[-1] - 1,)
                child = physical(workspace.document, ('GameState', 'UnknownFutureField', 'Marker'))
                parent_edit = lambda: stage(workspace, key, operation, replacement)
                child_edit = lambda: stage(workspace, child, 'set', values.typed('retained-child-edit'))
                first, second = (parent_edit, child_edit) if parent_first else (child_edit, parent_edit)
                first()
                rejects_overlap(workspace, second)
                assert workspace.review()['count'] == 1

        for owner in (('GameState',), ('GameState', 'Resources')):
            for parent_first in (False, True):
                workspace = HadesSaveWorkspace.open(service, source=source, target=target)
                parent = physical(workspace.document, owner)
                key = parent[:-1] + (parent[-1] - 1,)
                parent_edit = lambda: stage(workspace, key, 'unset')
                resource_edit = lambda: stage(workspace, 'resource:MetaPoints', 'set', values.typed(20))
                first, second = (parent_edit, resource_edit) if parent_first else (resource_edit, parent_edit)
                first()
                rejects_overlap(workspace, second)
                assert workspace.review()['count'] == 1

        assert (saves / 'Profile1.sav').read_bytes() == original_source
        assert (saves / 'Profile2.sav').read_bytes() == original_target

        # Neither edit replaces the containing entry: table-key and table-value
        # descendants retain independent physical ownership.
        native = root_state()
        native['GameState']['UnknownFutureField'] = Entries([
            (Entries([('KeyLeaf', 1)]), Entries([('ValueLeaf', 2)])),
            ('Sibling', 3),
        ])
        (saves / 'Profile1.sav').write_bytes(build_save(state=native))
        workspace = HadesSaveWorkspace.open(service, source=source, target=target)
        parent = physical(workspace.document, ('GameState', 'UnknownFutureField'))
        stage(workspace, parent + (0, 1), 'set', values.typed(11))
        stage(workspace, parent + (1, 1), 'set', values.typed(22))
        stage(workspace, parent + (3,), 'set', values.typed(33))
        assert workspace.review()['count'] == 3
        receipt = workspace.apply(baseline_generation=workspace.baseline_generation)
        assert receipt['applied'] and receipt['verified']
        installed = HadesSaveDocument.load(saves / 'Profile2.sav').lua_state['GameState']['UnknownFutureField']
        key, value = installed.entries()[0]
        assert key['KeyLeaf'] == 11 and value['ValueLeaf'] == 22 and installed['Sibling'] == 33


    with tempfile.TemporaryDirectory(prefix='mgt-hades-header-projection-') as temporary:
        base = Path(temporary)
        cache = 'CompletedRunsCache'
        header = 'h:completed_runs'

        def open_projection(name, native):
            saves, service = environment(base / name)
            (saves / 'Profile1.sav').write_bytes(build_save(state=native))
            return HadesSaveWorkspace.open(service, source=source, target=target), saves, service

        def installed_projection(workspace, saves):
            assert workspace.apply(baseline_generation=workspace.baseline_generation)['verified']
            return HadesSaveDocument.load(saves / 'Profile2.sav')

        for case, replacement, expected_values, expected_header in (
            ('non-effective', 77, [77, 2], 2),
            ('effective', 77, [1, 77], 77),
            ('remove-effective', None, [1], 1),
        ):
            native = root_state()
            native['GameState'] = Entries([(cache, 1), *native['GameState'].items()])
            workspace, saves, service = open_projection(case, native)
            state_path = physical(workspace.document, ('GameState',))
            owner = values.identifier(state_path, workspace.baseline_generation)
            rows = workspace.query(domain='advanced', parentId=owner, query=cache)['rows']
            first, last = (next(row['id'] for row in rows if row['valueType'] == 'number' and row['displayValue'] == digit)
                           for digit in ('1', '2'))
            path = first if case == 'non-effective' else last
            operation = 'unset' if replacement is None else 'set'
            typed = None if replacement is None else values.typed(replacement)
            review = stage(workspace, path, operation, typed)
            assert len(review['actions']) == 1 and review['actions'][0]['id'] == path
            effects = review['actions'][0]['effects']
            if case == 'non-effective':
                assert not effects
            else:
                assert [(item['id'], item['before'], item['after']) for item in effects] == [
                    (header, '2', str(expected_header))
                ]
            if case == 'effective':
                reverse = HadesSaveWorkspace.open(service, source=source, target=target)
                header_only = stage(reverse, header, 'set', values.typed(99))
                for current, other_path, other_value, pending in (
                    (workspace, header, values.typed(99), review),
                    (reverse, values.parse_id(path, workspace.baseline_generation), typed, header_only),
                ):
                    try:
                        stage(current, other_path, 'set', other_value)
                    except ValueError as error:
                        assert error.presentation == 'hades.saveEditor.error.headerConflict'
                    else:
                        raise AssertionError('a contradictory header and Lua projection entered the same basket')
                    assert current.review() == pending
                assert stage(workspace, header, 'set', typed)['count'] == 2
            doc = installed_projection(workspace, saves)
            assert [value for key, value in doc.lua_state['GameState'].entries() if key == cache] == expected_values
            assert doc.header.completed_runs == expected_header

        native = root_state()
        del native['GameState'][cache]
        native['GameState'] = {'DiscardEarlierSibling': 9, **native['GameState'], 'ImportedCounter': 55}
        workspace, saves, _ = open_projection('rename', native)
        state_path = physical(workspace.document, ('GameState',))
        imported = physical(workspace.document, ('GameState', 'ImportedCounter'))
        key_path = imported[:-1] + (imported[-1] - 1,)
        key_id = values.identifier(key_path, workspace.baseline_generation)
        stage(workspace, state_path + (1,), 'unset')
        review = stage(workspace, key_path, 'set', values.typed(cache))
        assert review['actions'][0]['effects'] == []
        assert review['actions'][1]['id'] == key_id
        assert [(item['id'], item['before'], item['after']) for item in review['actions'][1]['effects']] == [
            (header, '2', '55')
        ]
        doc = installed_projection(workspace, saves)
        assert doc.lua_state['GameState'][cache] == 55 and doc.header.completed_runs == 55
        assert 'ImportedCounter' not in doc.lua_state['GameState'] and 'DiscardEarlierSibling' not in doc.lua_state['GameState']

    print('hades_save_editor_parent_key_conflicts_and_independent_descendants_ok')


def check_owners():
    """Native saved-global shape, visible dialogue and physical entity ownership."""
    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-owners-') as temporary:
        saves, service = environment(Path(temporary))
        source = {'rootId': 'main', 'relativePath': 'Profile1.sav'}
        target = {'rootId': 'main', 'relativePath': 'Profile2.sav'}
        workspace = HadesSaveWorkspace.open(service, source=source, target=target)
        assert set(workspace.document.lua_state) == {'GameState', 'CurrentRun', 'TextLinesRecord', 'CodexStatus'}
        for roots in NATIVE_OWNERS.values():
            for path in roots: logical(workspace.document, path)
        state = workspace.document.lua_state['GameState']
        assert not any(name in state for name in ('TextLinesRecord', 'CodexStatus', 'TextLinesChoiceRecord',
            'QuestsCompleted', 'WorldUpgrades', 'WorldUpgradesAdded', 'NPCInteractionsCheckRecord', 'GameplayTime', 'TotalTime'))
        assert ('TextLinesRecord',) in NATIVE_OWNERS['narrative']
        assert ('CodexStatus',) in NATIVE_OWNERS['narrative']
        assert ('GameState', 'RoomCountCache') in NATIVE_OWNERS['statistics']
        assert ('CurrentRun', 'GameplayTime') in NATIVE_OWNERS['statistics']
        narrative = workspace.query(domain='narrative', language='en', limit=200)['rows']
        nyx_id = entry(workspace, ('TextLinesRecord', 'NyxFirstMeeting'))
        nyx = next(row for row in narrative if row['id'] == nyx_id)
        assert nyx['owner'] == 'Nyx' and nyx['typedValue'] == values.typed(True)
        assert nyx['content'][0]['speaker'] == 'Nyx'
        assert nyx['content'][0]['text'].startswith('Do not despair, child.')
        assert nyx['content'][1]['speaker'] == 'Zagreus'
        chinese = workspace.query(domain='narrative', language='zh-CN', query='Such setbacks are inevitable')['rows']
        assert {row['id'] for row in chinese} == {nyx_id}
        assert chinese[0]['content'][0]['speaker'] == '倪克斯'
        assert chinese[0]['content'][0]['text'].startswith('不要绝望，孩子')
        assert any(row['id'] == nyx_id for row in workspace.query(domain='narrative', language='en', query='不要绝望')['rows'])
        assert not workspace.query(domain='narrative', query='RequiredMaxCompletedRuns')['rows']
        # Identity discovery precedes localization, including structural aliases
        # omitted by the translated file and native chapter TitleText IDs.
        for name, english, chinese in (
                ('FirstClear', 'Is There No Escape?', '无处可逃了吗？'),
                ('MeetOlympians', 'Distant Relatives', '遥远的亲人们'),
                ('SkellyTrueDeath_B', 'Eternal Rest', '永恒的安息')):
            identity = entry(workspace, ('GameState', 'QuestStatus', name))
            for language, title in (('en', english), ('zh-CN', chinese)):
                row = next(row for row in workspace.query(domain='narrative', language=language, limit=200)['rows']
                           if row['id'] == identity)
                assert row['name'] == title and row['owner'] == title and row['ownerId'] == identity
                for query in (english, chinese):
                    found = workspace.query(domain='narrative', language=language, query=query)['rows']
                    assert {row['ownerId'] for row in found} == {identity}
        chair = entry(workspace, ('GameState', 'Cosmetics', 'Cosmetic_ThanatosChair'))
        assert next(row for row in narrative if row['id'] == chair)['name'] == 'Chair, Deathlike'
        assert next(row for row in workspace.query(domain='narrative', language='zh-CN', query='Chair, Deathlike')['rows']
                    if row['id'] == chair)['name'] == '死亡风格座椅'
        chapter_id = entry(workspace, ('CodexStatus', 'ChthonicGods'))
        assert next(row for row in narrative if row['id'] == chapter_id)['name'] == 'Chthonic Gods'
        assert next(row for row in workspace.query(domain='narrative', language='zh-CN', limit=200)['rows']
                    if row['id'] == chapter_id)['name'] == '冥府诸神'
        equipment = workspace.query(domain='equipment', limit=200)['rows']
        assert {entry(workspace, ('GameState', key)) for key in ('LastAwardTrait', 'LastAssistTrait')} <= {row['id'] for row in equipment}
        statistics = workspace.query(domain='statistics', limit=200)['rows']
        assert {entry(workspace, ('GameState', 'RoomCountCache')), entry(workspace, ('CurrentRun', 'GameplayTime'))} <= {row['id'] for row in statistics}
        for keys, value in ((('TextLinesRecord', 'NyxFirstMeeting'), False),
                            (('CodexStatus', 'ChthonicGods', 'NPC_Nyx_01', 'Amount'), 9),
                            (('GameState', 'Cosmetics', 'Cosmetic_DrapesRed'), False),
                            (('GameState', 'LastAwardTrait'), 'DirectionalArmorTrait'),
                            (('CurrentRun', 'GameplayTime'), 140)):
            workspace.stage(entry(workspace, keys), 'set', values.typed(value), baseline_generation=workspace.baseline_generation)
        workspace.apply(baseline_generation=workspace.baseline_generation)
        installed = HadesSaveDocument.load(saves / 'Profile2.sav')
        assert installed.lua_state['TextLinesRecord']['NyxFirstMeeting'] is False
        assert installed.lua_state['CodexStatus']['ChthonicGods']['NPC_Nyx_01']['Amount'] == 9
        assert installed.lua_state['GameState']['Cosmetics']['Cosmetic_DrapesRed'] is False
        assert installed.lua_state['GameState']['LastAwardTrait'] == 'DirectionalArmorTrait'
        assert installed.lua_state['CurrentRun']['GameplayTime'] == 140
        assert 'TextLinesRecord' not in installed.lua_state['GameState']

        # Table rows and their fields share one physical entity; a matching Nyx
        # never pulls Achilles into the same owner or search result.
        native = root_state()
        native['GameState']['QuestStatus']['DefaultQuestItem'] = 'Unlocked'
        native['GameState']['Cosmetics']['DefaultCosmeticItem'] = True
        native['GameState']['Cosmetics']['GiftRack'] = True
        native['GameState']['Cosmetics']['Cosmetic_UISkinBlood'] = True
        native['GameState']['Gift'] = Entries([
            ('NPC_Nyx_01', {'Value': 1, 'NewTraits': ['BackstabAlphaStrikeTrait']}),
            ('NPC_Nyx_01', {'Value': 4, 'NewTraits': ['BackstabAlphaStrikeTrait']}),
            ('NPC_Achilles_01', {'Value': 2, 'NewTraits': ['DirectionalArmorTrait']})])
        (saves / 'Profile1.sav').write_bytes(build_save(state=native))
        duplicate = HadesSaveWorkspace.open(service, source=source)
        for key in ('DefaultQuestItem', 'DefaultCosmeticItem', 'GiftRack'):
            assert not duplicate.query(domain='narrative', query=key)['rows']
            assert duplicate.query(domain='advanced', query=key)['rows']
        debug_skin = entry(duplicate, ('GameState', 'Cosmetics', 'Cosmetic_UISkinBlood'))
        assert debug_skin not in {row['id'] for row in duplicate.query(domain='narrative', limit=200)['rows']}
        assert duplicate.detail(debug_skin)['row']['editable']
        rows = duplicate.query(domain='relationships', query='倪克斯', language='en', limit=200)['rows']
        gift = physical(duplicate.document, ('GameState', 'Gift'))
        expected_owners = {values.identifier(gift + (index * 2 + 1,), duplicate.baseline_generation) for index in (0, 1)}
        gift_rows = [row for row in rows if row['ownerId'] in expected_owners]
        assert {row['ownerId'] for row in gift_rows} == expected_owners
        assert all(row['owner'] == 'Nyx' for row in rows)
        assert not any('Achilles' in row['owner'] for row in rows)
        for owner in expected_owners:
            entity = [row for row in gift_rows if row['ownerId'] == owner]
            assert any(row['id'] == owner and row['hasChildren'] for row in entity)
            assert any(row['name'] == 'Gift progress' for row in entity)
        page = duplicate.query(domain='relationships', query='Nyx', limit=1)
        owner = page['rows'][0]['ownerId']
        assert {row['id'] for row in page['rows']} == {row['id'] for row in rows if row['ownerId'] == owner}
        assert page['nextOffset'] == page['offset'] + page['limit']

        # The static extractor admits visible line/choice content, never hidden
        # prerequisite tables or callbacks, even if those contain a Text field.
        native_text = Path(temporary) / 'NPCData.lua'
        native_text.write_text('''UnitSetData.NPCs = { NPC_Nyx_01 = { InteractTextLineSets = {
            VisibleScene = { RequiredTextLines = { { Text = "invisible prerequisite" } },
                EndVoiceLines = { { Text = "invisible callback metadata" } },
                { Cue = "/VO/Nyx_1", Text = "Visible English", Speaker = "NPC_Nyx_01",
                  Choices = { { Text = "Visible choice", Speaker = "CharProtag" } } } }
        } } }''')
        text = {language: {'NPC_Nyx_01': {'DisplayName': 'Nyx' if language == 'en' else '倪克斯'},
                          'PlayerUnit': {'DisplayName': 'Zagreus' if language == 'en' else '扎格列欧斯'},
                          'Nyx_1': {'DisplayName': '可见中文'}} for language in ('en', 'zh-CN')}
        extracted = extract_scenes([native_text], text)['VisibleScene']['content']
        assert extracted['en'] == [{'speaker': 'Nyx', 'text': 'Visible English'}, {'speaker': 'Zagreus', 'text': 'Visible choice'}]
        assert extracted['zh-CN'][0] == {'speaker': '倪克斯', 'text': '可见中文'}
        assert 'invisible' not in str(extracted)

    print('hades_save_editor_native_owners_visible_dialogue_and_complete_entities_ok')


def check_purpose():
    """Ordinary native purpose boundaries retain complete typed Advanced editing."""
    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-purpose-') as temporary:
        saves, service = environment(Path(temporary))
        native = root_state()
        hero = native['CurrentRun']['Hero']
        hero['UnknownFutureField'] = {'Health': 7, 'Bytes': b'\xff\x00'}
        hero['Traits'] = [{'Name': 'AttackMissileTrait', 'Rarity': 'Rare',
                           'UnknownTraitField': {'RequiredTextLines': ['NyxFirstMeeting']}}]
        native['CurrentRun']['RoomHistory'] = [{'Name': 'RoomOpening', 'Encounter': {'Name': 'OpeningEmpty'}}]
        native['CurrentRun']['UnknownRunField'] = {'GameplayTime': 9}
        native['GameState']['Gift']['NPC_Nyx_01']['UnknownGiftField'] = {'Value': 4}
        native['GameState']['RunHistory'][0]['RoomHistory'] = [{'Name': 'RoomOpening'}]
        native['GameState']['RoomCountCache']['UnknownRoomField'] = 5
        # Arbitrary encoded keys also stay Advanced without disrupting ordinary browsing.
        hero['UnknownKeys'] = Entries([(True, 1), (Entries([('key', 2)]), 3)])
        (saves / 'Profile1.sav').write_bytes(build_save(state=native))
        source = {'rootId': 'main', 'relativePath': 'Profile1.sav'}
        target = {'rootId': 'main', 'relativePath': 'Profile2.sav'}
        workspace = HadesSaveWorkspace.open(service, source=source, target=target)
        original_hash = workspace.session.source_sha256
        original_bytes = (saves / 'Profile1.sav').read_bytes()
        unresolved = [
            ('CurrentRun', 'Hero', 'UnknownFutureField'),
            ('CurrentRun', 'Hero', 'UnknownFutureField', 'Health'),
            ('CurrentRun', 'Hero', 'Traits', 1, 'UnknownTraitField'),
            ('CurrentRun', 'RoomHistory'), ('CurrentRun', 'RoomHistory', 1, 'Name'),
            ('CurrentRun', 'UnknownRunField', 'GameplayTime'),
            ('GameState', 'Gift', 'NPC_Nyx_01', 'UnknownGiftField', 'Value'),
            ('GameState', 'RunHistory', 1, 'RoomHistory'),
            ('GameState', 'RoomCountCache', 'UnknownRoomField'),
        ]
        unresolved_ids = {entry(workspace, path) for path in unresolved}
        for domain in ('equipment', 'relationships', 'statistics', 'history'):
            for language in ('en', 'zh-CN'):
                rows = workspace.query(domain=domain, language=language, limit=200)['rows']
                assert not unresolved_ids.intersection(row['id'] for row in rows)
                assert not workspace.query(domain=domain, language=language, query='Unknown')['rows']
                assert not workspace.query(domain=domain, language=language, query='RoomHistory')['rows']
        hero_id = entry(workspace, ('CurrentRun', 'Hero'))
        browsed = workspace.query(domain='equipment', parentId=hero_id)['rows']
        health_id = entry(workspace, ('CurrentRun', 'Hero', 'Health'))
        assert next(row for row in browsed if row['id'] == health_id)['name'] == 'Life'
        assert not unresolved_ids.intersection(row['id'] for row in browsed)
        known_room = entry(workspace, ('GameState', 'RoomCountCache', 'RoomOpening'))
        assert known_room in {row['id'] for row in workspace.query(domain='statistics')['rows']}
        try:
            workspace.query(domain='history', parentId=entry(workspace, ('CurrentRun', 'RoomHistory')))
        except ValueError as error:
            assert 'Advanced' in str(error)
        else: raise AssertionError('An unresolved ordinary parent exposed its raw descendants')

        advanced = workspace.query(domain='advanced', query='UnknownFutureField', limit=200)['rows']
        unknown_id = entry(workspace, ('CurrentRun', 'Hero', 'UnknownFutureField', 'Health'))
        assert unknown_id in {row['id'] for row in advanced}
        unknown = workspace.detail(unknown_id)['row']
        assert unknown['editable'] and unknown['typedValue'] == values.typed(7)
        assert unknown['warning']
        room_history_id = entry(workspace, ('CurrentRun', 'RoomHistory'))
        room_fields = workspace.query(domain='advanced', parentId=room_history_id)['rows']
        assert any(row['hasChildren'] for row in room_fields)
        room_name_id = entry(workspace, ('CurrentRun', 'RoomHistory', 1, 'Name'))
        for identifier, value in ((unknown_id, 13), (room_name_id, 'RoomPreRun'), (health_id, 41)):
            workspace.stage(identifier, 'set', values.typed(value), baseline_generation=workspace.baseline_generation)
        review = workspace.review()
        assert {action['id'] for action in review['actions']} == {unknown_id, room_name_id, health_id}
        assert all(action['typedValue'] for action in review['actions'])
        receipt = workspace.apply(baseline_generation=workspace.baseline_generation)
        assert receipt['applied'] and receipt['verified']
        reread = HadesSaveDocument.load(saves / 'Profile2.sav').lua_state
        assert reread['CurrentRun']['Hero']['Health'] == 41
        assert reread['CurrentRun']['Hero']['UnknownFutureField']['Health'] == 13
        assert reread['CurrentRun']['Hero']['UnknownFutureField']['Bytes'].encode('utf-8', errors='surrogateescape') == b'\xff\x00'
        assert reread['CurrentRun']['RoomHistory'][1]['Name'] == 'RoomPreRun'
        assert reread['GameState']['RunHistory'][1]['RoomHistory'][1]['Name'] == 'RoomOpening'
        assert workspace.summary()['sourceSHA256'] == original_hash
        assert (saves / 'Profile1.sav').read_bytes() == original_bytes

    print('hades_save_editor_purpose_boundary_and_unrestricted_advanced_journey_ok')
