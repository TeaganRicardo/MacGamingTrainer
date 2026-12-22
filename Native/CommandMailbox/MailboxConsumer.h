/* Game-side command-mailbox consumer shared by every module.
 *
 * A module's CommandMailbox.c includes this inside its consumer build guard,
 * after MailboxExports.h and after it has defined:
 *   - MGT_MAILBOX_IMAGE_NAME: a string literal naming the game image in
 *     diagnostics.
 *   - MailboxLease: a struct with `MGTMailboxSlot *slot` and `uint64_t hi, lo`
 *     members, plus whatever the module's payload runtime needs.
 * The module then defines the two hooks declared below. It owns image
 * verification, its update hook and its payload runtime; this file owns the
 * lease, the per-frame claim and the installation bookkeeping around them.
 *
 * MGT_MAILBOX_RUNTIME_TEST builds the consumer without Mach APIs so tests can
 * drive the pump against a real payload runtime and temporary slots. */
#ifndef MGT_MAILBOX_CONSUMER_H
#define MGT_MAILBOX_CONSUMER_H
#include "MailboxProtocol.h"
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include "Owned/OwnedReceiptRing.h"
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#endif
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum {
    INSTALL_FAILURE = MGT_MAILBOX_INSTALL_FAILURE,
    INSTALL_RESTART_REQUIRED = MGT_MAILBOX_INSTALL_RESTART_REQUIRED
};

/* Whether an ERROR receipt with this status proves the payload never ran. */
static int mgtMailboxStatusProvesUnevaluated(int32_t status);
/* Run one claimed request on the game main thread and complete it through
 * finishRequest. The pump owns in_pump around this call. */
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started);

static MailboxLease active_lease;
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int active_wake_fd = -1;
#endif
static int in_pump;
static int installing;
static _Atomic int process_tainted = 0;
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
static MGTOwnedReceiptRing mgt_receipt_ring = MGT_OWNED_RECEIPT_RING_INITIALIZER;

static MGTOwnedMailboxObservation mgtMailboxQueryReceipt(
    uint64_t hi, uint64_t lo, uint64_t sequence,
    const void *request_id, size_t request_id_length,
    void *bytes, size_t capacity) {
    if (atomic_load_explicit(&process_tainted, memory_order_acquire) != 0) {
        return (MGTOwnedMailboxObservation){ .verdict = MGT_OWNED_IN_FLIGHT_OR_UNKNOWN };
    }
    return mgt_owned_ring_query(&mgt_receipt_ring, hi, lo, sequence,
                                request_id, request_id_length, bytes, capacity);
}
#endif

#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <sys/socket.h>

static int mgtMailboxIsReady(void);
static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity);
#if defined(MGT_MAILBOX_HAS_CONTROL)
/* Captured from the rendezvous peer, outside the producer-writable slot. */
static uint32_t mgt_rdv_control_owner_pid;
#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
static pthread_mutex_t mgt_mailbox_control_lock = PTHREAD_MUTEX_INITIALIZER;

static void mgtMailboxUnlockControl(int *locked) {
    if (*locked) pthread_mutex_unlock(&mgt_mailbox_control_lock);
}
#endif
static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity);
#endif
static _Atomic int mgt_rdv_pending;
static void mgtRdvDrainMainThread(void);
#endif

static void mgtMailboxSignalWake(void) {
#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    if (active_wake_fd < 0) return;
    const uint8_t byte = 1;
    ssize_t sent;
    do {
        sent = send(active_wake_fd, &byte, sizeof(byte), MSG_DONTWAIT);
    } while (sent < 0 && errno == EINTR);
#endif
}

