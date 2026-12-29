# Inventory and shop native declaration evidence

Read-only extraction from the installed Steam 0.2.75 build 26865333, metadata version 39, SHA-256 `f9e78ac36896f9c8e1fe8e0a3c8f057296c2a014d98c1bc45cef1ac555958c80`.

The metadata header has 31 offset/size/count triplets. Type definition table (19) has 22,095 entries of 82 bytes; method table (5) has 152,067 entries of 32 bytes; parameter table (10) and field table (11) have 12-byte entries. A targeted decode cross-checks each method's declaring index (UInt16 at byte 4) with the containing type, name via string table 2, return type at byte 6, parameter start at byte 14, generic index at byte 18, flags at byte 24 and parameter count at byte 30. Field and method starts for each type are at byte 26 and 30; corresponding counts at 62 and 58. Type name matches include namespace and exact declaration. The numerical positions below are metadata indices, **not** function addresses, field offsets, or ABI proof for a live object.

## Global game data and capacity reads

`MaJiang.GlobalDataCenter` (type 314) provides a static singleton accessor and explicit distinct native counts:

| Index | Exact declaration |
| --- | --- |
| 1473 | static GlobalDataCenter get_Instance() |
| 1498 | Object GetData(GlobalDataType dataType) |
| 1499 | Generic GetData(GlobalDataType dataType), distinct overload |
| 1500 | void SetData(GlobalDataType dataType, Object data, IRecord record) |
| 1501 | void ModifyData(GlobalDataType dataType, Object data, IRecord record) |
| 1505 | void ModifyCoins(Single data, IRecord record, _needComet, isOutGame) |
| 1508 | Single GetRealChangeCoins(Single data, isOutGame) |
| 1509 | Int32 GetCurLingYongCount() |
| 1510 | Int32 GetCurLingYongRepositoryCount() |
| 1518 | Int32 GetCurRelicCount() |
| 1519 | Int32 GetCurOfferingsCount() |
| 1520 | Int32 GetLimitedLingYongSlotNum() |
| 1521 | Int32 GetLimitedLingYongRepositorySlotNum() |
| 1522 | Int32 GetLimitedOfferingSlotNum() |
| 1532 | get_AvailableRelicTotalList() |
| 1536 | get_AvailableXiaoChouTotalList() |
| 1543 | GetNormalOfferingPool() |
| 1544 | XiaoChouPaiPayload GetXiaoChouPaiPayload(XiaoChou _id) |
| 1570 | Boolean AddToXiaoChouRepository(itemInfos) |
| 1572 | Boolean TryAddXiaoChou(getXiaoChouPaiPayloads, callback) |
| 1573 | void RemoveXiaoChou(removeXiaoChouPaiPayloads) |
| 1575 | void RemoveXiaoChouFormBag(removeXiaoChouPaiPayloads) |
| 1578 | void RemoveXiaoChouFromRepository(removeXiaoChouPaiPayloads) |
| 1585 | void AddRelicSaveData(relicIds) |
| 1589 | void RemoveRelicSaveData(relicIds) |
| 1590 | RelicSaveData RemoveRelicByIndex(Int32 _index) |
| 1593 | RelicDisplay TryGetRelicDisplay(RelicId relicId) |
| 1595 | OfferingDisplay GetOffering(Offering offeringId) |
| 1596 | OfferingPayload GetOffering(Offering offeringId, Int32 level) |
| 1597 | void AddOffering(addItems) |
| 1598 | Boolean TryAddOffering(iteminfos, callback) |
| 1599–1600 | void RemoveOffering(removeItems) / void RemoveOffering(removeOfferings), distinct overloads |

Omitted parameter/return types above deliberately remain unknown, not assumed. `GlobalDataType` (type 259) contains `Coins`, `SpendCoinsMulti`, `ShopPriceMulti`, `LingYongSlotNum`, `LingYongRepositorySlotNum`, `OfferingSlotNum`, `ShopRefreshPrice`, `ShopRefreshIncrementalPrice`, `ShopBuyCount`, `TokenShopBuyCount`, and `TokenShopBought`. Separate capacity and current-count APIs substantiate each of the three distinct capacity candidates. The exact enum value mapping, setter semantics (including UI refresh), permitted bounds, and current loaded game/run owner still need proof.

## Run item paths

