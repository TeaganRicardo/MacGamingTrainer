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
