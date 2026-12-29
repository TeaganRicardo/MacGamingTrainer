#ifndef MGT_MAHJONG_INVENTORY_H
#define MGT_MAHJONG_INVENTORY_H
#include "MahjongMatch.h"
#include <stdlib.h>
#include "MailboxProtocol.h"

typedef struct {
    int32_t instance, id;
    MatchInt level;
    char nameTerm[96];
} InventoryItem;
typedef struct {
    bool present;
    int32_t version, count;
    InventoryItem *items;
} InventoryItems;

// Physical match containers, not a catalog or the run's saved bag. A direct
// count of the actual display list is diagnostic; this is not write authority.
typedef struct {
    OwnerObservation owner;
    int32_t sceneInstance;
    MatchInt playerInstance, spiritContainerInstance, relicContainerInstance, offeringContainerInstance;
    MatchInt spiritSlots, savedSpiritSlots, offeringSlots, spiritStorageSlots, spiritCount, relicCount, offeringCount;
    InventoryItems spiritItems, relicItems, offeringItems;
    char spiritOwner[33];
} MahjongInventoryObservation;

typedef struct {
    Field *reference, *size, *items, *version;
    Class *type, *array, *element;
} InventoryList;

typedef struct {
    Class *type, *payload, *idType;
    Field *payloadField, *id, *level, *playerFlag, *containerField, *nameTerm;
    bool levelOnPayload;
} InventoryDisplay;

static struct {
    bool ready;
    Class *spirit, *relic, *offering, *pipeline, *localizedString, *string;
    Field *termValue;
    const Method *destroySpirit;
    Field *scenePipeline, *playerPipeline, *pipelinePlayer, *pipelineSpirit;
    Field *playerSpirit, *sceneRelic, *sceneOffering, *playerOffering;
    Field *relicSpirit, *offeringPlayer, *spiritSlotCount;
    Field *savedSpiritSlots, *savedOfferingSlots, *savedStorageSlots;
    InventoryList spiritDisplays, relicDisplays, offeringDisplays;
    InventoryDisplay spiritItem, relicItem, offeringItem;
} inventoryAPI;
static MatchBinding inventorySpiritBinding;
static void clearInventoryBinding(void) { clearMatchBinding(&inventorySpiritBinding); }

// The installed Count methods are ordinary reads of _displays._size.
// Resolve both fields through runtime metadata instead of their image offsets.
static InventoryList bindInventoryList(Class *owner, Class *element) {
    Field *reference = managed.class_get_field_from_name(owner, "_displays");
    Class *type = reference ? managed.class_from_type(managed.field_get_type(reference)) : NULL;
    if (!type || managed.class_is_valuetype(type) ||
        typedField(owner, "_displays", type, false) != reference) return (InventoryList){0};
    InventoryList list = {.reference = reference, .size = typedField(type, "_size", api.integer, false), .type = type};
    const char *name = managed.class_get_name(type), *space = managed.class_get_namespace(type);
    if (!element || !name || strcmp(name, "List`1") || !space || strcmp(space, "System.Collections.Generic")) return list;
    Field *items = managed.class_get_field_from_name(type, "_items");
    Class *array = items ? managed.class_from_type(managed.field_get_type(items)) : NULL;
    if (!array || managed.class_get_rank(array) != 1 || managed.class_get_element_class(array) != element ||
        managed.array_element_size(array) != sizeof(Object *) ||
        typedField(type, "_items", array, false) != items) return list;
    list.items = items;
    list.version = typedField(type, "_version", api.integer, false);
    list.array = array;
    list.element = element;
    return list;
}