- `MaJiang.PlayMaJiang.Player.PlayerXiaoChouPai.PlayerXiaoChouPaiContainer` (3280) has `get_Count() -> Int32` (20278), `get_Item(Int32 index) -> XiaoChouPaiDisplay` (20279), `get_SlotCount()` and `set_SlotCount(Int32 value)` (20280–20281), `CreateNewInRound(XiaoChouPaiPayload) -> UniTask` (20286), and `Remove(XiaoChouPaiDisplay) -> Boolean` (20287). That local container is not the repository or the authoritative persistent bag.
- `MaJiang.PlayMaJiang.Player.OfferingContainer` (2325): `CreateOffering(OfferingDisplay offeringDisplay, Int32 level, Int32 offeringIndex, _needEffect) -> OfferingDisplay` (13314), `SellOffering(OfferingDisplay, Int32 level, Boolean isAuto) -> void` (13323), public `UseOffering(OfferingDisplay) -> void` (13334), private `UseOffering(OfferingDisplay, Boolean isSkill)` (13340), private `CompleteUseOffering(OfferingDisplay, Boolean isSkill)` (13341), `Remove(OfferingDisplay) -> Int32` (13344), and `SaveOffering()`. The consumption branch must be identified inside the completion path, not blanket suppression of Remove (which may also be used by sale).
- `MaJiang.PlayMaJiang.Player.PlayerRelicContainer` (2419) declares `CreateRelic(RelicDisplay relicDisplay, RelicSaveData data) -> RelicDisplay` (14032), `get_Count`, `get_Item`, `SaveRelicData`. Removing/adding only persistent data without presentation/runtime callbacks is not a verified equivalent to live inventory operations.
- `RelicSaveData` (5448) fields: DisplayId, RoundCount, PassNodeCount, activationCount. `OfferingSaveData` (5469) fields: OfferingID, Level. `XiaoChouSaveData` (5576) fields: id, roundCount, permanentAddFan, permanentAddBaseScore, accPermanentMultiIndependent, addUpTimes, addUpTimes2/3/4, mark. Figurine growth/charge/level may represent different per-item values rather than a universal numeric layout.
- `XiaoChou` (5569), `RelicId` (5445) and `Offering` (5459) have respectively 533, 193 and 94 field entries including `value__` and `None`; enum literals alone are not eligible catalog choices. Use the game's available merged catalog and the specific physical inventory when exposed, rather than showing every literal or deriving Chinese/English labels from romanization.

## Shop and local currency boundaries

- `MaJiang.GameEvent.Runtime.Controller.NodeShop` (4492) has `Refresh(_params)` (27651), `GetRandom(Goods goods, _exclusive) -> IItemInfo` (27657), private `Buy()` (27671), private `PayedRefresh()` (27692), `GetPrice`, `get_SufficientCoinBuy`, `get_SufficientCoinRefresh`, `OnBuy`, `BuyAndSell`. Distinct `NodePawnshop` (4485) has `Trade`, `OnSellRelic`, `GetAllSoldItems`; neither the persistent pawnshop list nor completed purchase should be treated as ordinary stock.
- `MaJiang.GameEvent.Runtime.Controller.PremiumTokenShop` (4498) has separate low/premium token state and private `Buy()` (27797), `PayedRefresh()` (27812), `Equip(needAddXiaoChou, existXiaoChou, needAddRelic, needAddOffering, GlobalDataCenter dataCenter)` (27817). Local gameplay rewards and valid exchange conditions still need a real witness.
- `MaJiang.AccountGameDataHandle` (85): static `get_Instance()` (449); `get_gameData()` (450); `UpdateToken(TokenType _type, Int32 _delta, _needAcc, _save) -> void` (458), `GetToken(TokenType _type) -> Int32` (459), and five token update callbacks.
- `MaJiang.TokenStore.TokenType` (1088) lists None, Recharge, CashToken, LowToken, PremiumToken, PullToken, Fragment, Coin, Any. `CurrencyData` (412) contains the same five persisted count fields observed in Slot0.json, not all necessarily eligible in a local trainer.
- The separate `MaJiang.TokenStore.TokenStore` (1081) declares network/commerce interfaces `GetServerInventory`, `PlaceOrder`, `PayStart`, `QueryOrder` and order-state members. It is not the local `PremiumTokenShop`; approved local token grant/exchange does not imply editing server balances or cash purchases. Restrict the implementation to proven locally earned and spent categories.

