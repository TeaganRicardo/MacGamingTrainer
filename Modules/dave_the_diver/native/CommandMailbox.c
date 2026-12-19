#include <mach-o/dyld.h>
#include <math.h>
#include <string.h>
#include "DaveRuntime.h"
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"

#define MGT_MAILBOX_IMAGE_NAME "DAVE THE DIVER"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

enum { INVALID_PACKET = -1000, READBACK_FAILED = -1001, SPEED = DAVE_SLOW | DAVE_FAST };
static DaveRuntime runtime;
static uint8_t active;
static uint64_t diver, weapon;
static int32_t floor_rounds;
static DaveFrame observed;

static uint8_t available(DaveFrame frame) {
    uint8_t mask = frame.time_scale == 1 || (active & SPEED) ? SPEED : 0;
    if (frame.diver && frame.oxygen > 0 && frame.oxygen <= frame.capacity && isfinite(frame.capacity)) {
        mask |= DAVE_OXYGEN;
        if (frame.weapon && frame.ammo >= 0 && frame.ammo <= frame.magazine &&
            (frame.ammo > 0 || (active & DAVE_AMMO))) mask |= DAVE_AMMO;
    }
    return mask;
}

static float ownedScale(void) { return active & DAVE_SLOW ? 0.5f : 1.5f; }

static void reset(void) {
    if ((active & SPEED) && runtime.read().time_scale == ownedScale()) runtime.scale(1);
    active = 0;
    observed = (DaveFrame){0};
}

/* Never revive the diver, refill a replacement gun, or fight a game pause.
 * Retire a lock immediately if the engine does not confirm the change. */
static void maintain(void) {
    if (!active) return;
    DaveFrame frame = runtime.read();
    if ((active & SPEED) && frame.time_scale != ownedScale()) active &= ~SPEED;
    if (frame.diver != diver) active &= SPEED;
    if (frame.weapon != weapon || floor_rounds > frame.magazine) active &= ~DAVE_AMMO;
    active &= available(frame);
    if ((active & DAVE_OXYGEN) && frame.oxygen < frame.capacity) {
        runtime.refill(diver, frame.capacity);
        frame = runtime.read();
        if (frame.diver != diver || frame.oxygen != frame.capacity) active &= ~DAVE_OXYGEN;
    }
    if ((active & DAVE_AMMO) && frame.ammo < floor_rounds) {
        if (frame.diver == diver && frame.weapon == weapon && (available(frame) & DAVE_AMMO))
            runtime.reload(diver, weapon, floor_rounds);
        frame = runtime.read();
        if (frame.diver != diver || frame.weapon != weapon || frame.ammo < floor_rounds) active &= ~DAVE_AMMO;
    }
}

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == INVALID_PACKET; }
static int mgtMailboxIsReady(void) { return runtime.read != NULL; }

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    const uint8_t *packet = (const uint8_t *)request->source;
    if (request->length != 3 || packet[0] != 0xd4 || packet[2] > 1 ||
        (packet[1] != 0 && packet[1] != DAVE_OXYGEN && packet[1] != DAVE_AMMO &&
         packet[1] != DAVE_SLOW && packet[1] != DAVE_FAST && packet[1] != DAVE_RESET) ||
        ((packet[1] == 0 || packet[1] == DAVE_RESET) && packet[2])) {
        finishRequest(lease, request, MGT_MAILBOX_ERROR, INVALID_PACKET, "invalid", 7, started);
        return;
    }
    uint8_t bit = packet[1], enable = packet[2];
    DaveFrame frame = runtime.read();
    bool accepted = true;
    bool releasing = (active & SPEED) && frame.time_scale == ownedScale() &&
        (bit == DAVE_RESET || (!enable && (bit & SPEED) && (active & bit)));
    if (bit == DAVE_RESET) {
        reset();
    } else if (bit != 0) {
        accepted = (available(frame) & bit) != 0;
        if (bit == DAVE_OXYGEN || bit == DAVE_AMMO) accepted &= frame.diver == observed.diver;
        if (bit == DAVE_AMMO) accepted &= frame.weapon == observed.weapon;
        if (accepted && (bit & SPEED)) {
            if (enable || (active & bit)) {
                active &= ~SPEED;
                if (enable) active |= bit;
                runtime.scale(enable ? ownedScale() : 1);
            }
        } else if (accepted && enable) {
            diver = frame.diver;
            if (bit == DAVE_AMMO && !(active & bit)) {
                weapon = frame.weapon;
                floor_rounds = frame.ammo;
            }
            active |= bit;
        } else if (accepted) {
            active &= ~bit;
        }
    }
    maintain();
    observed = runtime.read();
    uint8_t mask = available(observed);
    if (accepted && bit && (((active & bit) != 0) != enable ||
        (releasing && observed.time_scale != 1))) {
        finishRequest(lease, request, MGT_MAILBOX_ERROR, READBACK_FAILED, "readback", 8, started);
        return;
    }
    char reply[48];
    int length = snprintf(reply, sizeof(reply), "[212,%u,%u,%u,%u,%u]", bit, enable, accepted, mask, active);
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)length, started);
}

static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                          uint32_t owner, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) {
        close(fd);
        if (wake >= 0) close(wake);
        return rc;
    }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) {
        if (wake >= 0) close(wake);
        return rc;
    }
    installing = 1;
    reset();
    MailboxLease candidate = {slot, hi, lo};
    return mgtMailboxFinishInstallWithWake(&candidate, wake, 0);
}

#include "MailboxRendezvous.h"

EXPORT int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size) {
    if (!pthread_main_np() || runtime.read || !api.read || !api.refill || !api.reload || !api.scale)
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Dave runtime");
    if (mgtMailboxVerifyImage((uintptr_t)_dyld_get_image_header(0), CPU_TYPE_ARM64, 0,
                              mgt_rdv_game_uuid, MGT_SUPPORTED_GAME_DESCRIPTION, diagnostic, size))
        return INSTALL_FAILURE;
    runtime = api;
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) runtime = (DaveRuntime){0};
    return rc;
}

EXPORT void MGTDaveUpdate(void) {
    if (!pthread_main_np() || !runtime.read || in_pump || installing) return;
    MGTMailboxSlot *slot = active_lease.slot;
    if (active && (!slot || mgt_mailbox_flags(slot) || process_tainted || !producerAlive(slot->producer_pid)))
        reset();
    maintain();
    mgtCommandMailboxPump();
}