static bool bindInventory(const Image *game, const Image *core) {
    inventoryAPI.ready = false;
    if (!matchAPI.ready) return false;
    inventoryAPI.spirit = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player.PlayerXiaoChouPai", "PlayerXiaoChouPaiContainer");
    inventoryAPI.relic = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player", "PlayerRelicContainer");
    inventoryAPI.offering = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player", "OfferingContainer");
    Class *classes[] = {inventoryAPI.spirit, inventoryAPI.relic, inventoryAPI.offering};
    for (size_t i = 0; i < sizeof(classes) / sizeof(*classes); ++i)
        if (!classes[i] || !managed.class_is_assignable_from(api.unityObject, classes[i])) return false;

    inventoryAPI.playerSpirit = typedField(matchAPI.player, "playerXiaoChouPaiContainer", inventoryAPI.spirit, false);
    inventoryAPI.sceneRelic = typedField(matchAPI.scene, "playerRelicContainer", inventoryAPI.relic, false);
    inventoryAPI.sceneOffering = typedField(matchAPI.scene, "offeringContainer", inventoryAPI.offering, false);
    inventoryAPI.playerOffering = typedField(matchAPI.player, "<OfferingContainer>k__BackingField", inventoryAPI.offering, false);
    inventoryAPI.relicSpirit = typedField(inventoryAPI.relic, "_playerXiaoChouPaiContainer", inventoryAPI.spirit, false);
    inventoryAPI.offeringPlayer = typedField(inventoryAPI.offering, "_playerManager", matchAPI.player, false);
    inventoryAPI.spiritSlotCount = typedField(inventoryAPI.spirit, "<SlotCount>k__BackingField", api.integer, false);
    inventoryAPI.savedSpiritSlots = typedField(api.saver, "_xiaoChouSlot", api.integer, false);
    inventoryAPI.savedOfferingSlots = typedField(api.saver, "_offeringSlot", api.integer, false);
    inventoryAPI.savedStorageSlots = typedField(api.saver, "_xiaoChouRepositorySlot", api.integer, false);
    inventoryAPI.spiritItem.type = managed.class_from_name(game, "MaJiang.PlayMaJiang.XiaoChouPaiCommon", "XiaoChouPaiDisplay");
    inventoryAPI.spiritItem.payload = managed.class_from_name(game, "MaJiang.DataConstruct.XiaoChouPai", "XiaoChouPaiPayload");
    inventoryAPI.spiritItem.idType = managed.class_from_name(game, "MaJiang.DataConstruct.XiaoChouPai", "XiaoChou");
    inventoryAPI.relicItem.type = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player.Relic", "RelicDisplay");
    inventoryAPI.relicItem.idType = managed.class_from_name(game, "MaJiang.DataConstruct.Relic", "RelicId");
    inventoryAPI.offeringItem.type = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player.Offering", "OfferingDisplay");
    inventoryAPI.offeringItem.payload = managed.class_from_name(game, "MaJiang.DataConstruct.Offering", "OfferingPayload");
    inventoryAPI.offeringItem.idType = managed.class_from_name(game, "MaJiang.DataConstruct.Offering", "Offering");
    InventoryDisplay *s = &inventoryAPI.spiritItem, *r = &inventoryAPI.relicItem, *o = &inventoryAPI.offeringItem;
    if (s->type && s->payload && s->idType) {
        s->payloadField = typedField(s->type, "<Payload>k__BackingField", s->payload, false);
        s->id = typedField(s->payload, "id", s->idType, false);
        s->level = typedField(s->payload, "skillLevel", api.integer, false);
        s->levelOnPayload = true;
        s->playerFlag = typedField(s->type, "<IsPlayerXiaoChouPai>k__BackingField", api.boolean, false);
        if (!s->playerFlag) s->id = NULL;
    }
    if (r->type && r->idType) {
        r->id = typedField(r->type, "displayId", r->idType, false);
        r->containerField = typedField(r->type, "<RelicContainer>k__BackingField", inventoryAPI.relic, false);
        if (!r->containerField) r->id = NULL;
    }
    if (o->type && o->payload && o->idType) {
        o->payloadField = typedField(o->type, "Payload", o->payload, false);
        o->id = typedField(o->payload, "displayId", o->idType, false);
        o->level = typedField(o->type, "displayLevel", api.integer, false);
    }
    size_t assemblyCount;
    const Assembly **assemblies = managed.domain_get_assemblies(managed.domain_get(), &assemblyCount);
    for (size_t i = 0; i < assemblyCount; ++i) {
        const Image *image = managed.assembly_get_image(assemblies[i]);
        const char *name = image ? managed.image_get_name(image) : NULL;
        if (name && !strcmp(name, "com.inter-illusion.i2.dll"))
            inventoryAPI.localizedString = managed.class_from_name(image, "I2.Loc", "LocalizedString");
    }
    inventoryAPI.string = managed.class_from_name(core, "System", "String");
    if (inventoryAPI.localizedString && managed.class_is_valuetype(inventoryAPI.localizedString)) {
        inventoryAPI.termValue = typedField(inventoryAPI.localizedString, "mTerm", inventoryAPI.string, false);
        if (inventoryAPI.termValue) {
            if (s->payload) s->nameTerm = typedField(s->payload, "displayNameTerm", inventoryAPI.localizedString, false);
            if (r->type) r->nameTerm = typedField(r->type, "displayNameTerm", inventoryAPI.localizedString, false);
            if (o->payload) o->nameTerm = typedField(o->payload, "displayNameTerm", inventoryAPI.localizedString, false);
        }
    }
    inventoryAPI.spiritDisplays = bindInventoryList(inventoryAPI.spirit, s->type);
    inventoryAPI.relicDisplays = bindInventoryList(inventoryAPI.relic, r->type);
    inventoryAPI.offeringDisplays = bindInventoryList(inventoryAPI.offering, o->type);
    inventoryAPI.pipeline = managed.class_from_name(game, "MaJiang.PlayMaJiang.Player", "PlayerPipeline");
    Class *voidClass = managed.class_from_name(core, "System", "Void");
    if (inventoryAPI.pipeline && managed.class_is_assignable_from(api.unityObject, inventoryAPI.pipeline) && s->type) {
        inventoryAPI.scenePipeline = typedField(matchAPI.scene, "playerPipeline", inventoryAPI.pipeline, false);
        inventoryAPI.playerPipeline = typedField(matchAPI.player, "<PlayerPipeline>k__BackingField", inventoryAPI.pipeline, false);
        inventoryAPI.pipelinePlayer = typedField(inventoryAPI.pipeline, "_playerManager", matchAPI.player, false);
        inventoryAPI.pipelineSpirit = typedField(inventoryAPI.pipeline, "_playerXiaoChouPaiContainer", inventoryAPI.spirit, false);
        inventoryAPI.destroySpirit = signature(inventoryAPI.pipeline, "XiaoChouPaiDestroy", false, voidClass, 1, (Class *[]){s->type});
    }
    inventoryAPI.ready = inventoryAPI.playerSpirit && inventoryAPI.sceneRelic &&
        inventoryAPI.sceneOffering && inventoryAPI.playerOffering && inventoryAPI.relicSpirit && inventoryAPI.offeringPlayer;
    return inventoryAPI.ready;
}