static int failure(char *output, size_t capacity, int status, const char *message) {
    if (output != NULL && capacity != 0) {
        snprintf(output, capacity, "%s", message);
        output[capacity - 1] = 0;
    }
    return status;
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int readSelf(uintptr_t address, void *destination, size_t size) {
    if (address == 0 || address > UINTPTR_MAX - size) return 0;
    mach_vm_size_t copied = 0;
    return mach_vm_read_overwrite(mach_task_self(), address, size,
        (mach_vm_address_t)destination, &copied) == KERN_SUCCESS && copied == size;
}

/* For modules that verify a function's first 16 bytes before hooking it. */
__attribute__((unused)) static int prefixMatches(uintptr_t address, const char *hex) {
    uint8_t bytes[16];
    if (!readSelf(address, bytes, sizeof(bytes))) return 0;
    for (size_t index = 0; index < sizeof(bytes); ++index) {
        unsigned value = 0;
        for (size_t digit = 0; digit < 2; ++digit) {
            char c = hex[2 * index + digit];
            value = value * 16 + (unsigned)(c <= '9' ? c - '0' : c - 'a' + 10);
        }
        if (bytes[index] != value) return 0;
    }
    return 1;
}

/* Accept only the loaded 64-bit executable of the given CPU type whose
 * LC_UUID is the supported build, with every RVA up to highest_rva in range. */
__attribute__((unused)) static int mgtMailboxVerifyImage(uintptr_t base, uint32_t cputype, uintptr_t highest_rva,
                                 const uint8_t expected_uuid[16], const char *requirement,
                                 char *output, size_t capacity) {
    uint32_t header[8];
    if (base == 0 || base > UINTPTR_MAX - highest_rva - sizeof(void *)
        || !readSelf(base, header, sizeof(header)) || header[0] != UINT32_C(0xfeedfacf)
        || header[1] != cputype || header[3] != 2
        || header[5] > 65536 || header[4] > header[5] / 8)
        return failure(output, capacity, INSTALL_FAILURE, "Unsupported " MGT_MAILBOX_IMAGE_NAME " executable header");
    uintptr_t cursor = base + sizeof(header), end = cursor + header[5];
    int uuid_matches = 0;
    for (uint32_t index = 0; index < header[4]; ++index) {
        uint32_t command[2];
        if (cursor > end || end - cursor < sizeof(command)
            || !readSelf(cursor, command, sizeof(command))
            || command[1] < sizeof(command) || command[1] > end - cursor)
            return failure(output, capacity, INSTALL_FAILURE, "Invalid " MGT_MAILBOX_IMAGE_NAME " image load commands");
        if (command[0] == 0x1b) {
            uint8_t uuid[16];
            if (command[1] != sizeof(command) + sizeof(uuid)
                || !readSelf(cursor + sizeof(command), uuid, sizeof(uuid)))
                return failure(output, capacity, INSTALL_FAILURE, "Invalid " MGT_MAILBOX_IMAGE_NAME " image UUID command");
            uuid_matches = memcmp(uuid, expected_uuid, sizeof(uuid)) == 0;
        }
        cursor += command[1];
    }
    if (!uuid_matches) return failure(output, capacity, INSTALL_FAILURE, requirement);
    return 0;
}
#endif

static int producerAlive(uint32_t pid) {
    if (kill((pid_t)pid, 0) == 0) return 1;
    return errno != ESRCH; /* Permission/temporary failures do not prove death. */
}

/* A successful, unacknowledged action remains evidence in the target even if
 * its producer dies. Replacing its mapping must never erase that uncertainty. */
static int canRetireLease(char *output, size_t capacity) {
    MGTMailboxSlot *slot = active_lease.slot;
    if (process_tainted)
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    if (slot == NULL) return 0;
    if (mgt_mailbox_validate(slot, active_lease.hi, active_lease.lo) != MGT_MAILBOX_OK
        || (mgt_mailbox_flags(slot) & MGT_MAILBOX_POISONED_FLAG)) {
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The previous mailbox lease is invalid or poisoned");
    }
    uint32_t control = atomic_load_explicit(&slot->control, memory_order_acquire);
    /* A live, open producer still owns both its publication and receipt. Do
     * not turn a competing attachment into a failure of that active lease. */
    if (!(control & MGT_MAILBOX_CLOSED_FLAG) && producerAlive(slot->producer_pid))
        return failure(output, capacity, INSTALL_FAILURE, "Another live producer owns this mailbox");
    uint32_t state = control & MGT_MAILBOX_STATE_MASK;
    if (state == MGT_MAILBOX_COMPLETE
        && (slot->outcome == MGT_MAILBOX_CANCELLED
            || (slot->outcome == MGT_MAILBOX_ERROR && mgtMailboxStatusProvesUnevaluated(slot->status)))) {
        /* These receipts prove the source was never evaluated. Closed/dead
         * ownership makes their non-atomic fields stable, even without ACK. */
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        (void)mgt_owned_ring_record_outcome(
            &mgt_receipt_ring, active_lease.hi, active_lease.lo, slot->sequence,
            NULL, 0, slot->outcome, slot->status, NULL, 0,
            slot->outcome == MGT_MAILBOX_ERROR && slot->status != 0);
#endif
        mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
        return 0;
    }
    if (state != MGT_MAILBOX_IDLE) {
        process_tainted = 1;
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        mgt_owned_ring_taint(&mgt_receipt_ring);
#endif
        mgt_mailbox_poison(slot, active_lease.hi, active_lease.lo);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "The previous mailbox has an unacknowledged or unfinished command");
    }
    mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
    return 0;
}

