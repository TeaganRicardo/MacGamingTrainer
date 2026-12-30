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

CharacterID (type 5543, by-value 28658) includes base and alternate forms, boss IDs and beginner IDs. The enum is not the eligible playable catalog. `GlobalDataCenter.GetCharacterPayload(CharacterID)` (1566) returns CharacterPayload (5548, by-value 28687); its `get_MergedCharacterPayloadList` (1644) is a catalog lead. CharacterPayload fields include characterID, baseCharacterID, starLevel, passiveSkill and activeSkill (23806–23812). Those fields do not prove that starLevel is the max progression level. CharacterSaveData (5551, fields 23826–23833) includes CharacterID, level, activeSkillLevel, passiveSkillLevel, relicPoolEnable, exclusiveRelicPoolEnable, highestDifficulty and skinID. Normal level-up, independent skill level and difficulty owner/eligibility must each be validated. The observed user's top-level legacy character arrays are empty, but `AccountGameData.achievements.ownedRoleSet` contains 28 real existing characters. Do not seed unowned entries from the enum.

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

The stopped-only Save Editor exposes the two local balances and existing owned-role progression fields. No additional live progression or unsupported profile controls are enabled by these declarations.

### ARM64 currency update semantics

The exact installed arm64 Mach-O has the MaJiang.dll CodeGenModule name at VM/file offset 0x5ebc53c; module record 0x64692b0 has 34997 method pointers at 0x67dee08. Method token 0x060001CB (index 458) identifies UpdateToken at 0x37574ec; GetToken starts 0x3757ba4. These image offsets were used only for static inspection, not runtime binding.

- UpdateToken selects LowToken enum value 3 and PremiumToken value 4, increments their respective Int32 currency fields, and invokes the game's dedicated low/premium balance callbacks. With positive delta, the `_needAcc` flag controls separate cumulative counters; passing false skips those counter writes for both currencies. These are normal balance changes, not an achievement or reward grant.
- The `_save` flag is checked after the currency callback. True enters the SaveFunc delegate and GameManager.SaveGameAsync (the direct call resolves to method 28882, image offset 0x3dc8d34). False returns without these explicit save operations. The live command uses false/false; the game retains its ordinary save lifecycle, and the trainer does not initiate cloud/account save calls or claim persistence from live memory readback. The stopped-only Save Editor remains the separate persistent-file editing route.
- AccountGameDataHandle.get_Instance (0x3753fd4) is lazy: the null path allocates and publishes a singleton. It must not be invoked by a pure observation. The already-existing typed static `_instance` is the admissible handle. Its get_gameData (0x375423c) follows GameManager's current Saver to current AccountGameData; the UpdateToken body independently resolves that same chain. Re-resolve the exact typed fields and owner immediately before and after native invocation; no direct naked offset writes.
- Installed metadata includes the literal label pairing `修为：{0} 精魄：{1}` and the ordered field names `LowTokenSprite, PremiumTokenSprite, xiuwei, jingpo`; the low-token unlock path includes the key LingYongUnlockByMerits/Warning. The published PC adapter maps lowTokenCount to Cultivation points and premiumTokenCount to Spirit essence. This supports the approved local Merit/Essence names; cash/pull/fragment remain unrelated.


### ARM64 character progression semantics

On the exact installed image, CharacterLevelUp (index 473, 0x375a5e8) rejects same/lower target levels and updates the level at offset 0x14. It applies only the target milestone: 2 enables the general relic pool (0x20), 3 grants active skill level 2 (0x18), 4 grants passive skill level 2 (0x1c), 5 enables the exclusive relic pool (0x21), 6 grants active skill level 3, and 7 grants passive skill level 3. It calls the game's normal SaveGameAsync at 0x375a978. CharacterLevelDetailCtrl.RefreshUpgradeBtn (index 3044, 0x3e1e4cc) checks level >= 7 at 0x3e1e540 and premium token price 4; OnUpgradeItemClick (3045, 0x3e1e970) spends that price and requests current+1. The observed owned-role entries agree with all six milestone transitions. The stopped-only editor applies every crossed milestone (including reversal for a requested lower level), with explicit skill edits taking precedence in the same reviewed batch. It binds actual existing distinct numeric role IDs and preserves unrelated fields; it does not claim a runtime reload.