**Remaining:** actual attach/main-thread native recipe, selected runtime owner, exact method shapes for unknown generics and bool-like references, and actual post-action state/receipt. This evidence establishes root candidates from the installed game, not effects; no game process was launched or written during extraction.

## Exact current-match physical owners and read-only paths

The first real in-match status reports the marked `GlobalDataCenter` singleton absent while the game manager and saver are present. Do not infer that a map/shop inventory setter is available. The game also declares `MaJiang.PlayMaJiang.SceneHelper` (type 1360), whose `<Instance>k__BackingField`, `<PlayerManager>k__BackingField`, `playerRelicContainer` and `offeringContainer` are distinct fields. The latter two typed references are corroborated by `PlayerManager.playerXiaoChouPaiContainer`, `PlayerManager.<OfferingContainer>k__BackingField`, `PlayerRelicContainer._playerXiaoChouPaiContainer` and `OfferingContainer._playerManager`. These match-container ownership paths are independent of the map singleton and of persistent bag/store data.

To identify the exact method bodies offline, the ARM64 Mach-O slice of the verified GameAssembly has the `MaJiang.dll` CodeGenModule record at image offset 0x64692b0; its 0x88b5 method pointers begin at 0x67dee08. Resolving each metadata method token's local index through the chained-offset table identifies:

- `PlayerXiaoChouPaiContainer.get_Count` 0x3b5e9a0 (metadata 20278) reads its `_displays` object and its Int32 list size; `get_SlotCount` 0x3b5ea50 (20280) directly reads `<SlotCount>k__BackingField`, while `set_SlotCount` 0x3b5ea58 (20281) only stores the backing field. A setter-only experiment would not establish persistent capacity or new display creation.
- `PlayerRelicContainer.get_Count` at 0x3a05148 (14028) and `OfferingContainer.get_Count` at 0x39a03d8 (13303) likewise read current display-list size. The body has metadata lazy-init then the field reads. The module directly reads the typed `_displays` and list `_size` fields instead, avoiding even these game-defined getters.
- `OfferingContainer.get_SlotCount` at 0x39a048c is not a simple backing read. `GetEmptyOfferingContainerCount` at 0x39a1750 can initialize and cache a managed delegate. Neither is used in the pure native status. The physical list count is not assumed to be authoritative logical capacity.
- The map `GlobalDataCenter` capacity getters at 0x3a22794, 0x3a22814, and 0x3a22894 combine configured caps and live `GetData<int>` results (global kinds 9, 19, and 10 respectively; lower bound 1). The generic helper at 0x1162090 invokes `GetData` at 0x3a1e244, which dispatches through value interfaces and missing-value paths. Do not assume these are unconditional pure reads, or use them where the map singleton is absent.

`MahjongInventory.h` therefore observes the current match only: exact Unity scene/player/container identity; the live Spirit slot backing field; and the three physical display-list counts. All object/type/field references are obtained via actual runtime metadata, checked again before serialization, and not saved across commands. No game method is invoked besides the existing Unity object identity/liveness checks. No ownership for a write, available item catalog, or local run shop is implied by these read-only values.

### Figurine level is not a universal saved instance field

The exact managed `XiaoChouPaiDisplay` (type 1382) has `<Payload>k__BackingField`, `<XiaoChouSaveData>k__BackingField` and `<IsPlayerXiaoChouPai>k__BackingField`. Its `get_Level` (method 8723, arm64 image offset 0x3867634) loads the payload and reads its `skillLevel` field (0x80). The separate `XiaoChouSaveData` (5576) stores its instance id and progression counters, but no generic level field. A direct `skillLevel` write may alter a shared catalog payload, not just the selected item; the proper native upgrade/replacement call and instance ownership must be proved. Similarly, the saved add-up counters and permanent bonuses are not interchangeable universal Growth/Charge fields. Relic display ID is a different native enum and Offering display level is separate physical data. No edits to any of these are exposed on the basis of these declarations alone.

### Current Saver is the native source of logical slot capacity in a match

The complete `OfferingContainer.get_SlotCount` body at 0x39a048c goes through the same static GameManager instance metadata as `GameManager.get_Instance` (0x3dc6660), then loads its Saver from offset 0xd8 (also exactly `GameManager.get_Saver`, 0x3dc67c0) and the Saver's Int32 at 0x2e4. This is `Saver._offeringSlot`, not a map GlobalDataCenter value or a visible slot count. The exact property pairs are:

| Property | Getter / setter image offsets | Native field |
| --- | --- | --- |
| OfferingSlot | 0x3de4f8c / 0x3de4f94 | `_offeringSlot` (0x2e4), Int32 |
| XiaoChouSlot | 0x3de4fb0 / 0x3de4fb8 | `_xiaoChouSlot` (0x2f0), Int32 |
| XiaoChouRepositorySlot | 0x3de4fc0 / 0x3de4fc8 | `_xiaoChouRepositorySlot` (0x2f4), Int32 |

The setters do only the corresponding field store; they do not themselves update physical in-match slots, request game notifications, validate inventory occupancy/caps, or perform a durable save. The new native observation resolves the exact current Saver and reads the three typed fields only in a live unfinished match, distinguishes saved equipped capacity from the physical Figurine container's slot count, and rechecks save owner. No capacity edit has been enabled.

For actual current item identities, loaded `List<T>` metadata proves the exact closed reference array element class; runtime rank, pointer stride, logical size, array length and byte length are checked. Native list indexer code (0x19f5e2c) independently verifies the reference array storage starts after its managed header; the exported runtime header-size API reports the actual header size. The module reads these typed arrays directly (not a game getter), records current list version, and verifies the same array/list/container before returning all rows. Distinct physical objects with the same catalog ID are retained separately. An empty list is not the same as an unavailable list. A truncated list is never reported as complete.

The visible current item ID/level is obtained from the exact native payload or display field. It is not a production choice label, acquireable catalog, or writable shared asset. Removal functions still require separate semantic proof: e.g. `OfferingContainer.Remove` (0x39a2960) performs collection/slot operations, whereas Sell and CompleteUse are separate paths with different gameplay effects. An arbitrary call to a method named Remove is not evidence for the requested remove semantics.

## Exact owned figurine destruction and localized labels

The installed ARM64 body of `PlayerPipeline.XiaoChouPaiDestroy(XiaoChouPaiDisplay)` (metadata 13891, RVA 0x39f4378) calls `PlayerXiaoChouPaiContainer.Remove` (0x3b5edb8) as the sole direct native caller, removes the corresponding pipeline list, destroys its Unity GameObject, and calls `OnXiaoChouChanged` (13892, 0x39e1298). This is separate from a sale and no sale reward/economics are synthesized. The command uses a weak lifetime binding for SceneHelper, PlayerManager, PlayerPipeline, actual container, physical list and battle seed; the exact selected physical Unity instance/catalog ID, list version, and original count are checked before dispatch. A success is emitted only after verifying the same list/owner, count minus one, version change and intact remaining item identities. A stale operation does not invoke game code; an exception or missing effect after invocation is terminal-unconfirmed.

The exact game asset `Resources/Data/sharedassets0.assets` has SHA-256 `c339ffe294d7d177deb42e7d538f978cc1332bccbb1bbc38d592185852a547e3`. Its serialized I2 term translation rows include seven languages, with Simplified Chinese and English in the first two slots (e.g. `LingYong/Individual/10001_8cc1fe29fe2672d428ee641d6b5acc1c/Name` = 暴食小妖 lv.4 / Gorging Puck lv.4). `data_tools/extract_item_names.py` extracts only exact item name keys and these two names. There were 1,064 distinct name terms; three Offering keys have conflicting name rows, and are withheld instead of guessing; the committed map contains 687 Figurine, 172 Relic and 202 Tribute terms. These are presentation labels, NOT an available catalog or item-creation authority. Same catalog ID can map to multiple actual GUIDs and levels; only the exact `displayNameTerm` embedded typed I2.LocalizedString.mTerm in the selected physical payload/display chooses a label. No localization state or resource load is invoked in native observations.

## Exact map economy and stopped-run inventory catalog