static void finishRequest(MailboxLease *lease, const MGTMailboxRequest *request,
                          uint32_t outcome, int status, const char *result,
                          size_t length, uint64_t started) {
    if (outcome == MGT_MAILBOX_UNKNOWN) process_tainted = 1;
    int completed = mgt_mailbox_complete(lease->slot, lease->hi, lease->lo,
        request->sequence, outcome, status, result, length, mgt_mailbox_monotonic_ns() - started);
    if (completed != MGT_MAILBOX_OK || (mgt_mailbox_flags(lease->slot) & MGT_MAILBOX_POISONED_FLAG)) {
        process_tainted = 1;
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        mgt_owned_ring_taint(&mgt_receipt_ring);
#endif
        mgt_mailbox_poison(lease->slot, lease->hi, lease->lo);
    } else {
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
        if (mgt_owned_ring_record_outcome(
                &mgt_receipt_ring, lease->hi, lease->lo, request->sequence,
                NULL, 0, outcome, status, result, length,
                outcome == MGT_MAILBOX_ERROR && status != 0) == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN) {
            process_tainted = 1;
            mgt_mailbox_poison(lease->slot, lease->hi, lease->lo);
        }
#endif
    }
    mgtMailboxSignalWake();
}

/* Called once per game frame from the module's update hook. */
__attribute__((used, noinline)) static void mgtCommandMailboxPump(void) {
    /* A callback from any other engine thread may keep running its original
     * update, but it must never read/write the main-thread payload owner. */
    if (!pthread_main_np()) return;
#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    if (!in_pump && !installing && atomic_load_explicit(&mgt_rdv_pending, memory_order_acquire) != 0) {
        mgtRdvDrainMainThread();
    }
#endif
    MailboxLease *lease = &active_lease;
    MGTMailboxSlot *slot = lease->slot;
    if (slot == NULL || in_pump || installing) return;
    uint32_t flags = mgt_mailbox_flags(slot);
    if (flags & MGT_MAILBOX_POISONED_FLAG) process_tainted = 1;
    if (flags != 0 || process_tainted) return;
    mgt_mailbox_tick(slot, mgt_mailbox_monotonic_ns());
    /* Empty frames perform no payload access, allocation, I/O or process query. */
    if (mgt_mailbox_state(slot) != MGT_MAILBOX_POSTED) return;
#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    /* The listener may be suspended in a debugger attach. Never wait for it
     * on the game thread. Once claimed, hold the lock through completion so a
     * native unknown outcome is visible before another control can begin. */
    int control_locked __attribute__((cleanup(mgtMailboxUnlockControl))) =
        pthread_mutex_trylock(&mgt_mailbox_control_lock) == 0;
    if (!control_locked || process_tainted || mgt_mailbox_flags(slot) != 0) return;
#endif
    if (!producerAlive(slot->producer_pid)) {
        mgt_mailbox_close(slot, lease->hi, lease->lo);
        return;
    }
    MGTMailboxRequest request;
    int claimed = mgt_mailbox_claim(slot, lease->hi, lease->lo, &request);
    if (claimed != MGT_MAILBOX_OK) {
        if (claimed == MGT_MAILBOX_INVALID || claimed == MGT_MAILBOX_STALE) {
            process_tainted = 1;
#if defined(MGT_MAILBOX_HAS_RECEIPT_RING) && !defined(MGT_MAILBOX_PORTABLE_TEST)
            mgt_owned_ring_taint(&mgt_receipt_ring);
#endif
            mgt_mailbox_poison(slot, lease->hi, lease->lo);
        }
        return;
    }
    /* The successful claim records this boundary. Reuse it rather than
     * sampling a later start that would leave native work unattributed. */
    uint64_t started = slot->submitted_ns + slot->queue_ns;
    in_pump = 1;
    mgtMailboxExecute(lease, &request, started);
    in_pump = 0;
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
/* An installation starts at an idle game main thread and retires the previous
 * lease only when that lease's outcome is known. */
static int mgtMailboxBeginInstall(char *output, size_t capacity) {
    if (output != NULL && capacity != 0) output[0] = 0;
    if (!pthread_main_np() || in_pump || installing)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox installation requires an idle game main thread");
    return canRetireLease(output, capacity);
}