static MatchInt inventoryReadCount(Object *container, InventoryList list, Object **owner) {
    *owner = NULL;
    if (!list.reference || !list.size || !objectField(container, list.reference, list.type, owner)) return (MatchInt){0};
    MatchInt count = matchReadInt(*owner, list.size);
    return count.present && count.value >= 0 ? count : (MatchInt){0};
}

static bool inventorySameOwner(Object *container, Class *type, MatchInt id) {
    int32_t now = 0;
    return id.present && unityIdentity(container, type, &now) == OWNER_PRESENT && now == id.value;
}

static void disposeInventoryItems(InventoryItems *items) {
    free(items->items);
    *items = (InventoryItems){0};
}
static void disposeInventory(MahjongInventoryObservation *observation) {
    disposeInventoryItems(&observation->spiritItems);
    disposeInventoryItems(&observation->relicItems);
    disposeInventoryItems(&observation->offeringItems);
}

static void inventoryNameTerm(Object *payload, Field *field, char out[96]) {
    if (!field || !inventoryAPI.termValue || !managed.string_length || !managed.string_chars) return;
    Object *boxed = managed.field_get_value_object(field, payload);
    Object *term;
    if (!isObject(boxed, inventoryAPI.localizedString) ||
        !objectField(boxed, inventoryAPI.termValue, inventoryAPI.string, &term) || !term) return;
    int32_t count = managed.string_length(term);
    const uint16_t *chars = managed.string_chars(term);
    if (!chars || count <= 0 || count >= 96) return;
    // A name term is an ASCII resource key, not translated user text.
    // Only the key grammar is serialized, never a quoted or arbitrary string.
    for (int32_t i = 0; i < count; ++i) {
        uint16_t c = chars[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '/' || c == '_')) {
            out[0] = 0;
            return;
        }
        out[i] = (char)c;
    }
    out[count] = 0;
}