TryAddCharacter (477, 0x375b404) has additional eligibility branching and may append a free-mode unlock while returning false. Do not interpret its false as a definite no mutation or use the raw enum as a complete playable catalog. For the bulk encyclopedia operation, GlobalDataCenter.staticDataMgr (field 1248) leads to GlobalStaticDataManager.get_FanZhongPayloadList (1950), FanZhongPayloadList get_Count (34229)/get_Item (34230), and each payload ID/get_ID. These are evidence leads for the actual eligible catalog, not completed unlocks.


### Owned role display names

The installed `sharedassets0.assets` localization table contains `RoleAvatar/<numericID>_<CharacterID name>/Name` terms with seven native translations, including Simplified Chinese and English in the first two slots. Match the numeric ID and the exact CharacterID enum from this build (not stale DLC alias keys). The 44 known labels cover every one of the 28 owned entries in the sampled slot. ID 28 has no English label in this table and uses the transparent ID fallback. These display names do not establish playable eligibility, and the editor still binds only existing owned rows.


### ARM64 ordinary talent progression

The exact installed `sharedassets3.assets` contains two serialized TalentPayload groups: limited edition at 0x14f28a00 through 0x14f2b0b0 and full edition at 0x14f2b250 through 0x14f31460. The latter has 24 talent payloads. Read the length-prefixed object name, native id/index, display name/term and description, Unity object pointers and free-edition lock flag, then the exact serialized paramArray. Each ordinary entry has its real price schedule followed by the terminal zero-price parameter; the level is indexed into this array (at level 0, first paid step). The 19 ordinary records were all represented in the sampled saved TalentList and their saved tokenCost matched the sum of their prior level prices. The installed full-edition owner includes levels exceeding the limited edition cap. ID 311 (LingYongBackupSlot) has the localization term Talent/310/Name; it is not a saved ID 310.

Saver.SaveTalentData(type,level,price), method 29288 at 0x3de1638, updates an existing TalentSaveData.Level with the new level and adds the supplied price to tokenCost at 0x3de17bc–0x3de17c8; it does not rewrite needShowUnlock. TalentManager.OnClickUpgrade (6819, 0x37e907c) passes the new level and game-calculated price at 0x37e92f0, then updates local merit (enum 3) at 0x37e9324. Offline edits instead set the explicit selected ordinary level and corresponding cumulative cost in the save, preserving the independent animation flag and balance; the reviewed cost effect is included. The special figurine-ban IDs 400–403 and repeatable exchange 500 are not ordinary level edits and are excluded from this path. No game save or gameplay change was made.

### Native pattern encyclopedia

The pinned `Saver.UnlockAllFan(FanZhongPayloadList)` body (0x3de5994) walks the supplied catalog, reads each payload ID at 0x3de5ae8 and calls `PlayFanNewFoundAdd` (0x3de5860). The latter reads Saver's `_playFanNewFound` list (metadata field 19719, runtime offset 0x3a8) and contains/adds only the supplied Int32 ID. It does not modify `StatisticsFanToCount`, `SelectedFans`, achievements, hand legality, or invoke explicit save. A single pattern uses that same Add function and a complete catalog operation uses UnlockAllFan. The game retains its own ordinary save lifecycle.

