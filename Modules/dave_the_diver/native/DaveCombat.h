#include "DaveDamage.h"
#include "DaveFish.h"
#include "DaveHarpoon.h"

static void bindCombat(const Image *game, const Image *core, Class *object) {
    (void)object;
    bindDamage(game);
    bindFish(game);
    bindHarpoon(game, core);
}

static void readCombat(Scene *s, DaveFrame *f) {
    if (!s->locks || (s->locks & DAVE_POWER)) readPower(s, f);
    if (harpoon.ready) f->supported |= DAVE_HARPOON;
    if (fishAPI.ready) f->supported |= DAVE_FREEZE;
}
