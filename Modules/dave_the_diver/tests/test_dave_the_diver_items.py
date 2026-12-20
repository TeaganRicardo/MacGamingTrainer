"""Unit checks for Dave the Diver live item editor JSON protocol, subclass guard, and source groups."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
SPEC = Path("/private/tmp/dave-live-catalog-probe/slice2_grouping_spec.json")

C_HARNESS = r"""
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "DaveItems.h"

static int g_carrot_count = 3;

static int mockList(const char *group, const char *search, DaveItemEntry *out, int max_entries) {
    (void)max_entries;
    int n = 0;
    DaveItemEntry rows[] = {
        {1027001, DAVE_ITEM_KIND_INGREDIENT, "farm_crops", "Carrot_Name", g_carrot_count, 9999, true},
        {1017301, DAVE_ITEM_KIND_ITEM, "mima_dumplings", "Mima_Wakame_Mandoo_Name", 2, 9999, true},
        {41010504, DAVE_ITEM_KIND_ITEM, "herbs_and_consumables_dlc", "AntidoteHerb", 5, 9999, true},
    };
    for (int i = 0; i < 3; ++i) {
        if (group && strcmp(rows[i].group, group) != 0) continue;
        if (search && !strstr(rows[i].text_id, search)) continue;
        out[n++] = rows[i];
    }
    return n;
}

static int mockSet(int32_t item_id, DaveItemKind kind, int32_t count, int32_t *prev, int32_t *applied) {
    if (item_id == 1027001 && kind == DAVE_ITEM_KIND_INGREDIENT) {
        *prev = g_carrot_count;
        g_carrot_count = count;
        *applied = g_carrot_count;
        return 0;
    }
    return 1;
}