`GlobalStaticDataManager.get_FanZhongPayloadList` (1950 / 0x3b66074) is a field getter; `FanZhongPayloadList.get_Count` (34229 / 0x3ebd05c) and `get_Item` (34230 / 0x3ebd078) read the exact existing managed list, `FanZhongPayload.get_ID` (34221 / 0x3ebcdb4) reads the Int32 ID. Native resolution uses exact signatures and current initialized GDC's staticDataMgr; absent GDC/catalog leaves this domain unavailable without affecting other controls. The readback uses the actual Saver list Contains, only IDs from the exact current catalog, and the same weak profile owner. A changed catalog or profile before invocation refuses without starting; a partial or wrong owner/counterexample after native execution is not a completed receipt. The requested catalog is passed in full rather than assuming a static enum, allowing correct installed DLC availability.

The installed string table has FanXing/<ID>_<name>/Name terms, 124 uniquely mapped IDs with real Chinese/English names. ID 125 is ambiguous across DLC terms; poker-style terms 126–137 lack English, so those use an explicit numeric ID rather than an invented name. Static names never authorize an edit; the runtime catalog does. This implementation is source/portable verified only until the current installed profile+GDC returns its actual catalog and a game-side mutation/reload is witnessed.

### Live owned character levels

`AccountGameDataHandle.GetPlayerCharcterSaveDatas` (475 / 0x375ab88) reads and materializes the account's existing owned role collection, filtering the handle's characterBanIDs when present. The exact closed List<CharacterSaveData> return type is verified via its typed array element before binding Count and Item methods. This is a current game/UI-owned list read, not enum reconstruction. `GetCharacterSaveData` (479 / 0x375bb94) reads the same current profile by CharacterID. For a live raise, the native binder applies one normal CharacterLevelUp operation per crossed level, revalidating the same profile and exact character plus expected level/skill/pool fields each time. The game's ordinary SaveGameAsync remains its own behavior. Whole-roster max uses the exact sorted currently owned IDs and raises them all to 7; if any individual result is not confirmable the whole operation is unconfirmed, never retried. A preexisting max-level character's independent skill edits remain as they are. Lower levels and independent skill fields remain available through the stopped Save Editor, not misrepresented as live native level-up effects.

The two actual UI paths (CharacterSelectorCtrl.Init 131; CharacterLevelChooseCtrl.Init 2982) both consume GameMapUtil.GetSortedCharacterList (26380). That method reads GDC.get_MergedCharacterPayloadList; the getter calls EnsureDlcMergedCaches, which on a dirty cache rebuilds enabled-DLC catalogs and invokes AccountGameDataHandle.UpdataGameData. It is not a pure observation. Native unlock must use established cache or explicit game action only; the raw CharacterID enum and legacy top-level CharacterData are not eligible character catalogs.

### Eligible character unlock

Both native character UI Init methods (131 and 2982) consume GameMapUtil.GetSortedCharacterList (26380 / 0x3d4e4b4). It selects non-job-change payloads (predicate 26420 / 0x3d5506c), gets current owned data, chooses one payload per character, and iterates the actual PlayerCharacterOrder (GlobalStaticDataManager getter 1946 / 0x3b66054; PlayerCharacterOrder 114, get_Count 721, get_Item 722). The live catalog reads established GDC _cachedMergedCharacterPayloadList (field 1266) only while _dlcMergedDirty (1264) is false; EnsureDlcMergedCaches (0x3a31200) would otherwise rebuild enabled DLC lists via DlcManager.GetMergedCharacterSkillList and call account UpdataGameData, so it is never invoked during observation. Intersect this native merged list with the game's player order, filter variant payloads with a nonzero baseCharacterID, and exclude handle characterBanIDs. The native CharacterFormUtil confirms a nonzero base ID is a job-change form. No unlicensed/disabled DLC, raw enum or purchase path is seeded.

The current full-edition AccountManager _instance must already exist and its pure get_IsDemoMode (34847 / 0x3ed845c) must return false. TryAddCharacter (477 / 0x375b404) rejects job-change forms and in full edition branches to AddCharacterSaverData (476 / 0x375ae6c). That native operation constructs a normal local CharacterSaveData and updates the same AccountGameData.achievements.ownedRoleSet; its optional writeSave flag controls explicit SaveGameAsync. The trainer requests false and uses ordinary game save lifecycle, not UI reward/achievement or paid-token callbacks. A false return after invocation is not a definite no-start. Each successful addition receives actual owned-role readback; the final exact eligible catalog/owner and requested ownership set must still match before a receipt is confirmed. Existing owned roles are unchanged.

