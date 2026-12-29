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
