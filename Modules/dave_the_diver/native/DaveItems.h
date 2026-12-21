#ifndef MGT_DAVE_ITEMS_H
#define MGT_DAVE_ITEMS_H

#include <ctype.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Structured JSON commands for Dave the Diver live item quantity editing.
// Dispatched ahead of daveCommand() when request->source[0] == '{', keeping
// the existing 12-byte (0xd9) scalar command path completely untouched.
//
// Runtime catalog note (v1.0.6.790.mac):
//   DataManager.ItemBaseDataDic is Dictionary<int, DR.IItemBase> with 2119
//   entries: 1181 genuine DR.Items and 938 heterogeneous subclasses (e.g.
//   Mima_*_Mandoo_Name 1070001~1070008 and DR.RoeItem 1511xxx). Always verify
//   il2cpp_object_get_class(obj) == DR.Items before reading DR.Items fields.

typedef enum {
    DAVE_ITEM_KIND_INVALID = 0,
    DAVE_ITEM_KIND_INGREDIENT = 1,
    DAVE_ITEM_KIND_ITEM = 2
} DaveItemKind;

typedef struct {
    int32_t item_id;
    DaveItemKind kind;
    const char *group;
    const char *text_id;
    const char *name_en;
    const char *name_zh;
    int32_t count;
    int32_t max_count;
    bool is_use;
} DaveItemEntry;

typedef struct {
    // Populate up to max_entries matching optional group/search filters.
    // Returns number of written entries, or -1 if runtime data is not ready.
    int (*listItems)(const char *group, const char *search,
                     DaveItemEntry *out, int max_entries);
    // Set live quantity for item_id/kind. Returns 0 on success, 1 if invalid,
    // or -1 if runtime data is not ready.
    int (*setItemCount)(int32_t item_id, DaveItemKind kind, int32_t count,
                        int32_t *previous_out, int32_t *new_out);
} DaveItemRuntime;

static DaveItemRuntime daveItemRuntime;
static _Thread_local bool daveInEditorWrite;

static inline bool daveItemIsDRItems(const void *objClass, const void *drItemsClass) {
    return objClass != NULL && drItemsClass != NULL && objClass == drItemsClass;
}

// When multiple ItemBaseDataDic rows map ItemDataID == Ingredient.TID,
// prefer ItemType == 4 (ingredient display entry) over secondary mappings
// such as ItemType == 18 (seahorse race).
static inline bool daveItemPreferNameCandidate(bool hasCurrent, int32_t currentType, int32_t candidateType) {
    if (!hasCurrent) return true;
    return currentType != 4 && candidateType == 4;
}

// Source-group classification matching slice2_grouping_spec.json (v1.0.6.790.mac).
static inline const char *daveIngredientGroup(int32_t ingType, bool isDlc, bool hasCropId, const char *textId) {
    if (hasCropId) return "farm_crops";
    if (ingType == 87) return "farm_feed";
    if (ingType == 88) return "system_only";
    if (ingType == 3) return isDlc ? "seasonings_and_spices_dlc" : "seasonings_and_spices_base";
    if (ingType == 2) return isDlc ? "plants_and_vegetables_dlc" : "plants_and_vegetables_base";
    if (ingType == 1) return isDlc ? "fish_special_dlc" : "fish_special_base";
    if (isDlc && textId && strstr(textId, "Meat")) return "jungle_meat";
    if (ingType == 0) return isDlc ? "fish_and_meat_dlc" : "fish_and_meat_base";
    return "system_only";
}