### Local item encyclopedia discovery

The actual Illustration UI paths distinguish Unlocked (eligibility) from Discovered (collection record). LingYongPanelCtr.get__AllXiaoChouPaiPayloadList (10309 / 0x38e516c) uses GDC.get_MergedXiaoChouPaiList; RelicPanelCtr Awake/OnEnable calls get_MergedRelicDisplayList and get_MergedRelicDisplayMysteriousList; OfferingPanelCtr.get_TotalOfferingDisplayList (10342) returns get_MergedOfferingDisplayList. The binder reads the established clean enabled-DLC caches, not the potentially mutating getters. Figuring item IDs come from real XiaoChouPaiPayload.id (select lowest existing skill-level variant for name), relic IDs from RelicDisplay.displayId, tribute IDs from the real OfferingDisplay.get_DefaultPayload (17700; read-only first payload) and OfferingPayload.displayId. BaoLingPayload includes the exact nested BaoLingType enum (BaoPai=0, PaiLingAsLing=1, PaiLingAsNian=2), all with a single BaoLing ID. Its two discovery categories remain separate. The native displayNameTerm is read from the existing I2 LocalizedString field; 37 exact BaoLing/Individual/<ID>/Name bilingual labels supplement the existing inventory NameTerms, never authorize an ID without current catalog membership.

Saver.TryAddHadXiaoChou (29258 / 0x3de07a0), TryAddHadRelic single-ID overload (29262 / 0x3de0924), TryAddHadOffering (29266 / 0x3de0d44), AddHadBaoPai (29347 / 0x3de2f28) and AddHadPaiLing (29350 / 0x3de32e0) perform only the respective current Saver list Contains/Add; their storage fields are _hadXiaoChouList (19639), _hadRelicList (19640), _hadOfferingList (19641), _discoveredBaoIds (19668), and _discoveredLingIds (19669). No direct inventory, purchase/eligibility, external achievement, or explicit SaveGameAsync mutation occurs in these bodies. The ordinary game save lifecycle remains separate. The single action binds its exact category and full current ID catalog; bulk must bind and confirm all four exact current catalogs. An unavailable category leaves other domains usable but cannot claim a complete batch. Source/portable verification does not establish an actual native game write or displayed gallery reload.

### Actual acquisition eligibility (distinct from discovery)

The installed game has normal local debug operations OutsideTestTools.UnlockAllLingYong (1201), UnlockAllRelic (1203). Their native callbacks call Saver.UnlockLingYong (29318 / 0x3de2510) and UnlockRelic (29313 / 0x3de1fd8), separately from marking discovered. The trainer uses those precise underlying methods and the same current eligible NeedUnlocked subset: GlobalStaticDataManager.get_XiaoChouPaiNeedUnLockedList (1929; type 133 with Count/Item), get_RelicNeedUnLockedList (1934; type 128 with Count/Item), intersected with actual clean enabled-DLC catalogs described above. No Force debug path, general purchase or raw enum seeding. Each native method unions a transient exact typed List<enum> with the corresponding current eligibility list and its existing new-unlock staging list. Spirit ownership is read from Saver._unlockedLingYongList; relic eligibility is read from _unlockedRelicList using the actual enum ToString representation (all 16 observed saved strings matched the installed native RelicId literals; no values retained). Exact same-profile catalog membership and target eligibility are required for each retained receipt; discovery remains independently observed and unchanged by this request.

The current generic spirit/relic gallery card has one native choice and two distinct actions (Discover / Unlock Availability). The acquisition action only takes IDs in the current NeedUnlocked subset. Bulk acquisition covers the two actual native eligibility systems, distinct from four-category discovery. The game owns ordinary persistence; the trainer does not invoke purchases, online IDs, external achievements, or direct file writes for these live actions.

