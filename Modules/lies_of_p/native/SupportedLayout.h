#ifndef MGT_LOP_SUPPORTED_LAYOUT_H
#define MGT_LOP_SUPPORTED_LAYOUT_H

// Lies of P macOS arm64, Steam 1.14.0 / build 25227444. Unlike symbol
// addresses these structure offsets must be manually revalidated on any
// new game build. See supportedBuild.referenceDirectory/stats.md; not a universal Unreal layout.
#define LOP_STAT_COMPONENT_FLAGS_OFFSET 0x88u
#define LOP_STAT_COMPONENT_OWNER_OFFSET 0xa0u
#define LOP_STAT_COMPONENT_LIST_OFFSET 0xe0u
#define LOP_PAWN_SAVE_OFFSET 0x1008u
#define LOP_GAME_DATA_SAVE_OFFSET 0xa0u
#define LOP_PAWN_STAT_COMPONENT_OFFSET 0x8c0u
#define LOP_PAWN_EQUIPMENT_OFFSET 0x8d0u
#define LOP_EQUIPMENT_SLOT_STATE_OFFSET 0x150u
#define LOP_WEAPON_ITEM_SHARPNESS_OFFSET 0xdcu
#define LOP_SAVE_LEVEL_OFFSET 0xa0u
#define LOP_GAME_INSTANCE_STATE_OFFSET 0x1d9u

#endif