#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
static int mgtMailboxBeginInstallWithControlGuard(int *locked, char *output, size_t capacity) {
    *locked = pthread_mutex_trylock(&mgt_mailbox_control_lock) == 0;
    if (!*locked)
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp control owns the current mailbox lease");
    return mgtMailboxBeginInstall(output, capacity);
}
#endif

/* Map the producer's slot file descriptor: a private regular file of exactly one
 * slot, initialized for this target and never used. Always closes descriptor. */
static int mgtMailboxMapSlotFd(int descriptor, uint64_t hi, uint64_t lo, uint32_t expected_producer_pid,
                               MGTMailboxSlot **mapped, char *output, size_t capacity) {
    if (descriptor < 0) return failure(output, capacity, INSTALL_FAILURE, "Cannot open mailbox mapping");
    struct stat metadata;
    int valid_file = fstat(descriptor, &metadata) == 0 && S_ISREG(metadata.st_mode)
        && metadata.st_uid == getuid() && (metadata.st_mode & 0777) == 0600
        && metadata.st_size == (off_t)sizeof(MGTMailboxSlot);
    if (!valid_file) {
        close(descriptor);
        return failure(output, capacity, INSTALL_FAILURE, "Invalid mailbox mapping ownership, mode or size");
    }
    MGTMailboxSlot *slot = mmap(NULL, sizeof(*slot), PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0);
    close(descriptor);
    if (slot == MAP_FAILED) return failure(output, capacity, INSTALL_FAILURE, "Cannot map command storage");
    if (mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK || slot->target_pid != (uint32_t)getpid()
        || slot->producer_pid == (uint32_t)getpid()
        || (expected_producer_pid != 0 && slot->producer_pid != expected_producer_pid)
        || !producerAlive(slot->producer_pid)
        || mgt_mailbox_state(slot) != MGT_MAILBOX_IDLE || mgt_mailbox_flags(slot) != 0
        || atomic_load_explicit(&slot->highest_sequence, memory_order_acquire) != 0) {
        munmap(slot, sizeof(*slot));
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox identity is stale or already used");
    }
    *mapped = slot;
    return 0;
}

/* Map the producer's slot file: a private regular file of exactly one slot,
 * initialized for this target and never used. */
__attribute__((unused)) static int mgtMailboxMapSlot(const char *path, uint64_t hi, uint64_t lo, MGTMailboxSlot **mapped,
                             char *output, size_t capacity) {
    if (path == NULL || path[0] != '/' || strnlen(path, PATH_MAX) == PATH_MAX)
        return failure(output, capacity, INSTALL_FAILURE, "Invalid mailbox mapping path");
    int descriptor = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (descriptor < 0) return failure(output, capacity, INSTALL_FAILURE, "Cannot open mailbox mapping");
    return mgtMailboxMapSlotFd(descriptor, hi, lo, 0, mapped, output, capacity);
}

/* End an installation the module began with `installing = 1`: a failure
 * closes and unmaps the candidate; success makes it the active lease. */
static int mgtMailboxFinishInstallWithWake(MailboxLease *candidate, int wake_fd, int result) {
    if (result != 0) {
        if (wake_fd >= 0) close(wake_fd);
        mgt_mailbox_close(candidate->slot, candidate->hi, candidate->lo);
        munmap(candidate->slot, sizeof(*candidate->slot));
    } else {
        MGTMailboxSlot *retired = active_lease.slot;
        int previous_wake_fd = active_wake_fd;
        active_wake_fd = wake_fd;
        active_lease = *candidate;
#if defined(MGT_MAILBOX_HAS_CONTROL)
        /* Only a successful rendezvous install grants control ownership. */
        mgt_rdv_control_owner_pid = 0;
#endif
        if (previous_wake_fd >= 0) close(previous_wake_fd);
        if (retired != NULL) munmap(retired, sizeof(*retired));
    }
    installing = 0;
    return result;
}

#if defined(MGT_MAILBOX_HAS_CONTROL)
static int mgtMailboxFinishRendezvousInstall(MailboxLease *candidate, int wake_fd, int result,
                                            uint32_t producer_pid) {
    result = mgtMailboxFinishInstallWithWake(candidate, wake_fd, result);
    if (result == 0) mgt_rdv_control_owner_pid = producer_pid;
    return result;
}
#endif

__attribute__((unused)) static int mgtMailboxFinishInstall(MailboxLease *candidate, int result) {
    return mgtMailboxFinishInstallWithWake(candidate, -1, result);
}
#endif

#endif
