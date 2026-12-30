#ifndef MGT_MAHJONG_META_GUARD_POLICY_H
#define MGT_MAHJONG_META_GUARD_POLICY_H
#include <stdbool.h>
#include <stdint.h>

// Exact return addresses of four verified local progression cost calls.
// Ordinary balance eligibility checks and native purchase effects remain stock.
static bool metaPurchaseDebit(uintptr_t caller, int32_t token, int32_t delta) {
    if (delta >= 0) return false;
    switch (caller) {
        case 0x375c078: return token == 3; // UnlockLingYongByLowToken
        case 0x37e9328: return token == 3; // TalentManager.OnClickUpgrade
        case 0x3e192cc:                  // CharacterLevelChooseCtrl.OnJinPoJieSuoClick
        case 0x3e1eaac: return token == 4; // CharacterLevelDetailCtrl.OnUpgradeItemClick
        default: return false;
    }
}
#endif