### Live ordinary talent progression

The exact current TalentManager runtime list is the live source of ordinary talent subjects. Each row binds its typed runtime payload and matching native Saver TalentSaveData, and reads the game's actual `TalentLevelParam[]`, validating its floating-point price as a nonnegative Int32 integer; `get_TotalLevel` is the array count minus one. The current saved level and cumulative price must agree with the payload's actual prefix sum. The 19 ordinary level-based TalentTypes are distinct from four figurine-ban and one exchange mechanic. The UI does not manufacture an eligible row from those unrelated types or from a static raw enum.

The actual debug max-talent flow uses native `Saver.SaveTalentData(TalentType, Int32 level, Int32 price)` and `TalentManager.Init` to rebuild the game-owned runtime state. `TalentManager.TalentLevel(type, target)` is a predicate (current level >= target), not a setter. The trainer binds the exact current profile token and complete ordinary talent ID roster, invokes the normal Saver level/price mutation with the difference in cumulative prices, then calls the game's actual Init and revalidates the same profile and runtime manager. Receipt proof requires both the runtime and actual saved row to match the selected level and cumulative cost. Unlock means reach at least one without lowering an already-unlocked row. The game's own save lifecycle remains responsible for persistence; source/portable fixture evidence is not a live-game mutation witness.

A portable high-catalog envelope witness measured 66,900 UTF-8 JSON bytes with all known installed item IDs represented by the longest available actual localization term, full discovery, both eligibility lists and the complete tile-collection labels. The native collection status budget of 98,304 bytes therefore covers this witness without truncating catalog membership.

### Difficulty availability (not character completion)

The exact PreWarDifficultyCtrl.get_MaxEnableDifficultyNo (4964 / 0x3799838) reads Saver._isGameGuide at native offset 0x145 (also confirmed by Saver.get_IsGameGuide, 29201 / 0x3ddfc70) and returns zero during that native tutorial. Normal selection uses the established DifficultyManager.difficultyPayloadList.Count minus one as the cap and current AccountGameDataHandle.GetCurUpdateDifficultyInfo (467 / 0x375a504). The selected usable maximum equals min(the actual catalog count minus one, _difficultyInfo.highestDifficulty + 1). Each actual DifficultyPayload.get_ID is verified to match its list position before publishing this catalog.

The exact AccountGameDataHandle.UpdateDifficultyInfo (465 / 0x3759dbc) checks for a strict increase, writes highestDifficulty and highestDifficulty_Character (0x3759fd0, 0x375a084), then calls the game's ordinary SaveGameAsync (0x375a0b4), and returns the increase condition. The trainer raises the global threshold only to the selected difficulty minus one, passing the same existing historic character ID and confirming it was preserved. No per-character difficulty-completion records, run state, tutorial flags or external achievements are changed. The native current profile owner, info object, catalog and actual newly enabled maximum are required for success; this is a normal distinct availability operation, not a run completion.

### Independently stored character skill levels

The actual owned CharacterSaveData is consumed by CharacterLevelDetailCtrl.RefreshDetailPanel (3040). RefreshDetailShow (3042) directly reads its independent Int32 activeSkillLevel and passiveSkillLevel at 0x3e1cce8 and uses each to index the corresponding native skill payload array. CharacterLevelUp likewise writes those fields at level 3/4/6/7. The independent edit changes the one genuine typed level field on the exact selected owned-role object and verifies all other displayed progress fields and roster; it does not rebuild already instantiated active-battle skills. The normal save lifecycle remains authoritative for persistence.

Bulk Max Character Levels requires the full current owned roster at character level 7 and both skill levels 3. Existing level-seven roles whose skills were independently lowered use the same exact typed owner edit; ordinary single-level raises retain native milestone semantics, while a partial bulk maximum cannot confirm.