static bool inventoryItem(Object *display, InventoryDisplay binding, Object *container, Class *containerType,
                          InventoryItem *item) {
    if (!binding.id || !binding.type ||
        unityIdentity(display, binding.type, &item->instance) != OWNER_PRESENT) return false;
    if (binding.playerFlag) {
        uint8_t player;
        managed.field_get_value(display, binding.playerFlag, &player);
        if (!player) return false;
    }
    if (binding.containerField && !matchCurrentField(display, binding.containerField, containerType, container)) return false;
    Object *payload = display;
    if (binding.payload && (!objectField(display, binding.payloadField, binding.payload, &payload) || !payload)) return false;
    managed.field_get_value(payload, binding.id, &item->id);
    item->level = matchReadInt(binding.levelOnPayload ? payload : display, binding.level);
    memset(item->nameTerm, 0, sizeof(item->nameTerm));
    inventoryNameTerm(payload, binding.nameTerm, item->nameTerm);
    return !binding.payload || matchCurrentField(display, binding.payloadField, binding.payload, payload);
}

// Enumerate the actual initialized generic List<T> reference array. The
// element class, rank, stride, bounds and header come from the loaded IL2CPP
// metadata/runtime; no layout offsets or guessed catalog entries are used.
static InventoryItems readInventoryItems(Object *list, InventoryList binding, InventoryDisplay display,
                                         Object *container, Class *containerType, MatchInt count) {
    InventoryItems result = {0};
    if (!list || !count.present || !binding.items || !binding.version || !binding.array || !display.id) return result;
    MatchInt version = matchReadInt(list, binding.version);
    Object *array;
    if (!version.present || !objectField(list, binding.items, binding.array, &array) || !array ||
        managed.object_get_class(array) != binding.array) return result;
    uint32_t slots = managed.array_length(array), bytes = managed.array_get_byte_length(array);
    uint32_t header = managed.array_object_header_size();
    if ((uint32_t)count.value > slots || (uint64_t)slots * sizeof(Object *) != bytes ||
        !header || header % _Alignof(Object *)) return result;
    // Each complete entry needs at least 30 bytes on the mailbox wire; this
    // is an envelope admission bound, not a game-specific capacity claim.
    if ((uint32_t)count.value > MGT_MAILBOX_RESULT_CAPACITY / 30) return result;
    if (count.value) {
        result.items = calloc((size_t)count.value, sizeof(*result.items));
        if (!result.items) return result;
    }
    for (int32_t i = 0; i < count.value; ++i) {
        Object *obj;
        memcpy(&obj, (const unsigned char *)array + header + (size_t)i * sizeof(obj), sizeof(obj));
        if (!inventoryItem(obj, display, container, containerType, &result.items[i])) {
            disposeInventoryItems(&result);
            return result;
        }
        for (int32_t prior = 0; prior < i; ++prior) {
            if (result.items[prior].instance == result.items[i].instance) {
                disposeInventoryItems(&result);
                return result;
            }
        }
    }
    MatchInt versionAgain = matchReadInt(list, binding.version);
    MatchInt countAgain = matchReadInt(list, binding.size);
    if (!versionAgain.present || versionAgain.value != version.value ||
        !countAgain.present || countAgain.value != count.value ||
        !matchCurrentField(list, binding.items, binding.array, array)) {
        disposeInventoryItems(&result);
        return result;
    }
    result.present = true;
    result.version = version.value;
    result.count = count.value;
    return result;
}