The archive's verified ARM64 native data classes distinguish map resource and capacity authority from match presentation. `GlobalDataCenter._globalValues` is `Dictionary<GlobalDataType, IGobalValue>`; the actual concrete wrappers are `GvCoins` (kind 0, `SimpleDataFloat.Value`), `GvLingyongSlotNum` (9), `GvLingYongRepositorySlotNum` (19), and `GvOfferingSlotNum` (10). Their native setters route through `GlobalDataCenter.SetData` (0x3a19a30), `SimpleDataFloat.SetValue` (0x3d30ee4) or the corresponding Int32 implementation, then existing Records, ToSaver, and ValueChangedEvent. The exact nested `get_SetSaverAction` delegates write the current Saver fields at offsets 0x300 (coin, method25651 /0x3d2479c), 0x2f0 (bag, method25769 /0x3d29458), 0x2f4 (repository, method25753 /0x3d28978), and 0x2e4 (Offering, method25777 /0x3d29a38). The module uses actual typed managed fields and a non-null native SimpleRecord, not these offsets or direct process-memory writes. Receipt verifies both live wrapper and exact same Saver mirror after invoking root method, and a current active saved run seed from `_mapCurGameRandomSeed` (getter 0x3ddf610) plus `_mapHasUncompletedGame` (getter 0x3ddf600), so a new run/save never inherits a stale edit token. Capacity bounds come from the current game's GameConfig and occupied count; a native Single coin edit admits only the complete unit-integer range through 2^24. This code has portable fixture/native static evidence, not a completed real-map acceptance.

Stopped save edits use the same actual asset capacity bounds rather than the planned UI cap. Unity serialized v22 object tables, no type tree, were parsed from three installed files:

- `Resources/Data/sharedassets0.assets` SHA-256 `c339ffe294d7d177deb42e7d538f978cc1332bccbb1bbc38d592185852a547e3`, GameConfig MonoBehaviour pathID 42904, offset 0x7f38330 length216, object SHA-256 `5769e9759b0aa8dfb82bbc1932a7d63cedddd77d00585e388ad39599d62bd881`. Its exact m_Script PPtr (file1,1087) resolves to `globalgamemanagers.assets` MonoScript class `MaJiang.DataConstruct.GameConfig`. The Int32 fields at serialized indices20/22/24 are `lingYongNumLimit=8`, `lingYongRepositoryNumLimit=4`, `offeringNumLimit=8` (default slot values5/2/3).
- `Resources/Data/globalgamemanagers.assets` SHA-256 `25c2c2467dd652c476584805e0e53a89c0b0df645a7263f37cdab8ffb36468d5`, exact MonoScript path IDs including OfferingPayload2438 and GameConfig1087. Script references distinguish actual derived display classes, not a textual asset-name search.
- `Resources/Data/sharedassets3.assets` SHA-256 `107b456211ca1ec1e5e16d56d899a0efc28884f2a6b6e1ef261049064cc20c2b`. GlobalStaticDataManager MonoBehaviour pathID121157 references the same GameConfig through external file5 (`sharedassets0.assets`), path42904.

Actual `OfferingDisplay.Init(level,...)` at0x3a9b110 stores the zero-based level argument as displayLevel and indexes the typed `Payloads` reference array; `GlobalDataCenter.GetOffering(id,level)` at0x3a2d8e8 likewise indexes this array. The extractor derives all OfferingDisplay subclasses from the native IL2CPP v39 type hierarchy, resolves actual MonoScript and PPtr references across the two serialized assets, reads each OfferingPayload's explicit displayId and zero-based level, and accepts only homogeneous ID arrays whose payload level equals actual array index. It finds 203 payload objects and 82 actual display objects, verifies 81 IDs and 202 matching array entries, withholding the non-independent ID38 display with two identical references to level0. The resulting `saved_inventory_catalog.json` SHA-256 `67a54def438d04f1b63e8974b86a00f42b46936fcf8dc95da27c39c71797c3c5` was reproduced byte-for-byte by `data_tools/extract_saved_inventory_catalog.py` from the installed assets.

The stock map's occupancy predicates (<GetCurLingYongCount>b__49_0 RVA0x3a3250c and repository equivalent0x3a3251c) count Figurine IDs below10000; saved Offering occupancy is the actual AllOffering array count. The stopped editor only exposes an explicitly selected valid active run, exact capacity within these real bounds and unambiguous existing OfferingID/array-index scalars; user-facing Offering level is zero-based native Level plus one. Duplicate same-ID physical list entries remain distinct by index and exact pinned save baseline. No inventory records are added/removed, no saved shared asset counters are edited, no runtime reload nor gameplay result is claimed by a disk-only receipt.

### In-run coin debit suppression (native root)

