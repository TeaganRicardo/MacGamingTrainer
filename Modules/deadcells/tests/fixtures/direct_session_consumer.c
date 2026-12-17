/* Disposable Dead Cells consumer for an owned Intel process. Core's real
 * rendezvous, descriptor transfer, control sub-op (clean revert), claim,
 * completion and wake path, with the 5-argument MGTCommandMailboxBootstrap
 * overlay handoff and full 82-token receipt over a synthetic run. */
#include "MailboxExports.h"
#include "MailboxRendezvousProtocol.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedDeadCells"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

enum { NOT_IN_RUN = -1100, UNSUPPORTED = -1101, MALFORMED = -1102, INVALID_VALUE = -1103,
       LAYOUT_MISMATCH = -1104, WRITE_UNCONFIRMED = -1105 };
static int32_t money = 606, stopped, invincible, infinite_gold, generation;
static double game_time = 321.25;
static unsigned delivered;
static int installed;

static int present(const char *name) { return access(name, F_OK) == 0; }
static int mgtMailboxIsReady(void) { return installed; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status <= NOT_IN_RUN && status >= LAYOUT_MISMATCH;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t pid, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    MGTMailboxSlot *slot = NULL;
    if (rc) close(slot_fd);
    else rc = mgtMailboxMapSlotFd(slot_fd, hi, lo, pid, &slot, output, size);
    if (rc) {
        if (wake_fd >= 0) close(wake_fd);
        return rc;
    }
    MailboxLease candidate = { slot, hi, lo };
    installing = 1;
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, 0, pid);
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    (void)payload;
    if (payload_len != 0) return failure(output, capacity, INSTALL_FAILURE, "Unexpected control payload");
    if (f64_out != NULL) *f64_out = 0.0;
    if (subop == 1u) {
        if (u32_out != NULL) *u32_out = 60u;
        printf("reverted 60\n");
        return 0;
    }
    return failure(output, capacity, MGT_RDV_UNSUPPORTED, "Unsupported control subop");
}

#include "MailboxRendezvous.h"

static void refuse(MailboxLease *lease, const MGTMailboxRequest *request, int status, uint64_t started) {
    printf("declined %d\n", status);
    finishRequest(lease, request, MGT_MAILBOX_ERROR, status, "refused", 7, started);
}

static int refused(MailboxLease *lease, const MGTMailboxRequest *request, const int32_t *header, uint64_t started) {
    int status = 0;
    if (header[0] <= 0 || (uint64_t)header[0] != request->sequence || header[4]) status = MALFORMED;
    else if (header[1] != 0 && header[1] != 1 && header[1] != 12 && header[1] != 13
             && header[1] != 125 && header[1] != 136)
        status = UNSUPPORTED;
    else if (header[1] == 1 && (header[2] < 0 || header[2] > 99999999)) status = INVALID_VALUE;
    else if (header[1] == 12 && (header[2] < 0 || header[2] > 60480000)) status = INVALID_VALUE;
    else if ((header[1] == 13 || header[1] == 125 || header[1] == 136) && (header[2] < 0 || header[2] > 1))
        status = INVALID_VALUE;
    else if (present("menu")) status = NOT_IN_RUN;
    else if (present("layout")) status = LAYOUT_MISMATCH;
    if (status) refuse(lease, request, status, started);
    return status;
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    int32_t header[5];
    if (request->length != sizeof(header)) {
        refuse(lease, request, MALFORMED, started);
        return;
    }
    memcpy(header, request->source, sizeof(header));
    if (refused(lease, request, header, started)) return;
    if (!generation) generation = header[0];
    int32_t run = present("newrun") ? 13 : 12;
    if (header[1] != 0 && header[3] == run) {
        int confirmed = 1;
        if (header[1] == 1) {
            if (!present("ignore")) money = header[2];
            confirmed = money == header[2];
        } else if (header[1] == 12) {
            if (!present("ignore")) game_time = (double)header[2] / 100;
            confirmed = game_time == (double)header[2] / 100;
        } else if (header[1] == 13) {
            if (!present("ignore")) stopped = header[2];
            confirmed = stopped == header[2];
        } else if (header[1] == 125) {
            if (!present("ignore")) invincible = header[2];
            confirmed = invincible == header[2];
        } else if (header[1] == 136) {
            if (!present("ignore")) infinite_gold = header[2];
            confirmed = infinite_gold == header[2];
        }
        if (!confirmed) {
            printf("delivered %u\n", ++delivered);
            finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, WRITE_UNCONFIRMED, "readback", 8, started);
            return;
        }
    }
    char receipt[768];
    int used = snprintf(receipt, sizeof(receipt), "%d\037%d\037%d\0371\03740\03790\037100",
                        header[0], run, money);
    for (int index = 5; index < 60; ++index) {
        char *end = receipt + used;
        size_t left = sizeof(receipt) - (size_t)used;
        if (index == 9) used += snprintf(end, left, "\0373");
        else if (index == 11) used += snprintf(end, left, "\037%.17g", game_time);
        else if (index == 12) used += snprintf(end, left, "\037%s", stopped ? "true" : "false");
        else if (index == 17) used += snprintf(end, left, "\037%s", invincible ? "true" : "false");
        else if (index == 24) used += snprintf(end, left, "\037%s", infinite_gold ? "true" : "false");
        else if (index == 33) used += snprintf(end, left, "\037%d", generation);
        else used += snprintf(end, left, "\037-");
    }
    used += snprintf(receipt + used, sizeof(receipt) - (size_t)used,
                     "\037-\037-\037blocked\037-\037PrisonStart\03735\037-\037-\037false\037-\037-\037-\037-\037-\037-\037-\037-\037-\037-\037-");
    printf("delivered %u\n", ++delivered);
    if (present("garble"))
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, receipt, (size_t)used - 2, started);
    else
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, receipt, (size_t)used, started);
}

static void frame(void) {
    if (present("done")) {
        printf("done %u %d\n", delivered, money);
        exit(0);
    }
    if (atomic_load(&mgt_rdv_pending)) mgtRdvDrainMainThread();
    if (active_lease.slot) mgtCommandMailboxPump();
}

/* The shipping 5-argument entry point called at SDL_GL_SwapWindow's entry. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, const char *overlay_path,
                                      char *output, size_t capacity) {
    void (**hook)(void) = dlsym(RTLD_MAIN_ONLY, "mailbox_frame");
    if (base != (uintptr_t)_dyld_get_image_header(0) || !hook || !pthread_main_np() || present("refuse"))
        return INSTALL_FAILURE;
    if (overlay_path == NULL || overlay_path[0] != '/') return INSTALL_FAILURE;
    int fd = open(overlay_path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return INSTALL_FAILURE;
    char magic[4] = {0};
    ssize_t n = read(fd, magic, sizeof(magic));
    close(fd);
    if (n != 4 || memcmp(magic, "HLB\x04", 4) != 0) return INSTALL_FAILURE;
    if (present("restart")) return INSTALL_RESTART_REQUIRED;
    *hook = frame;
    installed = 1;
    printf("bootstrapped\n");
    return present("nochannel") || mgtRdvStart(socket_path, output, capacity) != 0 ? -3 : 0;
}
