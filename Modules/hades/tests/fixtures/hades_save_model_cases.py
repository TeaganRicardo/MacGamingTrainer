"""Independent legacy Hades workspace model cases, sharing only fixture helpers."""

from pathlib import Path
import tempfile

from games.hades import save_values as values
from games.hades.save_document import HadesSaveDocument
from games.hades.save_owners import NATIVE_OWNERS
from games.hades.save_workspace import HadesSaveWorkspace, logical, physical
from generate_hades_save_catalog import extract_scenes
from hades_save import build_save
from hades_save_readonly_scope import purpose_state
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
        native = purpose_state()
        (saves / 'Profile1.sav').write_bytes(build_save(state=native))
        source = {'rootId': 'main', 'relativePath': 'Profile1.sav'}
        target = {'rootId': 'main', 'relativePath': 'Profile2.sav'}
        workspace = HadesSaveWorkspace.open(service, source=source, target=target)
        original_hash = workspace.session.source_sha256
        original_bytes = (saves / 'Profile1.sav').read_bytes()
        # The Swift replay verifies page membership and rejects the ordinary
        # query. The legacy adapter's distinct Advanced guidance is kept here.
        try:
            workspace.query(domain='history', parentId=entry(workspace, ('CurrentRun', 'RoomHistory')))
        except ValueError as error:
            assert 'Advanced' in str(error)
        else: raise AssertionError('An unresolved ordinary parent exposed its raw descendants')

        unknown_id = entry(workspace, ('CurrentRun', 'Hero', 'UnknownFutureField', 'Health'))
        room_name_id = entry(workspace, ('CurrentRun', 'RoomHistory', 1, 'Name'))
        health_id = entry(workspace, ('CurrentRun', 'Hero', 'Health'))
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
