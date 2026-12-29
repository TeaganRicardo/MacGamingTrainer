# Demonic Mahjong 0.2.75 / 26865333: profile progression declarations

Extracted on the owner's Mac from the installed game's exact IL2CPP v39 metadata (the build identity and file hashes are separately recorded in this directory). Names and method/field indices are metadata references, not code offsets. No game method was invoked during this scan. Runtime bindings must still match exact declaring class, static/instance kind, return/parameter types and owner. A type-definition by-value index is exact; a different attributed field/parameter index is not assumed to have the same concrete type solely because its number is nearby.

## Local currencies

`MaJiang.AccountGameDataHandle` (type 85):

| Method index | Declared signature / evidence |
| --- | --- |
| 449 | get_Instance() |
| 450 | get_gameData() |
| 458 | Void UpdateToken(TokenType _type, Int32 _delta, _needAcc [27946], _save [27946]) |
| 459 | Int32 GetToken(TokenType _type) |

`System.Int32` by-value index 35636, `Void` 46545, and `MaJiang.TokenStore.TokenType` 44924 are directly matched to type definitions. CurrencyData (412, fields 1805–1809) has the five counts recorded in the existing Version 9 slot; their field type index is 35642. The native binder checks the actual field type against System.Int32 at runtime. The TokenType enum's LowToken and PremiumToken are distinct literal fields 5442/5443 (Int32 default metadata data indices 2725/2726, encoded 06/08). Prefer native enum binding and the normal delta/update path; do not directly overwrite a naked offset or assume the paid/server TokenStore balances are gameplay currency. Confirm local account ownership, exact native flag semantics, once-only callback/save behavior, and observed before/after value.

## Characters

`MaJiang.AccountGameDataHandle` (85) has native character operations:

| Method index | Declared signature |
| --- | --- |
| 473 | Boolean CharacterLevelUp(CharacterID characterID, Int32 targetLevel) |
| 475 | GetPlayerCharcterSaveDatas() |
| 476 | Boolean AddCharacterSaverData(CharacterID characterId, writeSave [27946]) |
| 477 | Boolean TryAddCharacter(CharacterID characterId, writeSave [27946]) |
| 478 | Int32 UpdateCharacterDifficulty(CharacterID characterId, Int32 curDiffcultyNo, isMainCharacter [27946]) |
| 479 | CharacterSaveData GetCharacterSaveData(CharacterID characterId) |
| 480 | Boolean HasCharacter(CharacterID characterId) |

CharacterID (type 5543, by-value 28658) includes base and alternate forms, boss IDs and beginner IDs. The enum is not the eligible playable catalog. `GlobalDataCenter.GetCharacterPayload(CharacterID)` (1566) returns CharacterPayload (5548, by-value 28687); its `get_MergedCharacterPayloadList` (1644) is a catalog lead. CharacterPayload fields include characterID, baseCharacterID, starLevel, passiveSkill and activeSkill (23806–23812). Those fields do not prove that starLevel is the max progression level. CharacterSaveData (5551, fields 23826–23833) includes CharacterID, level, activeSkillLevel, passiveSkillLevel, relicPoolEnable, exclusiveRelicPoolEnable, highestDifficulty and skinID. Normal level-up, independent skill level and difficulty owner/eligibility must each be validated. The observed user slot's character arrays are empty, so do not seed entries from the enum or assume an unlock flag or single level cap.

## Talents

`MaJiang.Talent.TalentManager` (1119) exposes:

- get_CurTalentPayloadList() (6794), get_TalentLevelSum() -> Int32 (6795), get_RuntimeTalents() (6796).
- Boolean TalentLevel(TalentType _type, Int32 _level) (6831) and Int32 TalentLevel(TalentType _type) (6832); associated native parameter getters (6833/6834).
- OnProfileDataChanged (6792), OnCloudSaveSyncFinish (6800), CheckUnlockVfx (6810), SufficientToken (6820), ResetTalent (6830).
- TalentPayload (5399; fields 22384–22392) has id, displayName/displayNameTerm, description, lockedInFreeEdition and paramArray. This is a current-game catalog and eligibility lead. TalentSaveData (5398) has type, Level, tokenCost and needShowUnlock. A direct level edit must not accidentally leave accumulated cost/runtime effects inconsistent. The actual talent enum includes distinct InitSwapCount and TotalDrawCount, HuSlot, LingYongSlot and LingYongBackupSlot.

