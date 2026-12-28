/* Disposable Dead Cells consumer for an owned Intel process. Core's real
 * rendezvous, descriptor transfer, control sub-op (clean revert), claim,
 * completion and wake path, with the 5-argument MGTCommandMailboxBootstrap
 * overlay handoff and a full 84-token lock and owner-bearing receipt over a synthetic run. */
#include "MailboxExports.h"
#include "MailboxRendezvousProtocol.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedDeadCells"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

enum { NOT_IN_RUN = -1100, MALFORMED = -1102, LAYOUT_MISMATCH = -1104, WRITE_UNCONFIRMED = -1105,
       NOT_STARTED = -1106 };
static int32_t money = 606, cells = 1, curse = 3, stopped, invincible, infinite_gold, generation;
static int32_t healings = 2, cells_multiplier = 1, ammo_current = 7;
static int32_t game_speed = 100, movement_speed = 100, damage_multiplier = 100;
static int32_t metric_owner, metric_run, owner_serial;
static int32_t factor_locks[3];
static double game_time = 321.25, hero_infection = 12.5;
static char mutations[64] = "-";
static unsigned delivered;
static int installed;

static int present(const char *name) { return access(name, F_OK) == 0; }
static int mgtMailboxIsReady(void) { return installed; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == NOT_IN_RUN || status == MALFORMED || status == LAYOUT_MISMATCH || status == NOT_STARTED;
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

static int supported_operation(int32_t op) {
    return op == 0 || op == 1 || op == 2 || op == 10 || op == 11 || op == 12 || op == 13
        || op == 102 || op == 103 || op == 111 || op == 112 || op == 125 || op == 136 || op == 142
        || op == 171;
}

/* The scoped numeric operations this fixture implements each carry the
 * actual current native owner in the existing target word. */
static int scoped_operation(int32_t op) { return op == 1 || op == 2 || op == 10 || op == 11 || op == 12; }

static int refused(MailboxLease *lease, const MGTMailboxRequest *request, const int32_t *header,
                   size_t length, uint64_t started) {
    int status = 0;
    int32_t op = header[1], value = header[2], target = header[4];
    if (header[0] <= 0 || (uint64_t)header[0] != request->sequence || length < 20) status = MALFORMED;
    else if (!supported_operation(op)) status = MALFORMED;
    else if (op == 1 && (value < 0 || value > 99999999)) status = MALFORMED;
    else if ((op == 2 || op == 10) && (value < 0 || value > 99999)) status = MALFORMED;
    else if (op == 11 && (value < 0 || value > 50000)) status = MALFORMED;
    else if (op == 12 && (value < 0 || value > 60480000)) status = MALFORMED;
    else if ((op == 13 || op == 125 || op == 136) && (value < 0 || value > 1)) status = MALFORMED;
    else if (op == 171 && (value < 0 || value > 12 || target != 2)) status = MALFORMED;
    else if (op != 142 && op != 171 && !scoped_operation(op) && target != 0) status = MALFORMED;
    else if (op == 171 && length != 20) status = MALFORMED;
    else if ((op == 111 || op == 112) && length != 20) status = MALFORMED;
    else if (op == 142 && length != 24) status = MALFORMED;
    else if (present("menu")) status = NOT_IN_RUN;
    else if (present("stalled")) status = NOT_STARTED;
    else if (present("layout")) status = LAYOUT_MISMATCH;
    if (status == NOT_IN_RUN) { metric_owner = 0; metric_run = 0; }
    if (status) refuse(lease, request, status, started);
    return status;
}

static char receipt[4096];
static size_t used;

static void token(const char *text) {
    if (used) receipt[used++] = '\037';
    used += (size_t)snprintf(receipt + used, sizeof(receipt) - used, "%s", text);
}

static void integer(int32_t value) {
    char text[32];
    snprintf(text, sizeof(text), "%d", value);
    token(text);
}

static void number(double value) {
    char text[64];
    snprintf(text, sizeof(text), "%.17g", value);
    token(text);
}

static void boolean(int value) { token(value ? "true" : "false"); }

static void build_receipt(int32_t sequence, int32_t run, const char *outcome, const char *detail) {
    used = 0;
    integer(sequence);
    integer(run);
    integer(money);
    integer(cells);
    integer(40);
    integer(90);
    integer(100);
    integer(healings);
    integer(1);
    integer(1);
    integer(1);
    integer(curse);
    number(hero_infection);
    number(game_time);
    boolean(stopped);
    boolean(0);
    number(game_speed / 100.0);
    boolean(0);
    boolean(0);
    boolean(invincible);
    boolean(0);
    boolean(0);
    boolean(0);
    boolean(0);
    boolean(0);
    boolean(0);
    boolean(infinite_gold);
    boolean(0);
    boolean(0);
    integer(4);
    integer(0);
    integer(0);
    integer(0);
    integer(0);
    integer(0);
    integer(generation);
    for (int rune = 0; rune < 4; ++rune) {
        boolean(1);
        boolean(0);
        boolean(0);
    }
    integer(-1);
    integer(0);
    integer(0);
    boolean(0);
    number(movement_speed / 100.0);
    number(damage_multiplier / 100.0);
    integer(cells_multiplier);
    integer(-1);
    integer(-1);
    integer(-1);
    boolean(0);
    integer(0);
    boolean(0);
    boolean(0);
    token("-");
    token("0");
    token(outcome);
    token(detail);
    token("PrisonStart");
    integer(35);
    token("-");
    token("-");
    boolean(0);
    token("-,RiseOfTheGiant");
    token(mutations);
    char weapon[160];
    snprintf(weapon, sizeof(weapon), "2:QuickSword:2:-,QualityUp,Fire:-,Inactive1:%d,12:-,Fire,Freeze",
             ammo_current);
    token(weapon);
    token("-");
    token("-");
    token("-");
    token("-");
    token("-");
    boolean(1);
    token("-");
    token("-");
    char locks[128], owner[32];
    snprintf(locks, sizeof(locks), "L,0,0,0,0,0,%d,%d,%d",
             factor_locks[0], factor_locks[1], factor_locks[2]);
    token(locks);
    snprintf(owner, sizeof(owner), "O,%d", metric_owner);
    token(owner);
}

static void unconfirmed(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    printf("delivered %u\n", ++delivered);
    finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, WRITE_UNCONFIRMED, "readback", 8, started);
}

