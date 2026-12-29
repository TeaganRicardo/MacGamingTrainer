#ifndef MGT_MAHJONG_INVENTORY_MUTATIONS_H
#define MGT_MAHJONG_INVENTORY_MUTATIONS_H
#include "MahjongInventory.h"
#include <errno.h>

typedef struct {
    char owner[33];
    int32_t version, instance, id, beforeCount;
    char selection[64];
} RemoveSpiritRequest;

typedef enum { INVENTORY_NOT_STARTED, INVENTORY_CONFIRMED, INVENTORY_UNCONFIRMED } InventoryOutcome;

static bool parseRemoveSpirit(const MGTMailboxRequest *request, RemoveSpiritRequest *out) {
    static const char prefix[] = "remove_spirit:";
    size_t offset = sizeof(prefix) - 1;
    if (request->length <= offset + 33 || request->length >= 112 ||
        memcmp(request->source, prefix, offset)) return false;
    char buffer[112];
    memcpy(buffer, request->source, request->length);
    buffer[request->length] = 0;
    if (strlen(buffer) != request->length) return false;
    char *owner = buffer + offset, *fields = owner + 33;
    if (owner[32] != ':') return false;
    for (size_t i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32);
    out->owner[32] = 0;
    if (strlen(fields) >= sizeof(out->selection)) return false;
    memcpy(out->selection, fields, strlen(fields) + 1);
    int32_t *values[] = {&out->version, &out->instance, &out->id, &out->beforeCount};
    for (size_t i = 0; i < 4; ++i) {
        char *end;
        if (!*fields || (*fields != '-' && (*fields < '0' || *fields > '9'))) return false;
        errno = 0;
        long long value = strtoll(fields, &end, 10);
        if (errno || value < INT32_MIN || value > INT32_MAX ||
            (i < 3 ? *end != ':' : *end != 0)) return false;
        *values[i] = (int32_t)value;
        fields = end + 1;
    }
    return out->instance != 0 && out->beforeCount > 0;
}

static bool inventoryExactlyRemoved(InventoryItems before, InventoryItems after, int32_t index) {
    if (!before.present || !after.present || before.count != after.count + 1 ||
        index < 0 || index >= before.count || before.version == after.version) return false;
    // Native list removal retains order and all non-target physical identities.
    for (int32_t i = 0; i < before.count; ++i) {
        if (i == index) continue;
        InventoryItem a = before.items[i], b = after.items[i < index ? i : i - 1];
        if (a.instance != b.instance || a.id != b.id) return false;
    }
    return true;
}
static InventoryOutcome executeRemoveSpirit(RemoveSpiritRequest request) {
    if (!inventoryAPI.destroySpirit || strcmp(inventorySpiritBinding.token, request.owner))
        return INVENTORY_NOT_STARTED;
    MahjongInventoryObservation before = {0};
    MatchOwner owner;
    bool ready = observeInventoryOwner(&before, true, &owner) && owner.count &&
        sameMatchBinding(&inventorySpiritBinding, owner);
    InventoryItems selected = before.spiritItems;
    int32_t index = -1;
    if (ready && selected.present && selected.version == request.version && selected.count == request.beforeCount) {
        for (int32_t i = 0; i < selected.count; ++i)
            if (selected.items[i].instance == request.instance && selected.items[i].id == request.id) index = i;
    }
    if (index < 0) {
        disposeInventory(&before);
        return INVENTORY_NOT_STARTED;
    }
    Object *list = owner.refs[4], *array;
    InventoryList binding = inventoryAPI.spiritDisplays;
    MatchInt currentVersion = matchReadInt(list, binding.version);
    if (!objectField(list, binding.items, binding.array, &array) || !array ||
        managed.object_get_class(array) != binding.array ||
        (uint32_t)index >= managed.array_length(array) ||
        (uint64_t)managed.array_length(array) * sizeof(Object *) != managed.array_get_byte_length(array) ||
        !currentVersion.present || currentVersion.value != request.version) {
        disposeInventory(&before);
        return INVENTORY_NOT_STARTED;
    }
    Object *display;
    memcpy(&display, (const unsigned char *)array + managed.array_object_header_size() + (size_t)index * sizeof(display), sizeof(display));
    InventoryItem current;
    if (!inventoryItem(display, inventoryAPI.spiritItem, owner.refs[3], inventoryAPI.spirit, &current) ||
        current.instance != request.instance || current.id != request.id) {
        disposeInventory(&before);
        return INVENTORY_NOT_STARTED;
    }
    Object *ignored;
    bool invoked = callChecked(inventoryAPI.destroySpirit, owner.refs[2], (void *[]){display}, &ignored);
    MahjongInventoryObservation after = {0};
    MatchOwner next;
    bool confirmed = observeInventoryOwner(&after, true, &next) && next.count &&
        sameMatchBinding(&inventorySpiritBinding, next) &&
        inventoryExactlyRemoved(selected, after.spiritItems, index);
    disposeInventory(&before);
    disposeInventory(&after);
    return invoked && confirmed ? INVENTORY_CONFIRMED : INVENTORY_UNCONFIRMED;
}
#endif
