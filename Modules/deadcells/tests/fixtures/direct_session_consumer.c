/* Disposable Dead Cells consumer for an owned Intel process. Core's real
 * rendezvous, descriptor transfer, claim, completion and wake path, with the
 * Direct packet and 82-token receipt of CommandMailbox.c over a synthetic run.
 * A file in the working directory selects each case. */
#include "MailboxExports.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedDeadCells"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

enum { NOT_IN_RUN = -1100, UNSUPPORTED = -1101, MALFORMED = -1102, INVALID_VALUE = -1103,
       LAYOUT_MISMATCH = -1104, WRITE_UNCONFIRMED = -1105 };
static int32_t money = 606, stopped, generation;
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
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, 0);
}

#include "MailboxRendezvous.h"

static void refuse(MailboxLease *lease, const MGTMailboxRequest *request, int status, uint64_t started) {
    printf("declined %d\n", status);
    finishRequest(lease, request, MGT_MAILBOX_ERROR, status, "refused", 7, started);
}

/* Nonzero when the packet is refused; the refusal is already completed. */
static int refused(MailboxLease *lease, const MGTMailboxRequest *request, const int32_t *header, uint64_t started) {
    int status = 0;
    if (header[0] <= 0 || (uint64_t)header[0] != request->sequence || header[4]) status = MALFORMED;
    else if (header[1] != 0 && header[1] != 1 && header[1] != 12 && header[1] != 13) status = UNSUPPORTED;
    else if (header[1] == 1 && (header[2] < 0 || header[2] > 99999999)) status = INVALID_VALUE;
    else if (header[1] == 12 && (header[2] < 0 || header[2] > 60480000)) status = INVALID_VALUE;
    else if (header[1] == 13 && (header[2] < 0 || header[2] > 1)) status = INVALID_VALUE;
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
        int confirmed;
        if (header[1] == 1) {
            if (!present("ignore")) money = header[2];
            confirmed = money == header[2];
        } else if (header[1] == 12) {
            if (!present("ignore")) game_time = (double)header[2] / 100;
            confirmed = game_time == (double)header[2] / 100;
        } else {
            if (!present("ignore")) stopped = header[2];
            confirmed = stopped == header[2];
        }
        if (!confirmed) {
            printf("delivered %u\n", ++delivered);
            finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, WRITE_UNCONFIRMED, "readback", 8, started);
            return;
        }
    }
    char receipt[640];
    int used = snprintf(receipt, sizeof(receipt), "%d %d %d 1 40 90 100", header[0], run, money);
    for (int index = 5; index < 60; ++index) {
        char *end = receipt + used;
        size_t left = sizeof(receipt) - (size_t)used;
        if (index == 9) used += snprintf(end, left, " 3");
        else if (index == 11) used += snprintf(end, left, " %.17g", game_time);
        else if (index == 12) used += snprintf(end, left, " %s", stopped ? "true" : "false");
        else if (index == 33) used += snprintf(end, left, " %d", generation);
        else used += snprintf(end, left, " -");
    }
    used += snprintf(receipt + used, sizeof(receipt) - (size_t)used,
                     " - - blocked - PrisonStart 35 - - false - - - - - - - - - - -");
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

/* The shipping entry point and signature, called by the candidate at
 * SDL_GL_SwapWindow's entry on the main thread. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    void (**hook)(void) = dlsym(RTLD_MAIN_ONLY, "mailbox_frame");
    if (base != (uintptr_t)_dyld_get_image_header(0) || !hook || !pthread_main_np() || present("refuse"))
        return INSTALL_FAILURE;
    if (present("restart")) return INSTALL_RESTART_REQUIRED;
    *hook = frame;
    installed = 1;
    printf("bootstrapped\n");
    /* The hook is in place; only the channel may be missing. */
    return present("nochannel") || mgtRdvStart(socket_path, output, capacity) != 0 ? -3 : 0;
}