static inline const char *daveExtraItemGroup(int32_t itemType, int32_t categoryType, bool isDlc) {
    if (categoryType == 7) return "furniture_and_decor";
    if (categoryType == 5 && isDlc) return "herbs_and_consumables_dlc";
    if (categoryType == 4 && isDlc) return "jungle_insects_and_critters";
    if (itemType == 20) return "mima_dumplings";
    if (itemType == 17) return "seaweeds_and_corals";
    if (itemType == 23) return "potions_and_bait";
    if (itemType == 80 || categoryType == 6) return "farm_seeds_tools_and_supplies";
    if (itemType == 7) return "charms_memory_and_misc_gear";
    if (itemType == 1 || categoryType == 1) return "diving_loot_and_materials";
    return "uncategorized_item";
}

static bool daveJsonSkipString(const char **cursor, const char *end) {
    const char *p = *cursor;
    if (p >= end || *p != '"') return false;
    ++p;
    while (p < end) {
        if (*p == '\\') {
            if (p + 1 >= end) return false;
            p += 2;
        } else if (*p == '"') {
            *cursor = p + 1;
            return true;
        } else {
            ++p;
        }
    }
    return false;
}

static bool daveJsonDecodeStringToken(const char *start, const char *end, char *out, size_t cap) {
    if (start >= end || *start != '"') return false;
    const char *p = start + 1;
    size_t i = 0;
    while (p < end && *p != '"') {
        char ch = *p++;
        if (ch == '\\') {
            if (p >= end) return false;
            char esc = *p++;
            switch (esc) {
                case '"': ch = '"'; break;
                case '\\': ch = '\\'; break;
                case '/': ch = '/'; break;
                case 'b': ch = '\b'; break;
                case 'f': ch = '\f'; break;
                case 'n': ch = '\n'; break;
                case 'r': ch = '\r'; break;
                case 't': ch = '\t'; break;
                default: return false;
            }
        }
        if (i + 1 >= cap) return false;
        out[i++] = ch;
    }
    if (p >= end || *p != '"') return false;
    out[i] = '\0';
    return true;
}

// Scan only top-level keys of a JSON object, skipping string values and nested containers.
static bool daveJsonFindKey(const char *json, size_t len, const char *key, const char **val_out) {
    const char *p = json;
    const char *end = json + len;
    while (p < end && isspace((unsigned char)*p)) ++p;
    if (p >= end || *p != '{') return false;
    ++p;

    while (p < end) {
        while (p < end && isspace((unsigned char)*p)) ++p;
        if (p >= end || *p == '}') return false;
        if (*p == ',') { ++p; continue; }
        if (*p != '"') return false;

        const char *keyStart = p;
        if (!daveJsonSkipString(&p, end)) return false;
        char candidate[64];
        bool match = daveJsonDecodeStringToken(keyStart, p, candidate, sizeof(candidate))
                     && strcmp(candidate, key) == 0;

        while (p < end && isspace((unsigned char)*p)) ++p;
        if (p >= end || *p != ':') return false;
        ++p;
        while (p < end && isspace((unsigned char)*p)) ++p;
        if (p >= end) return false;

        if (match) {
            *val_out = p;
            return true;
        }

        // Skip value at top level.
        if (*p == '"') {
            if (!daveJsonSkipString(&p, end)) return false;
        } else if (*p == '{' || *p == '[') {
            int depth = 0;
            do {
                if (*p == '"') {
                    if (!daveJsonSkipString(&p, end)) return false;
                    continue;
                }
                if (*p == '{' || *p == '[') ++depth;
                else if (*p == '}' || *p == ']') --depth;
                ++p;
            } while (p < end && depth > 0);
            if (depth != 0) return false;
        } else {
            while (p < end && *p != ',' && *p != '}') ++p;
        }
    }
    return false;
}

static bool daveJsonReadString(const char *json, size_t len, const char *key, char *out, size_t cap) {
    const char *v = NULL;
    if (!daveJsonFindKey(json, len, key, &v) || *v != '"') return false;
    return daveJsonDecodeStringToken(v, json + len, out, cap);
}