int main(void) {
    char reply[16384];
    size_t len = 0;

    // 1. Subclass guard: only exact DR.Items class matches.
    int dr_items_tag = 1, roe_item_tag = 2, mima_sub_tag = 3;
    assert(daveItemIsDRItems(&dr_items_tag, &dr_items_tag));
    assert(!daveItemIsDRItems(&roe_item_tag, &dr_items_tag));
    assert(!daveItemIsDRItems(&mima_sub_tag, &dr_items_tag));
    assert(!daveItemIsDRItems(NULL, &dr_items_tag));

    // 2. Name resolution prefers ItemType == 4 over ItemType == 18.
    assert(daveItemPreferNameCandidate(false, 0, 18));
    assert(daveItemPreferNameCandidate(true, 18, 4));
    assert(!daveItemPreferNameCandidate(true, 4, 18));

    // 3. Unbound runtime reports not_ready cleanly.
    const char *list_req = "{\"cmd\":\"list_items\"}";
    assert(daveItemCommand((const uint8_t *)list_req, strlen(list_req), reply, sizeof(reply), &len) == 0);
    assert(strstr(reply, "\"error\":\"not_ready\"") != NULL);

    // 4. Grouping helpers match slice2_grouping_spec.json rules.
    assert(strcmp(daveIngredientGroup(2, false, true, "Carrot_Name"), "farm_crops") == 0);
    assert(strcmp(daveIngredientGroup(87, false, false, "Normal_Catfood_Name"), "farm_feed") == 0);
    assert(strcmp(daveIngredientGroup(3, false, false, "Salt_Name"), "seasonings_and_spices_base") == 0);
    assert(strcmp(daveIngredientGroup(3, true, false, "JungleSpice"), "seasonings_and_spices_dlc") == 0);
    assert(strcmp(daveIngredientGroup(2, true, false, "JunglePlant"), "plants_and_vegetables_dlc") == 0);
    assert(strcmp(daveIngredientGroup(0, true, false, "Jungle_Meat_Deer"), "jungle_meat") == 0);
    assert(strcmp(daveExtraItemGroup(43, 5, true), "herbs_and_consumables_dlc") == 0);
    assert(strcmp(daveExtraItemGroup(20, 0, false), "mima_dumplings") == 0);
    assert(strcmp(daveExtraItemGroup(17, 0, false), "seaweeds_and_corals") == 0);
    assert(strcmp(daveExtraItemGroup(23, 0, false), "potions_and_bait") == 0);
    assert(strcmp(daveExtraItemGroup(71, 7, true), "furniture_and_decor") == 0);

    // 5. Bound runtime list/filter/set roundtrip & validation.
    daveItemRuntime.listItems = mockList;
    daveItemRuntime.setItemCount = mockSet;

    assert(daveItemCommand((const uint8_t *)list_req, strlen(list_req), reply, sizeof(reply), &len) == 0);
    assert(strstr(reply, "Carrot_Name") && strstr(reply, "Mima_Wakame_Mandoo_Name") && strstr(reply, "AntidoteHerb"));

    const char *grp_req = "{\"cmd\":\"list_items\",\"group\":\"herbs_and_consumables_dlc\"}";
    assert(daveItemCommand((const uint8_t *)grp_req, strlen(grp_req), reply, sizeof(reply), &len) == 0);
    assert(strstr(reply, "AntidoteHerb") && !strstr(reply, "Carrot_Name"));

    const char *set_req = "{\"cmd\":\"set_item_count\",\"item_id\":1027001,\"kind\":\"ingredient\",\"count\":25}";
    assert(daveItemCommand((const uint8_t *)set_req, strlen(set_req), reply, sizeof(reply), &len) == 0);
    assert(strcmp(reply, "{\"ok\":true,\"item_id\":1027001,\"previous_count\":3,\"new_count\":25}") == 0);

    const char *bad_req = "{\"cmd\":\"set_item_count\",\"item_id\":1027001,\"kind\":\"unknown\",\"count\":5}";
    assert(daveItemCommand((const uint8_t *)bad_req, strlen(bad_req), reply, sizeof(reply), &len) == 0);
    assert(strstr(reply, "\"error\":\"invalid_request\"") != NULL);

    const char *neg_req = "{\"cmd\":\"set_item_count\",\"item_id\":1027001,\"kind\":\"ingredient\",\"count\":-1}";
    assert(daveItemCommand((const uint8_t *)neg_req, strlen(neg_req), reply, sizeof(reply), &len) == 0);
    assert(strstr(reply, "\"error\":\"invalid_request\"") != NULL);

    printf("dave_items_c_ok\n");
    return 0;
}
"""


def check_c_protocol():
    with tempfile.TemporaryDirectory(prefix="mgt-dave-items-") as tmp:
        src = Path(tmp) / "items_test.c"
        exe = Path(tmp) / "items_test"
        src.write_text(C_HARNESS)
        subprocess.run(
            ["xcrun", "clang", "-std=c11", "-Wall", "-Wextra", "-Werror",
             "-I", str(MODULE / "native"), str(src), "-o", str(exe)],
            check=True,
        )
        out = subprocess.run([str(exe)], check=True, capture_output=True, text=True)
        assert "dave_items_c_ok" in out.stdout


def check_grouping_localization_parity():
    expected_groups = {
        "farm_crops", "farm_feed", "seasonings_and_spices_base", "seasonings_and_spices_dlc",
        "plants_and_vegetables_base", "plants_and_vegetables_dlc", "herbs_and_consumables_dlc",
        "seaweeds_and_corals", "potions_and_bait", "farm_seeds_tools_and_supplies",
        "diving_loot_and_materials", "fish_and_meat_base", "fish_and_meat_dlc",
        "fish_special_base", "fish_special_dlc", "jungle_meat", "jungle_insects_and_critters",
        "charms_memory_and_misc_gear", "furniture_and_decor", "mima_dumplings",
        "system_only", "uncategorized_item",
    }
    if SPEC.is_file():
        spec = json.loads(SPEC.read_text())
        spec_groups = set(spec["ingredient_groups"].keys()) | set(spec["extra_dr_items_groups"].keys())
        assert spec_groups == expected_groups, (spec_groups - expected_groups, expected_groups - spec_groups)
    for lang in ("en", "zh-CN"):
        data = json.loads((MODULE / f"frontend/Presentation/Localization/dave_the_diver.{lang}.json").read_text())
        entries = data["entries"]
        for group in expected_groups:
            key = f"daveTheDiver.items.group.{group}"
            assert key in entries and entries[key].strip(), f"Missing {key} in {lang}"


check_c_protocol()
check_grouping_localization_parity()
print("dave_the_diver_items_ok")