Actual installed build 26865333 / arm64 GameAssembly UUID C76358F1-2D73-3D47-B37A-3599E8933062. `GlobalDataCenter.ModifyCoins(float,IRecord,bool,bool)` RVA 0x3a1f6a8: the stock negative path clamps to available at 0x3a1fa18 and exits before spend callbacks on zero at 0x3a1fa2c. Modifying its input to zero would therefore change ordinary transaction effects. Stock wrapper call 0x3a1fbe0–0x3a1fc10 invokes `SimpleDataFloat.ModifyValue(System.Object,MaJiang.IRecord)`, RVA 0x3d31244, first 16 bytes ff4301d1f85f01a9f65702a9f44f03a9. This exact native method computes float delta + current at 0x3d312e8, writes the value and preserves Records.Add, ToSaver and ValueChangedEvent paths even for zero. Hook only a finite negative boxed Single argument on the exact current GvCoins wrapper (kind 0) whose physical manager/Saver/GameSaver + slot + active run seed match the enabled binding. Ordinary positive gains, all other wrappers, direct SetData edits and stock eligibility checks remain unchanged. No currency grant, price rewrite, polling, or fake completion. The map wrapper can be absent between scenes; enabled intent is dormant only within the same active saved run, and stops on verified run/save replacement. Static/portable proof; retail purchase effect is deferred.

### Coin gain multiplier: preserve stock positive calculation once at actual credit

Actual `GlobalDataCenter.ModifyCoins` RVA 0x3a1f6a8 and `GetRealChangeCoins(float,bool)` RVA 0x3a1fcc0 compute the positive gain with stock 100/101 OutGameCoinsMulti/InGameCoinsMulti, then the native kind79 zero-gain rule and nearest/ties-to-even rounding. Both read the stock coefficient through the exact native `GetData<Single>` specialization 0x116239c (first 16 bytes ff0301d1f65701a9f44f02a9fd7b03a9; returns s0 at 0x1162498). Exact return addresses 0x3a1f7f0 and 0x3a1fd30 are reached only by stock positive inputs; other getter callers and all negative paths are untouched. Multiply just that returned stock coefficient by the trainer's 50–500% factor, never write stock multipliers or replace their zero rule. The same physical active-run and current map owner are checked for both the preview and actual credit. Native positive reward and sale calls use ModifyCoins (e.g. GameRewardPanelCtrl.GetConisBtnClick 0x3773214, map victory transfer 0x3d46f2c and sale paths 0x3e310c8/0x3f241c8); match PlayerPipeline.AddCoin only modifies intermediate round statistics 0x39e2fe4 and therefore is deliberately not separately scaled. Otherwise final settlement could multiply already-multiplied provisional earnings a second time. This is the credited gain multiplier, not an override of provisional round HUD values. Static/portable proof; retail live effect deferred.

### Ordinary map shop refresh

Actual `GameMapMgr.Instance` static field, `curController` NodeStateMachine, `curNodeUI` BaseNodeUI; exact ordinary `NodeShop` (not PremiumTokenShop or subclass), GameEvent.eventType 1001 is the standard paid coin-refresh branch in `PayedRefresh` RVA 0x3d9a664 (native check 0x3d9a750). The button chain is exact current ShopUI → ShopPanel → RefreshButton → ButtonWithPrice.button (UnityEngine.UI.Button), plus BaseNodeUI.Controller backreference. Stock `Behaviour.get_isActiveAndEnabled`, Selectable.IsInteractable and native `get_SufficientCoinRefresh` 0x3d9a5dc establish pre-call eligibility. PayedRefresh invokes ordinary ModifyCoins at 0x3d9a834, increments GDC kind14 at 0x3d9a8e4 (GvCurRefreshCount / Saver._mapCurRefreshCount), then runs virtual Refresh. Exact NodeShop.Refresh 0x3d9666c cancels old coroutine, clears/reversions old button list, generates native stock through GetInventory at 0x3d967bc, assigns RandomGoods at 0x3d96930 and starts UI generation coroutine at 0x3d96a0c. GenerateButtonsIE.MoveNext clears the coroutine at 0x3d9e0b0. Admission requires stock button active/interactable and no in-progress generation. Receipt proves same current controller/map/save/run, stock refresh count +1 and changed physical RandomGoods/list version; generation animation may still be running. This invokes exactly one ordinary refresh and no parallel generation or second debit. Live retail acceptance remains deferred.