static bool daveJsonReadInt(const char *json, size_t len, const char *key, int32_t *out) {
    const char *v = NULL;
    if (!daveJsonFindKey(json, len, key, &v)) return false;
    if (*v != '-' && !isdigit((unsigned char)*v)) return false;
    char *after = NULL;
    long parsed = strtol(v, &after, 10);
    if (after == v || parsed < INT32_MIN || parsed > INT32_MAX) return false;
    const char *end = json + len;
    if (after < end && !isspace((unsigned char)*after) && *after != ',' && *after != '}') return false;
    *out = (int32_t)parsed;
    return true;
}

static bool daveJsonAppendEscaped(char *buf, size_t cap, size_t *pos, const char *text) {
    if (!text) text = "";
    for (const char *p = text; *p; ++p) {
        unsigned char c = (unsigned char)*p;
        if (c == '"' || c == '\\') {
            if (*pos + 2 >= cap) return false;
            buf[(*pos)++] = '\\';
            buf[(*pos)++] = (char)c;
        } else if (c < 0x20) {
            if (*pos + 1 >= cap) return false;
            buf[(*pos)++] = ' ';
        } else {
            if (*pos + 1 >= cap) return false;
            buf[(*pos)++] = (char)c;
        }
    }
    return true;
}

static int daveItemError(char *reply, size_t cap, size_t *out_len, const char *code) {
    int n = snprintf(reply, cap, "{\"ok\":false,\"error\":\"%s\"}", code);
    if (n < 0 || (size_t)n >= cap) return -1;
    *out_len = (size_t)n;
    return 0;
}