The Saver (4738) has three exact `SaveTalentData` overloads: (29288) returning TalentSaveData from (TalentType, Int32 level, Int32 price); (29289) Void from (TalentType, Boolean needShowUnlock); (29290) Void without arguments. Resolve the correct operation and native prerequisites, not overload by name/count alone. Do not conflate local profile changes with cloud-sync APIs.

## Collections, patterns and difficulty

Saver (4738) has GetCharacterCollectionDataList (29253), AddCharacterCollectionAndSave(CharacterSaveData) (29256), SaveHadXiaoChouList (29259), SaveHadOfferingList (29267); GetCharacterSaveDataList (29335), SaveCharacterList (29336), AddCharacterSkillAndSave(CharacterSaveData) (29337). The exact physical run-item save paths are separate. UnlockRelic (29313), UnlockLingYong (29318) and their current/committed lists need eligibility and collection-effect readback, not raw ID insertion. GetDifficultySaveDatas (29301) and SaveDifficultyData (29302) refer to persisted difficulty records, not direct proof of difficulty availability.

Crucially, the native Saver has `Void UnlockAllFan(FanZhongPayloadList fanZhongPayloadList)` (29479; exact type definition 5476 by-value 32072). StatisticsFanZhongExists/Number/Clear (29473–29475) are separate from selected-fan and achievement operations. This suggests a normal bulk encyclopedia path to investigate; `SaveFanAchievementData` (29520) is not an appropriate substitute. Verify the game-owned current catalog and ensure the operation does not alter hand legality or external achievements.

The observed save editor remains limited to two local balances until the native paths, exact owner, and UI/gameplay witnesses are proven. No additional live commands or unsupported profile controls are enabled by this evidence.

### ARM64 currency update semantics

The exact installed arm64 Mach-O has the MaJiang.dll CodeGenModule name at VM/file offset 0x5ebc53c; module record 0x64692b0 has 34997 method pointers at 0x67dee08. Method token 0x060001CB (index 458) identifies UpdateToken at 0x37574ec; GetToken starts 0x3757ba4. These image offsets were used only for static inspection, not runtime binding.

- UpdateToken selects LowToken enum value 3 and PremiumToken value 4, increments their respective Int32 currency fields, and invokes the game's dedicated low/premium balance callbacks. With positive delta, the `_needAcc` flag controls separate cumulative counters; passing false skips those counter writes for both currencies. These are normal balance changes, not an achievement or reward grant.
- The `_save` flag is checked after the currency callback. True enters the SaveFunc delegate and GameManager.SaveGameAsync (the direct call resolves to method 28882, image offset 0x3dc8d34). False returns without these explicit save operations. The live command uses false/false; the game retains its ordinary save lifecycle, and the trainer does not initiate cloud/account save calls or claim persistence from live memory readback. The stopped-only Save Editor remains the separate persistent-file editing route.
- AccountGameDataHandle.get_Instance (0x3753fd4) is lazy: the null path allocates and publishes a singleton. It must not be invoked by a pure observation. The already-existing typed static `_instance` is the admissible handle. Its get_gameData (0x375423c) follows GameManager's current Saver to current AccountGameData; the UpdateToken body independently resolves that same chain. Re-resolve the exact typed fields and owner immediately before and after native invocation; no direct naked offset writes.
- Installed metadata includes the literal label pairing `修为：{0} 精魄：{1}` and the ordered field names `LowTokenSprite, PremiumTokenSprite, xiuwei, jingpo`; the low-token unlock path includes the key LingYongUnlockByMerits/Warning. The published PC adapter maps lowTokenCount to Cultivation points and premiumTokenCount to Spirit essence. This supports the approved local Merit/Essence names; cash/pull/fragment remain unrelated.