static void observeSavedInventorySlots(MahjongInventoryObservation *out) {
    // OfferingContainer.get_SlotCount resolves this same active Saver; it
    // does not use the optional GlobalDataCenter map singleton in a match.
    Object *manager, *saver, *gameSaver;
    int32_t managerID, slot;
    if (!staticObject(api.manager, api.managerInstance, api.manager, &manager) ||
        unityIdentity(manager, api.manager, &managerID) != OWNER_PRESENT ||
        !objectField(manager, api.managerSaver, api.saver, &saver) || !saver ||
        !objectField(manager, api.managerGameSaver, api.gameSaver, &gameSaver) || !gameSaver) return;
    managed.field_get_value(gameSaver, api.gameSaverSlot, &slot);
    if (slot < 0 || !sameSave(manager, saver, gameSaver, slot)) return;
    MatchInt spirits = matchReadInt(saver, inventoryAPI.savedSpiritSlots);
    MatchInt offerings = matchReadInt(saver, inventoryAPI.savedOfferingSlots);
    MatchInt storage = matchReadInt(saver, inventoryAPI.savedStorageSlots);
    if (!sameSave(manager, saver, gameSaver, slot)) return;
    if (spirits.present && spirits.value >= 0) out->savedSpiritSlots = spirits;
    if (offerings.present && offerings.value >= 0) out->offeringSlots = offerings;
    if (storage.present && storage.value >= 0) out->spiritStorageSlots = storage;
}

