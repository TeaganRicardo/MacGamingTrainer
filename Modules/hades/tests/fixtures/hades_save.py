"""Synthetic native-shaped Hades I saves; no captured user/game save data.

Independent literal-only LZ4 and luabins writer follows the exact supported
native writer layout documented in Modules/hades/evidence/save_editor.md.
"""
import ctypes
import struct
import sys
import zlib


class Entries:
    def __init__(self, entries, array=0):
        self.entries, self.array = list(entries), array


class RawNumber:
    def __init__(self, bits): self.raw = bytes.fromhex(bits)


def lua(value):
    if value is None: return b'-'
    if value is False: return b'0'
    if value is True: return b'1'
    if isinstance(value, RawNumber): return b'N' + value.raw
    if isinstance(value, (int, float)): return b'N' + struct.pack('<d', value)
    if isinstance(value, (str, bytes)):
        raw = value.encode('utf-8') if isinstance(value, str) else value
        return b'S' + struct.pack('<I', len(raw)) + raw
    if isinstance(value, dict): value = Entries(value.items())
    if isinstance(value, list): value = Entries(enumerate(value, 1), len(value))
    if isinstance(value, Entries):
        return b'T' + struct.pack('<Ii', value.array, len(value.entries) - value.array) + b''.join(
            lua(key) + lua(item) for key, item in value.entries)
    raise TypeError(type(value))


def literal_lz4(payload):
    count = len(payload)
    result = bytearray([min(count, 15) << 4])
    if count >= 15:
        extra = count - 15
        while extra >= 255:
            result.append(255)
            extra -= 255
        result.append(extra)
    return bytes(result) + payload


def sized(value):
    raw = value.encode('utf-8') if isinstance(value, str) else value
    return struct.pack('<I', len(raw)) + raw


def container(lua_bytes, *, version=16, location=b'RoomPreRun\xff', rooms=('RoomPreRun', 'A_Opening01'),
              compressed=None):
    compressed = literal_lz4(lua_bytes) if compressed is None else compressed
    body = (struct.pack('<IQ', version, 0x0102030405060708) + sized(location) +
            struct.pack('<IIIBBI', 2, 40, 3, 0, 1, 2) + sized('SwordWeapon') + sized(b'Trait\xfe') +
            sized(rooms[0]) + sized(rooms[1]) + sized(compressed))
    return b'SGB1' + struct.pack('<I', zlib.adler32(body) & 0xffffffff) + body


def root_state(amount=12, marker='fixed-source'):
    return {
        'GameState': {
            'Resources': {'MetaPoints': amount, 'GiftPoints': 2, 'LockKeys': 3},
            'LifetimeResourcesGained': {'MetaPoints': 100}, 'LifetimeResourcesSpent': {'MetaPoints': 88},
            'MetaUpgradesUnlocked': {'BackstabMetaUpgrade': False, 'FirstStrikeMetaUpgrade': False},
            'MetaUpgrades': {'BackstabMetaUpgrade': 1}, 'MetaUpgradeState': {},
            'MetaUpgradesSelected': ['BackstabMetaUpgrade'], 'MetaUpgradeStagesUnlocked': 0,
            'WeaponsUnlocked': {'SwordWeapon': True}, 'WeaponUnlocks': {}, 'LastWeaponUpgradeData': {},
            'LastInteractedWeaponUpgrade': {}, 'KeepsakeChambers': {'MaxHealthKeepsakeTrait': 4},
            'LastAwardTrait': 'MaxHealthKeepsakeTrait', 'LastAssistTrait': 'FuryAssistTrait',
            'Gift': {'NPC_Nyx_01': {'Value': 1, 'NewTraits': ['BackstabAlphaStrikeTrait']},
                     'NPC_Achilles_01': {'Value': 2, 'NewTraits': ['DirectionalArmorTrait']}},
            'NPCInteractions': {'NPC_Nyx_01': 2, 'NPC_Achilles_01': 3},
            'AssistUnlocks': {'FuryAssistTrait': 1}, 'ActiveMutators': {},
            'QuestStatus': {'FirstClear': 'Unlocked', 'MeetOlympians': 'Complete', 'SkellyTrueDeath_B': 'Unlocked'},
            'Cosmetics': {'Cosmetic_DrapesRed': True, 'Cosmetic_ThanatosChair': True},
            'CosmeticsAdded': {'Cosmetic_DrapesRed': True}, 'Flags': {'HardMode': True},
            'TimesCleared': 1, 'TimesClearedWeapon': {'SwordWeapon': 1},
            'WeaponRecordsClearTime': {'SwordWeapon': 120}, 'WeaponRecordsShrinePoints': {'SwordWeapon': 3},
            'ConsecutiveClears': 0, 'ConsecutiveClearsRecord': 1,
            'RoomCountCache': {'RoomOpening': 2}, 'EncountersOccurredCache': {}, 'EncountersCompletedCache': {},
            'RecordClearedShrineThreshold': {}, 'RecordLastClearedShrineReward': {},
            'ClearedWithMetaUpgrades': {}, 'TotalRequiredEnemyKills': 7,
            'CompletedRunsCache': 2, 'AccumulatedMetaPointsCache': 40, 'SpentShrinePointsCache': 3,
            'RunHistory': [{'Cleared': True, 'GameplayTime': 120, 'WeaponsCache': {'SwordWeapon': True}},
                           {'Cleared': False, 'GameplayTime': 80}],
            'UnknownFutureField': {'Marker': marker, 'Enabled': False},
        },
        'TextLinesRecord': {'NyxFirstMeeting': True, 'AchillesFirstMeeting': True},
        'CodexStatus': {'SelectedChapterName': 'ChthonicGods', 'SelectedEntryNames': {},
                        'ChthonicGods': {'NPC_Nyx_01': {'Amount': 3, 1: {'Unlocked': True}}}},
        'CurrentRun': {'Money': 30, 'NumRerolls': 1, 'GameplayTime': 80,
                       'TextLinesRecord': {'NyxFirstMeeting': True}, 'Hero': {'Name': 'Hero', 'Health': 50,
                       'MaxHealth': 50, 'Weapons': {'SwordWeapon': True}, 'Traits': []}},
    }


def roots(*nodes):
    return bytes([len(nodes)]) + b"".join(lua(node) for node in nodes)


def build_save(amount=12, marker='fixed-source', *, state=None, extra=()):
    state = root_state(amount, marker) if state is None else state
    return container(roots(state, *extra))


def check_edited_save(path, expected, *, header=None):
    """Check a synthetic SGB1 save without requiring the same compression choices."""
    data = path.read_bytes()
    if header is None:
        header = container(b"", compressed=b"")[8:-4]
    header_end = 8 + len(header)
    assert data[:4] == b"SGB1" and data[8:header_end] == header, path
    assert struct.unpack_from("<I", data, 4)[0] == zlib.adler32(data[8:]), path
    block = data[header_end + 4:]
    assert struct.unpack_from("<I", data, header_end)[0] == len(block), path
    # One extra byte distinguishes an exact match from truncated output.
    result = ctypes.create_string_buffer(len(expected) + 1)
    if sys.platform == "linux":
        decode = ctypes.CDLL("liblz4.so.1").LZ4_decompress_safe
        decode.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
        decode.restype = ctypes.c_int
        actual_count = decode(block, result, len(block), len(result))
    else:
        decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
        decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_int]
        decode.restype = ctypes.c_size_t
        actual_count = decode(result, len(result), block, len(block), None, 0x101)  # LZ4_RAW
    assert actual_count == len(expected) and result.raw[:actual_count] == expected, path