/* Finish a command only once the test has killed the worker that sent it. */
static void holdForLostWorker(void) {
    if (!present("hold")) return;
    printf("holding\n");
    while (present("hold")) usleep(1000);
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    int32_t header[5];
    if (request->length < sizeof(header)) {
        refuse(lease, request, MALFORMED, started);
        return;
    }
    memcpy(header, request->source, sizeof(header));
    if (refused(lease, request, header, request->length, started)) return;
    if (!generation) generation = header[0];
    int32_t run = present("newrun") ? 13 : 12;
    // The owned stand-in has exactly one native value owner per run. Like
    // the overlay, it has a stable positive generation until replacement.
    if (metric_owner == 0 || metric_run != run) {
        metric_run = run;
        metric_owner = ++owner_serial;
    }
    int32_t op = header[1], value = header[2], target = header[4];
    const char *outcome = "blocked";
    char detail[64] = "-";
    if (op != 0 && header[3] == run) {
        if (scoped_operation(op) && target != metric_owner) {
            outcome = "stale_metric_owner";
        } else if (op == 1) {
            if (!present("ignore")) money = value;
            if (money != value) { unconfirmed(lease, request, started); return; }
        } else if (op == 2) {
            cells = value;
        } else if (op == 10) {
            curse = value;
        } else if (op == 11) {
            hero_infection = (double)value / 100.0;
        } else if (op == 12) {
            if (!present("ignore")) game_time = (double)value / 100.0;
            if (game_time != (double)value / 100.0) { unconfirmed(lease, request, started); return; }
        } else if (op == 13) {
            if (!present("ignore")) stopped = value;
            if (stopped != value) { unconfirmed(lease, request, started); return; }
        } else if (op == 125) {
            if (!present("ignore")) invincible = value;
            if (invincible != value) { unconfirmed(lease, request, started); return; }
        } else if (op == 136) {
            if (!present("ignore")) infinite_gold = value;
            if (infinite_gold != value) { unconfirmed(lease, request, started); return; }
        } else if (op == 111) {
            outcome = "ok";
        } else if (op == 112) {
            outcome = "ok";
            healings = 3;
        } else if (op == 102 || op == 103) {
            char name[32] = {0};
            size_t length = request->length - 20;
            if (length > 0 && length < sizeof(name)) memcpy(name, request->source + 20, length);
            if (op == 102 && strcmp(name, "Frenzy") == 0) strcpy(mutations, "-,Frenzy");
            else if (op == 103 && strcmp(name, "Frenzy") == 0) strcpy(mutations, "-");
            outcome = "ok";
        } else if (op == 171) {
            ammo_current = value;
            outcome = "ok";
        } else if (op == 142) {
            stopped = value & 1;
            game_speed = target & 0x1ff;
            movement_speed = (target >> 9) & 0x1ff;
            damage_multiplier = (target >> 18) & 0x1ff;
            cells_multiplier = ((value >> 24) & 0x1f) + 1;
            int32_t loot;
            memcpy(&loot, request->source + 20, sizeof(loot));
            factor_locks[0] = movement_speed != 100 || (loot & (1 << 21)) ? movement_speed + 1 : 0;
            factor_locks[1] = damage_multiplier != 100 || (loot & (1 << 22)) ? damage_multiplier + 1 : 0;
            factor_locks[2] = cells_multiplier != 1 || (loot & (1 << 23)) ? cells_multiplier + 1 : 0;
            outcome = "ok";
        }
    }
    build_receipt(header[0], run, outcome, detail);
    printf("delivered %u\n", ++delivered);
    holdForLostWorker();
    // Corrupt the owner token itself; merely truncating optional trailers
    // could accidentally leave a valid legacy receipt.
    if (present("garble")) receipt[used - 1] = '!';
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, receipt, used, started);
}

static void frame(void) {
    if (present("done")) {
        printf("done %u %d\n", delivered, money);
        exit(0);
    }
    if (atomic_load(&mgt_rdv_pending)) mgtRdvDrainMainThread();
    if (active_lease.slot) {
        mgtCommandMailboxPump();
        /* A test-owned one-shot datagram on the same installed socket as the
         * real command completion wake; no receipt or mutation accompanies it. */
        if (unlink("runtime-ready-wake") == 0) {
            mgtMailboxSignalEvent(MGT_MAILBOX_WAKE_RUNTIME_READY);
            puts("runtime ready wake");
        }
    }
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