static bool observeInventoryOwner(MahjongInventoryObservation *out, bool includeRows, MatchOwner *spiritOwner) {
    *spiritOwner = (MatchOwner){0};
    *out = (MahjongInventoryObservation){0};
    if (!inventoryAPI.ready || !managed.thread_current()) return false;
    Object *scene;
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &scene)) return true;
    out->owner = unityIdentity(scene, matchAPI.scene, &out->sceneInstance);
    if (out->owner != OWNER_PRESENT) return true;
    uint8_t ended;
    managed.field_get_value(scene, matchAPI.roundEnded, &ended);
    Object *player = matchChild(scene, matchAPI.scenePlayer, matchAPI.player, &out->playerInstance);
    if (!player || ended) return true;
    observeSavedInventorySlots(out);
    Object *spirit = matchChild(player, inventoryAPI.playerSpirit, inventoryAPI.spirit, &out->spiritContainerInstance);
    Object *relic = matchChild(scene, inventoryAPI.sceneRelic, inventoryAPI.relic, &out->relicContainerInstance);
    Object *offering = matchChild(scene, inventoryAPI.sceneOffering, inventoryAPI.offering, &out->offeringContainerInstance);
    if (relic && (!spirit || !matchCurrentField(relic, inventoryAPI.relicSpirit, inventoryAPI.spirit, spirit))) {
        relic = NULL;
        out->relicContainerInstance.present = false;
    }
    if (offering && (!matchCurrentField(player, inventoryAPI.playerOffering, inventoryAPI.offering, offering) ||
                     !matchCurrentField(offering, inventoryAPI.offeringPlayer, matchAPI.player, player))) {
        offering = NULL;
        out->offeringContainerInstance.present = false;
    }

    Object *spiritList, *relicList, *offeringList;
    out->spiritSlots = matchReadInt(spirit, inventoryAPI.spiritSlotCount);
    if (out->spiritSlots.present && out->spiritSlots.value < 0) out->spiritSlots.present = false;
    out->spiritCount = inventoryReadCount(spirit, inventoryAPI.spiritDisplays, &spiritList);
    out->relicCount = inventoryReadCount(relic, inventoryAPI.relicDisplays, &relicList);
    out->offeringCount = inventoryReadCount(offering, inventoryAPI.offeringDisplays, &offeringList);
    if (includeRows) {
        out->spiritItems = readInventoryItems(spiritList, inventoryAPI.spiritDisplays, inventoryAPI.spiritItem, spirit, inventoryAPI.spirit, out->spiritCount);
        out->relicItems = readInventoryItems(relicList, inventoryAPI.relicDisplays, inventoryAPI.relicItem, relic, inventoryAPI.relic, out->relicCount);
        out->offeringItems = readInventoryItems(offeringList, inventoryAPI.offeringDisplays, inventoryAPI.offeringItem, offering, inventoryAPI.offering, out->offeringCount);
    }

    Object *current;
    int32_t sceneID;
    uint8_t endedAgain;
    if (!staticObject(matchAPI.scene, matchAPI.instance, matchAPI.scene, &current) || current != scene ||
        unityIdentity(current, matchAPI.scene, &sceneID) != OWNER_PRESENT || sceneID != out->sceneInstance ||
        !matchCurrentField(scene, matchAPI.scenePlayer, matchAPI.player, player) ||
        !inventorySameOwner(player, matchAPI.player, out->playerInstance)) {
        disposeInventory(out);
        *out = (MahjongInventoryObservation){0};
        return true;
    }
    managed.field_get_value(scene, matchAPI.roundEnded, &endedAgain);
    if (endedAgain != ended) {
        disposeInventory(out);
        *out = (MahjongInventoryObservation){0};
        return true;
    }
    if (spirit && (!matchCurrentField(player, inventoryAPI.playerSpirit, inventoryAPI.spirit, spirit) ||
                   !inventorySameOwner(spirit, inventoryAPI.spirit, out->spiritContainerInstance))) {
        spirit = NULL;
        out->spiritContainerInstance.present = out->spiritSlots.present = out->spiritCount.present = false;
    }
    if (relic && (!spirit || !matchCurrentField(scene, inventoryAPI.sceneRelic, inventoryAPI.relic, relic) ||
                  !matchCurrentField(relic, inventoryAPI.relicSpirit, inventoryAPI.spirit, spirit) ||
                  !inventorySameOwner(relic, inventoryAPI.relic, out->relicContainerInstance))) {
        out->relicContainerInstance.present = out->relicCount.present = false;
    }
    if (offering && (!matchCurrentField(scene, inventoryAPI.sceneOffering, inventoryAPI.offering, offering) ||
                     !matchCurrentField(player, inventoryAPI.playerOffering, inventoryAPI.offering, offering) ||
                     !matchCurrentField(offering, inventoryAPI.offeringPlayer, matchAPI.player, player) ||
                     !inventorySameOwner(offering, inventoryAPI.offering, out->offeringContainerInstance))) {
        out->offeringContainerInstance.present = out->offeringCount.present = false;
    }
    if (out->spiritCount.present && !matchCurrentField(spirit, inventoryAPI.spiritDisplays.reference, inventoryAPI.spiritDisplays.type, spiritList))
        out->spiritCount.present = false;
    if (out->relicCount.present && !matchCurrentField(relic, inventoryAPI.relicDisplays.reference, inventoryAPI.relicDisplays.type, relicList))
        out->relicCount.present = false;
    if (out->offeringCount.present && !matchCurrentField(offering, inventoryAPI.offeringDisplays.reference, inventoryAPI.offeringDisplays.type, offeringList))
        out->offeringCount.present = false;
    if (!out->spiritCount.present || (out->spiritItems.present &&
        matchReadInt(spiritList, inventoryAPI.spiritDisplays.version).value != out->spiritItems.version))
        disposeInventoryItems(&out->spiritItems);
    if (!out->relicCount.present || (out->relicItems.present &&
        matchReadInt(relicList, inventoryAPI.relicDisplays.version).value != out->relicItems.version))
        disposeInventoryItems(&out->relicItems);
    if (!out->offeringCount.present || (out->offeringItems.present &&
        matchReadInt(offeringList, inventoryAPI.offeringDisplays.version).value != out->offeringItems.version))
        disposeInventoryItems(&out->offeringItems);
    if (inventoryAPI.destroySpirit && spirit && out->spiritCount.present && spiritList) {
        Object *pipeline = matchChild(scene, inventoryAPI.scenePipeline, inventoryAPI.pipeline, NULL);
        MatchInt seed = matchReadInt(scene, matchAPI.battleSeed);
        Object *manager,*saver,*gameSaver; int32_t slot;
        if (pipeline && seed.present &&
            matchCurrentField(player, inventoryAPI.playerPipeline, inventoryAPI.pipeline, pipeline) &&
            matchCurrentField(pipeline, inventoryAPI.pipelinePlayer, matchAPI.player, player) &&
            matchCurrentField(pipeline, inventoryAPI.pipelineSpirit, inventoryAPI.spirit, spirit) &&
            currentNativeSave(&manager,&saver,&gameSaver,&slot))
            *spiritOwner = (MatchOwner){{scene, player, pipeline, spirit, spiritList, manager, saver, gameSaver}, 8,
                matchSaveSeed(seed.value,slot)};
    }
    return true;
}
static bool observeInventory(MahjongInventoryObservation *out, bool includeRows) {
    MatchOwner owner;
    bool observed = observeInventoryOwner(out, includeRows, &owner);
    if (observed && owner.count && bindMatchOwner(&inventorySpiritBinding, owner))
        memcpy(out->spiritOwner, inventorySpiritBinding.token, sizeof(out->spiritOwner));
    else clearInventoryBinding();
    return observed;
}