static int daveItemCommand(const uint8_t *source, size_t length, char *reply, size_t capacity, size_t *out_length) {
    if (!source || !reply || !out_length || capacity < 64 || length == 0 || length > 4096)
        return -1;
    char req[4097];
    memcpy(req, source, length);
    req[length] = '\0';

    char cmd[32] = {0};
    if (!daveJsonReadString(req, length, "cmd", cmd, sizeof(cmd)))
        return daveItemError(reply, capacity, out_length, "invalid_request");

    if (!strcmp(cmd, "list_items")) {
        char group[64] = {0};
        char search[128] = {0};
        bool hasGroup = daveJsonReadString(req, length, "group", group, sizeof(group)) && group[0] != '\0';
        bool hasSearch = daveJsonReadString(req, length, "search", search, sizeof(search)) && search[0] != '\0';
        if (!daveItemRuntime.listItems)
            return daveItemError(reply, capacity, out_length, "not_ready");

        enum { MAX_LIST_ITEMS = 2048 };
        DaveItemEntry *entries = calloc(MAX_LIST_ITEMS, sizeof(*entries));
        if (!entries) return daveItemError(reply, capacity, out_length, "out_of_memory");
        int count = daveItemRuntime.listItems(hasGroup ? group : NULL, hasSearch ? search : NULL,
                                              entries, MAX_LIST_ITEMS);
        if (count < 0) {
            free(entries);
            return daveItemError(reply, capacity, out_length, "not_ready");
        }
        const size_t footerReserve = sizeof("],\"truncated\":true}");
        size_t pos = 0;
        int head = snprintf(reply, capacity, "{\"ok\":true,\"items\":[");
        if (head < 0 || (size_t)head + footerReserve > capacity) { free(entries); return -1; }
        pos = (size_t)head;
        bool truncated = false;
        size_t bodyCap = capacity - footerReserve;
        for (int i = 0; i < count; ++i) {
            const DaveItemEntry *e = &entries[i];
            const char *kind = e->kind == DAVE_ITEM_KIND_INGREDIENT ? "ingredient" : "item";
            size_t saved = pos;
            if (i > 0) {
                if (pos + 1 > bodyCap) { pos = saved; truncated = true; break; }
                reply[pos++] = ',';
            }
            int n = snprintf(reply + pos, bodyCap - pos,
                             "{\"item_id\":%d,\"kind\":\"%s\",\"group\":\"",
                             (int)e->item_id, kind);
            if (n < 0 || pos + (size_t)n >= bodyCap) { pos = saved; truncated = true; break; }
            pos += (size_t)n;
            if (!daveJsonAppendEscaped(reply, bodyCap, &pos, e->group)) { pos = saved; truncated = true; break; }
            n = snprintf(reply + pos, bodyCap - pos, "\",\"text_id\":\"");
            if (n < 0 || pos + (size_t)n >= bodyCap) { pos = saved; truncated = true; break; }
            pos += (size_t)n;
            if (!daveJsonAppendEscaped(reply, bodyCap, &pos, e->text_id)) { pos = saved; truncated = true; break; }
            n = snprintf(reply + pos, bodyCap - pos, "\",\"name_en\":\"");
            if (n < 0 || pos + (size_t)n >= bodyCap) { pos = saved; truncated = true; break; }
            pos += (size_t)n;
            if (!daveJsonAppendEscaped(reply, bodyCap, &pos, e->name_en)) { pos = saved; truncated = true; break; }
            n = snprintf(reply + pos, bodyCap - pos, "\",\"name_zh\":\"");
            if (n < 0 || pos + (size_t)n >= bodyCap) { pos = saved; truncated = true; break; }
            pos += (size_t)n;
            if (!daveJsonAppendEscaped(reply, bodyCap, &pos, e->name_zh)) { pos = saved; truncated = true; break; }
            n = snprintf(reply + pos, bodyCap - pos,
                         "\",\"count\":%d,\"max_count\":%d,\"is_use\":%s}",
                         (int)e->count, (int)e->max_count, e->is_use ? "true" : "false");
            if (n < 0 || pos + (size_t)n >= bodyCap) { pos = saved; truncated = true; break; }
            pos += (size_t)n;
        }
        free(entries);
        int tail = truncated
            ? snprintf(reply + pos, capacity - pos, "],\"truncated\":true}")
            : snprintf(reply + pos, capacity - pos, "]}");
        if (tail < 0 || pos + (size_t)tail >= capacity) return -1;
        *out_length = pos + (size_t)tail;
        return 0;
    }

    if (!strcmp(cmd, "set_item_count")) {
        int32_t itemId = 0, targetCount = 0;
        char kindStr[24] = {0};
        if (!daveJsonReadInt(req, length, "item_id", &itemId) || itemId <= 0 ||
            !daveJsonReadInt(req, length, "count", &targetCount) || targetCount < 0 || targetCount > 999999 ||
            !daveJsonReadString(req, length, "kind", kindStr, sizeof(kindStr)))
            return daveItemError(reply, capacity, out_length, "invalid_request");
        DaveItemKind kind = !strcmp(kindStr, "ingredient") ? DAVE_ITEM_KIND_INGREDIENT
                          : !strcmp(kindStr, "item") ? DAVE_ITEM_KIND_ITEM
                          : DAVE_ITEM_KIND_INVALID;
        if (kind == DAVE_ITEM_KIND_INVALID)
            return daveItemError(reply, capacity, out_length, "invalid_request");
        if (!daveItemRuntime.setItemCount)
            return daveItemError(reply, capacity, out_length, "not_ready");
        int32_t prev = 0, applied = 0;
        int rc = daveItemRuntime.setItemCount(itemId, kind, targetCount, &prev, &applied);
        if (rc < 0) return daveItemError(reply, capacity, out_length, "not_ready");
        if (rc > 0) return daveItemError(reply, capacity, out_length, "invalid_request");
        int n = snprintf(reply, capacity,
                         "{\"ok\":true,\"item_id\":%d,\"previous_count\":%d,\"new_count\":%d}",
                         (int)itemId, (int)prev, (int)applied);
        if (n < 0 || (size_t)n >= capacity) return -1;
        *out_length = (size_t)n;
        return 0;
    }

    return daveItemError(reply, capacity, out_length, "invalid_request");
}

#endif