static int formatInventoryItems(InventoryItems values, char *text, size_t capacity) {
    const char unavailable[] = "null";
    if (!values.present) return snprintf(text, capacity, "%s", unavailable);
    int n = snprintf(text, capacity, "{\"version\":%d,\"items\":[", values.version);
    if (n < 0 || (size_t)n >= capacity) return snprintf(text, capacity, "%s", unavailable);
    size_t used = (size_t)n;
    for (int32_t i = 0; i < values.count; ++i) {
        InventoryItem item = values.items[i];
        char level[24], name[100] = "null";
        if (item.nameTerm[0]) snprintf(name, sizeof(name), "\"%s\"", item.nameTerm);
        n = snprintf(text + used, capacity - used, "%s{\"instance\":%d,\"id\":%d,\"level\":%s,\"nameTerm\":%s}",
                     i ? "," : "", item.instance, item.id, matchJSONInt(item.level, level), name);
        if (n < 0 || (size_t)n >= capacity - used) return snprintf(text, capacity, "%s", unavailable);
        used += (size_t)n;
    }
    n = snprintf(text + used, capacity - used, "]}");
    if (n < 0 || (size_t)n >= capacity - used) return snprintf(text, capacity, "%s", unavailable);
    return (int)used + n;
}

static int formatInventory(const MahjongInventoryObservation *r, char *text, size_t capacity) {
    char i[12][24], spiritOwner[36] = "null";
    if (r->spiritOwner[0]) snprintf(spiritOwner, sizeof(spiritOwner), "\"%s\"", r->spiritOwner);
    int n = snprintf(text, capacity,
        "{\"ownerObservation\":\"%s\",\"sceneInstance\":%s,\"playerInstance\":%s,"
        "\"spiritContainerInstance\":%s,\"relicContainerInstance\":%s,\"offeringContainerInstance\":%s,"
        "\"spiritSlots\":%s,\"savedSpiritSlots\":%s,\"offeringSlots\":%s,\"spiritStorageSlots\":%s,"
        "\"spiritCount\":%s,\"relicCount\":%s,\"offeringCount\":%s,\"spiritOwner\":%s",
        ownerObservationName(r->owner),
        matchJSONInt((MatchInt){r->owner == OWNER_PRESENT, r->sceneInstance}, i[0]),
        matchJSONInt(r->playerInstance, i[1]), matchJSONInt(r->spiritContainerInstance, i[2]),
        matchJSONInt(r->relicContainerInstance, i[3]), matchJSONInt(r->offeringContainerInstance, i[4]),
        matchJSONInt(r->spiritSlots, i[5]), matchJSONInt(r->savedSpiritSlots, i[6]),
        matchJSONInt(r->offeringSlots, i[7]), matchJSONInt(r->spiritStorageSlots, i[8]),
        matchJSONInt(r->spiritCount, i[9]), matchJSONInt(r->relicCount, i[10]),
        matchJSONInt(r->offeringCount, i[11]), spiritOwner);
    if (n < 0 || (size_t)n >= capacity) return n;
    size_t used = (size_t)n;
    const char *keys[] = {"spiritItems", "relicItems", "offeringItems"};
    InventoryItems lists[] = {r->spiritItems, r->relicItems, r->offeringItems};
    // All three nullable lists and the enclosing brace must always fit. On
    // envelope overflow a whole list is withheld, never a misleading prefix.
    const size_t minimumTail = strlen(",\"spiritItems\":null,\"relicItems\":null,\"offeringItems\":null}") + 1;
    if (capacity - used < minimumTail) return -1;
    for (size_t j = 0; j < 3; ++j) {
        n = snprintf(text + used, capacity - used, ",\"%s\":", keys[j]);
        used += (size_t)n;
        size_t tail = 1;
        for (size_t k = j + 1; k < 3; ++k) tail += strlen(keys[k]) + 8;
        n = formatInventoryItems(lists[j], text + used, capacity - used - tail);
        used += (size_t)n;
    }
    text[used++] = '}';
    text[used] = 0;
    return (int)used;
}
#endif
