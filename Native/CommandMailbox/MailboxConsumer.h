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
 * drive the pump against a real payload runtime and temporary slots. A
 * runtime fixture may additionally define MGT_MAILBOX_TEST_WAKE_SOCKET to
 * exercise the same nonblocking datagram send on a fixture-owned socket.
 *
 * A module with MGT_MAILBOX_HAS_CONTROL may also define
 * MGT_MAILBOX_RETAINS_RECEIPT. Then a dead or closed producer's terminal,
 * unacknowledged receipt no longer forces a restart: the game keeps a copy,
 * lets the next lease install, and runs nothing until that lease's producer
 * names the receipt's exact key and accepts or rejects it. */
#ifndef MGT_MAILBOX_CONSUMER_H
#define MGT_MAILBOX_CONSUMER_H
#include "MailboxProtocol.h"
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

/* Some engines own their world on a dedicated game thread. Installation
 * and command execution must use the very same thread predicate. */
#ifndef MGT_MAILBOX_ON_GAME_THREAD
#define MGT_MAILBOX_ON_GAME_THREAD() pthread_main_np()
#endif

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
#if !defined(MGT_MAILBOX_RUNTIME_TEST) || defined(MGT_MAILBOX_TEST_WAKE_SOCKET)
static int active_wake_fd = -1;
#endif
static int in_pump;
static int installing;
static _Atomic int process_tainted = 0;

#if defined(MGT_MAILBOX_DISCARDS_OBSERVATIONS)
/* Only the game can record that an exact terminal command was a pure
 * observation. No producer-controlled outcome or command bytes authorize
 * discarding a mutation receipt. The witness is erased on every new claim. */
static struct {
    uint64_t hi, lo, sequence;
} observation_receipt;
#endif

static int mgtMailboxRetirableObservation(const MailboxLease *lease) {
#if defined(MGT_MAILBOX_DISCARDS_OBSERVATIONS)
    MGTMailboxSlot *slot = lease->slot;
    return slot && observation_receipt.sequence != 0
        && observation_receipt.hi == lease->hi && observation_receipt.lo == lease->lo
        && mgt_mailbox_validate(slot, lease->hi, lease->lo) == MGT_MAILBOX_OK
        && mgt_mailbox_state(slot) == MGT_MAILBOX_COMPLETE
        && slot->sequence == observation_receipt.sequence
        && atomic_load_explicit(&slot->highest_sequence, memory_order_acquire) == observation_receipt.sequence;
#else
    (void)lease;
    return 0;
#endif
}

#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && !defined(MGT_MAILBOX_HAS_CONTROL)
/* Without control the only producer identity is the slot's own producer_pid,
 * which the producer writes. Resolving a receipt needs the rendezvous peer. */
#error "MGT_MAILBOX_RETAINS_RECEIPT requires MGT_MAILBOX_HAS_CONTROL"
#endif
#include "MailboxRendezvousProtocol.h"

/* Strict UTF-8 (RFC 3629), as the worker decodes a live receipt: no overlong
 * forms, surrogates, code points past U+10FFFF or truncated sequences. */
__attribute__((unused)) static int mgtMailboxIsStrictUtf8(const unsigned char *bytes, size_t length) {
    size_t index = 0;
    while (index < length) {
        unsigned char lead = bytes[index];
        if (lead < 0x80) { ++index; continue; }
        size_t extra;
        unsigned char low = 0x80, high = 0xbf;
        if (lead >= 0xc2 && lead <= 0xdf) extra = 1;
        else if (lead >= 0xe0 && lead <= 0xef) {
            extra = 2;
            if (lead == 0xe0) low = 0xa0;       /* overlong */
            else if (lead == 0xed) high = 0x9f; /* surrogates */
        } else if (lead >= 0xf0 && lead <= 0xf4) {
            extra = 3;
            if (lead == 0xf0) low = 0x90;       /* overlong */
            else if (lead == 0xf4) high = 0x8f; /* past U+10FFFF */
        } else return 0;
        if (length - index <= extra || bytes[index + 1] < low || bytes[index + 1] > high) return 0;
        for (size_t next = 2; next <= extra; ++next)
            if ((bytes[index + next] & 0xc0) != 0x80) return 0;
        index += extra + 1;
    }
    return 1;
}

/* Game-owned copy of a retired lease's receipt, outside producer memory. Set
 * and cleared only on the game main thread; the listener reads only the flag. */
static struct {
    uint64_t generation_hi, generation_lo, sequence;
    uint32_t outcome;
    int32_t status;
    uint32_t length;
    unsigned char bytes[MGT_MAILBOX_RESULT_CAPACITY];
} retained_receipt;
static _Atomic int receipt_pending = 0;

/* What the game itself last completed, recorded by finishRequest on the main
 * thread. Retirement trusts this record, never the slot header a closed but
 * live producer can still rewrite. Only the result bytes are copied from the
 * slot, bounded by this length, and judged on the game's copy; copying every
 * result at completion would add up to 256 KiB to each command. */
static struct {
    uint64_t generation_hi, generation_lo, sequence;
    uint32_t outcome;
    int32_t status;
    uint32_t length;
} completed_receipt;

/* A module that durably settles a no-start refusal before ACK can retain
 * the game's exact terminal error for replacement recovery. Never infer this
 * witness from mutable producer status or an EXECUTING/unknown slot. */
static int mgtMailboxRetirableRefusal(const MailboxLease *lease) {
#if defined(MGT_MAILBOX_RETAINS_REFUSALS)
    MGTMailboxSlot *slot=lease->slot;
    return slot && completed_receipt.sequence!=0
        && completed_receipt.generation_hi==lease->hi && completed_receipt.generation_lo==lease->lo
        && completed_receipt.outcome==MGT_MAILBOX_ERROR
        && mgtMailboxStatusProvesUnevaluated(completed_receipt.status)
        && completed_receipt.length>0 && completed_receipt.length<=MGT_MAILBOX_RESULT_CAPACITY
        && mgt_mailbox_validate(slot,lease->hi,lease->lo)==MGT_MAILBOX_OK
        && mgt_mailbox_state(slot)==MGT_MAILBOX_COMPLETE
        && slot->sequence==completed_receipt.sequence
        && atomic_load_explicit(&slot->highest_sequence,memory_order_acquire)==completed_receipt.sequence;
#else
    (void)lease;
    return 0;
#endif
}

/* Transport completion means this sequence cannot run again. It does not
 * prove a requested business effect. The replacement Worker verifies that
 * effect, or records a module-authorized terminal unconfirmed outcome, before
 * accepting the exact retained key. Unknown/poisoned native routes remain
 * ineligible. */
static int mgtMailboxReceiptIsTerminal(uint32_t outcome, int32_t status,
                                      const unsigned char *result, size_t length) {
    return ((outcome == MGT_MAILBOX_SUCCESS && status == 0)
         || (outcome == MGT_MAILBOX_ERROR && status != 0))
        && result != NULL && length > 0 && length <= MGT_MAILBOX_RESULT_CAPACITY
        && mgtMailboxIsStrictUtf8(result, length);
}

/* Keep a terminal receipt from a closed or dead producer's COMPLETE slot. An
 * installation that fails after retiring keeps that lease active, so a later
 * attempt finds the same receipt already kept. */
static int mgtMailboxRetainReceipt(const MGTMailboxSlot *slot, uint64_t sequence) {
    if (atomic_load_explicit(&receipt_pending, memory_order_acquire))
        return retained_receipt.generation_hi == active_lease.hi
            && retained_receipt.generation_lo == active_lease.lo
            && retained_receipt.sequence == sequence;
    if (sequence == 0 || completed_receipt.sequence != sequence
        || (active_lease.hi == 0 && active_lease.lo == 0)
        || completed_receipt.generation_hi != active_lease.hi
        || completed_receipt.generation_lo != active_lease.lo
        || completed_receipt.length > MGT_MAILBOX_RESULT_CAPACITY) return 0;
    retained_receipt.generation_hi = active_lease.hi;
    retained_receipt.generation_lo = active_lease.lo;
    retained_receipt.sequence = sequence;
    retained_receipt.outcome = completed_receipt.outcome;
    retained_receipt.status = completed_receipt.status;
    retained_receipt.length = completed_receipt.length;
    memcpy(retained_receipt.bytes, slot->result, retained_receipt.length);
    /* Judge the game's copy, never bytes the producer can still change. */
    if (mgtMailboxReceiptIsTerminal(retained_receipt.outcome, retained_receipt.status,
                                    retained_receipt.bytes, retained_receipt.length) != 1) {
        memset(&retained_receipt, 0, sizeof(retained_receipt));
        return 0;
    }
    atomic_store_explicit(&receipt_pending, 1, memory_order_release);
    return 1;
}
#else
static int mgtMailboxRetirableRefusal(const MailboxLease *lease) {(void)lease;return 0;}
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

enum {
    MGT_MAILBOX_WAKE_COMMAND = 1,
    MGT_MAILBOX_WAKE_RUNTIME_READY = 2
};

#if defined(MGT_MAILBOX_RUNTIME_TEST) && defined(MGT_MAILBOX_TEST_WAKE_SOCKET)
#include <sys/socket.h>
#endif

static int mgtMailboxSignalEvent(uint8_t code) {
#if (defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)) || (defined(MGT_MAILBOX_RUNTIME_TEST) && defined(MGT_MAILBOX_TEST_WAKE_SOCKET))
    if (active_wake_fd < 0 || code == 0) return 0;
    ssize_t sent;
    do {
        sent = send(active_wake_fd, &code, sizeof(code), MSG_DONTWAIT);
    } while (sent < 0 && errno == EINTR);
    return sent == (ssize_t)sizeof(code);
#else
    (void)code;
    return 0;
#endif
}

static void mgtMailboxSignalWake(void) {
    // Receipt wakeups remain best effort; the slot is authoritative.
    (void)mgtMailboxSignalEvent(MGT_MAILBOX_WAKE_COMMAND);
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
        || ((mgt_mailbox_flags(slot) & MGT_MAILBOX_POISONED_FLAG)
            && !mgtMailboxRetirableObservation(&active_lease)
            && !mgtMailboxRetirableRefusal(&active_lease))) {
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The previous mailbox lease is invalid or poisoned");
    }
    uint32_t control = atomic_load_explicit(&slot->control, memory_order_acquire);
    /* A live, open producer still owns both its publication and receipt. Do
     * not turn a competing attachment into a failure of that active lease. */
    if (!(control & MGT_MAILBOX_CLOSED_FLAG) && producerAlive(slot->producer_pid))
        return failure(output, capacity, INSTALL_FAILURE, "Another live producer owns this mailbox");
    uint32_t state = control & MGT_MAILBOX_STATE_MASK;
    if (state == MGT_MAILBOX_COMPLETE && mgtMailboxRetirableObservation(&active_lease)) {
        mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
        return 0;
    }
    if (state == MGT_MAILBOX_COMPLETE) {
        /* Cancellation is the one terminal receipt written by the producer.
         * It must have its canonical never-claimed shape. If the game itself
         * completed this sequence, its metadata overrides the shared slot. */
        uint64_t sequence = *(const volatile uint64_t *)&slot->sequence;
        int cancelled = sequence != 0 && slot->outcome == MGT_MAILBOX_CANCELLED
            && slot->status == 0 && slot->result_length == 0
            && slot->queue_ns == 0 && slot->execution_ns == 0;
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
        int game_completed = completed_receipt.sequence == sequence && sequence != 0
            && atomic_load_explicit(&slot->highest_sequence, memory_order_acquire) == sequence
            && completed_receipt.generation_hi == active_lease.hi
            && completed_receipt.generation_lo == active_lease.lo;
        if (game_completed) {
#if defined(MGT_MAILBOX_RETAINS_REFUSALS)
            // Exact native refusals are a recoverable business verdict, not
            // an erased ticket when the previous Worker died before journal.
            int never_evaluated=0;
#else
            int never_evaluated = completed_receipt.outcome == MGT_MAILBOX_ERROR
                && mgtMailboxStatusProvesUnevaluated(completed_receipt.status);
#endif
            if (never_evaluated || mgtMailboxRetainReceipt(slot, sequence)) {
                mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
                return 0;
            }
        } else if (cancelled) {
            mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
            return 0;
        }
#else
        if (cancelled || (slot->outcome == MGT_MAILBOX_ERROR
                          && mgtMailboxStatusProvesUnevaluated(slot->status))) {
            mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
            return 0;
        }
#endif
    }
    if (state != MGT_MAILBOX_IDLE) {
        process_tainted = 1;
        mgt_mailbox_poison(slot, active_lease.hi, active_lease.lo);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "The previous mailbox has an unacknowledged or unfinished command");
    }
    mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
    return 0;
}

#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
static int mgtMailboxWriteAll(int descriptor, const void *bytes, size_t length, off_t offset) {
    const unsigned char *cursor = bytes;
    while (length != 0) {
        ssize_t written = pwrite(descriptor, cursor, length, offset);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return 0;
        cursor += written;
        length -= (size_t)written;
        offset += written;
    }
    return 1;
}

/* Copy the retained receipt into the producer's private file. */
static int mgtMailboxWriteRetained(int descriptor, char *output, size_t capacity) {
    struct stat metadata;
    /* Unlinked and empty: the game never writes into a file with a name, such as a save. */
    if (descriptor < 0 || fstat(descriptor, &metadata) != 0 || !S_ISREG(metadata.st_mode)
        || metadata.st_uid != getuid() || (metadata.st_mode & 0777) != 0600
        || metadata.st_nlink != 0 || metadata.st_size != 0)
        return failure(output, capacity, INSTALL_FAILURE,
                       "Retained receipt file must be private, unlinked and empty");
    MGTMailboxRdvRetainedHeader header = {
        .magic = MGT_RDV_RETAINED_MAGIC, .version = MGT_RDV_RETAINED_VERSION,
        .generation_hi = retained_receipt.generation_hi, .generation_lo = retained_receipt.generation_lo,
        .sequence = retained_receipt.sequence, .outcome = retained_receipt.outcome,
        .status = retained_receipt.status, .length = retained_receipt.length,
    };
    if (!mgtMailboxWriteAll(descriptor, &header, sizeof(header), 0)
        || !mgtMailboxWriteAll(descriptor, retained_receipt.bytes, retained_receipt.length, (off_t)sizeof(header)))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot write retained receipt");
    return 0;
}

/* Read, accept or reject the retained receipt for the active lease's own
 * producer. Only an exact, nonzero key matches; a mismatch changes nothing.
 * Runs on the game main thread. READ writes to `descriptor`, which the caller
 * owns, and reports the result length in `length_out`. */
#if defined(MGT_MAILBOX_RUNTIME_TEST)
__attribute__((unused))
#endif
static int mgtMailboxResolveRetained(uint32_t peer_pid, uint64_t hi, uint64_t lo, uint32_t subop,
                                     const MGTMailboxRdvRetainedKey *key, int descriptor,
                                     uint32_t *length_out, char *output, size_t capacity) {
    if (process_tainted)
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    MGTMailboxSlot *slot = active_lease.slot;
    if (slot == NULL || peer_pid == 0 || peer_pid != slot->producer_pid
        || hi != active_lease.hi || lo != active_lease.lo
        || mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK)
        return failure(output, capacity, MGT_RDV_UNAUTHORIZED,
                       "Retained receipt request does not belong to the active mailbox lease");
    uint32_t lease_flags = mgt_mailbox_flags(slot);
    if (lease_flags & MGT_MAILBOX_POISONED_FLAG) {
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The active mailbox lease is poisoned");
    }
    if (lease_flags & MGT_MAILBOX_CLOSED_FLAG)
        return failure(output, capacity, MGT_RDV_UNAUTHORIZED,
                       "Retained receipt request belongs to a closed mailbox lease");
    if (!atomic_load_explicit(&receipt_pending, memory_order_acquire))
        return failure(output, capacity, INSTALL_FAILURE, "No previous command receipt is retained");
    if (key == NULL || retained_receipt.sequence == 0
        || (retained_receipt.generation_hi == 0 && retained_receipt.generation_lo == 0)
        || key->generation_hi != retained_receipt.generation_hi
        || key->generation_lo != retained_receipt.generation_lo
        || key->sequence != retained_receipt.sequence)
        return failure(output, capacity, MGT_RDV_MISMATCH, "Retained receipt key does not match");
    switch (subop) {
    case MGT_RDV_RETAINED_READ: {
        int written = mgtMailboxWriteRetained(descriptor, output, capacity);
        if (written == 0 && length_out != NULL) *length_out = retained_receipt.length;
        return written;
    }
    case MGT_RDV_RETAINED_ACCEPT:
        memset(&retained_receipt, 0, sizeof(retained_receipt));
        atomic_store_explicit(&receipt_pending, 0, memory_order_release);
        return 0;
    case MGT_RDV_RETAINED_REJECT:
        /* Without proof the outcome stays unknown for this process. */
        atomic_store_explicit(&process_tainted, 1, memory_order_release);
        memset(&retained_receipt, 0, sizeof(retained_receipt));
        atomic_store_explicit(&receipt_pending, 0, memory_order_release);
        return 0;
    default:
        return failure(output, capacity, INSTALL_FAILURE, "Unknown retained receipt operation");
    }
}
#endif

/* Only a rendezvous lease's producer can resolve a retained receipt. Any other
 * installation, such as a debugger's path install, could never unblock it. A
 * bootstrap installs no lease: it opens the rendezvous that can. */
__attribute__((unused)) static int mgtMailboxRefuseUnresolvableInstall(char *output, size_t capacity) {
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    if (atomic_load_explicit(&receipt_pending, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "A previous command receipt waits for a rendezvous producer; "
                       "this installation cannot resolve it, so restart the game");
#else
    (void)output; (void)capacity;
#endif
    return 0;
}

static void finishRequestImpl(MailboxLease *lease, const MGTMailboxRequest *request,
                              uint32_t outcome, int status, const char *result,
                              size_t length, uint64_t started, int pure_observation) {
    if (outcome == MGT_MAILBOX_UNKNOWN) process_tainted = 1;
    int completed = mgt_mailbox_complete(lease->slot, lease->hi, lease->lo,
        request->sequence, outcome, status, result, length, mgt_mailbox_monotonic_ns() - started);
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    memset(&completed_receipt, 0, sizeof(completed_receipt));
    if (completed == MGT_MAILBOX_OK) {
        completed_receipt.generation_hi = lease->hi;
        completed_receipt.generation_lo = lease->lo;
        completed_receipt.sequence = request->sequence;
        completed_receipt.outcome = outcome;
        completed_receipt.status = status;
        completed_receipt.length = (uint32_t)length;
    }
#endif
#if defined(MGT_MAILBOX_DISCARDS_OBSERVATIONS)
    if (completed == MGT_MAILBOX_OK && pure_observation &&
        ((outcome == MGT_MAILBOX_SUCCESS && status == 0) ||
         (outcome == MGT_MAILBOX_ERROR && status != 0))) {
        observation_receipt.hi = lease->hi;
        observation_receipt.lo = lease->lo;
        observation_receipt.sequence = request->sequence;
    }
#else
    (void)pure_observation;
#endif
    if (completed != MGT_MAILBOX_OK ||
        ((mgt_mailbox_flags(lease->slot) & MGT_MAILBOX_POISONED_FLAG)
         && !mgtMailboxRetirableObservation(lease) && !mgtMailboxRetirableRefusal(lease))) {
        process_tainted = 1;
        mgt_mailbox_poison(lease->slot, lease->hi, lease->lo);
    }
    mgtMailboxSignalWake();
}

static void finishRequest(MailboxLease *lease, const MGTMailboxRequest *request,
                          uint32_t outcome, int status, const char *result,
                          size_t length, uint64_t started) {
    finishRequestImpl(lease, request, outcome, status, result, length, started, 0);
}
#if defined(MGT_MAILBOX_DISCARDS_OBSERVATIONS)
/* An explicit, game-owned observation completion, never a mutation receipt.
 * A lost consumer acknowledgment may retire this specific terminal sequence. */
static void finishObservation(MailboxLease *lease, const MGTMailboxRequest *request,
                              uint32_t outcome, int status, const char *result,
                              size_t length, uint64_t started) {
    finishRequestImpl(lease, request, outcome, status, result, length, started, 1);
}
#endif

/* Called once per game frame from the module's update hook. */
__attribute__((used, noinline)) static void mgtCommandMailboxPump(void) {
    /* A callback from any other engine thread may keep running its original
     * update, but it must never read/write the main-thread payload owner. */
    if (!MGT_MAILBOX_ON_GAME_THREAD()) return;
#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)
    if (!in_pump && !installing && atomic_load_explicit(&mgt_rdv_pending, memory_order_acquire) != 0) {
        mgtRdvDrainMainThread();
#if defined(MGT_MAILBOX_RDV_WORK_EXCLUSIVE)
        // Event consumers receive an independent wake for a publication.
        // A rendezvous turn cannot also consume a just-published command.
        return;
#endif
    }
#endif
    MailboxLease *lease = &active_lease;
    MGTMailboxSlot *slot = lease->slot;
    if (slot == NULL || in_pump || installing) return;
    uint32_t flags = mgt_mailbox_flags(slot);
    if ((flags & MGT_MAILBOX_POISONED_FLAG) && !mgtMailboxRetirableObservation(lease) && !mgtMailboxRetirableRefusal(lease))
        process_tainted = 1;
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
#if defined(MGT_MAILBOX_RETAINS_RECEIPT)
    /* An unresolved receipt blocks every request before its claim. A request
     * left POSTED stays cancellable, and is cancelled if its producer dies. */
    if (atomic_load_explicit(&receipt_pending, memory_order_acquire)) return;
#endif
    MGTMailboxRequest request;
    int claimed = mgt_mailbox_claim(slot, lease->hi, lease->lo, &request);
    if (claimed != MGT_MAILBOX_OK) {
        if (claimed == MGT_MAILBOX_INVALID || claimed == MGT_MAILBOX_STALE) {
            process_tainted = 1;
            mgt_mailbox_poison(slot, lease->hi, lease->lo);
        }
        return;
    }
#if defined(MGT_MAILBOX_DISCARDS_OBSERVATIONS)
    memset(&observation_receipt, 0, sizeof(observation_receipt));
#endif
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
    if (!MGT_MAILBOX_ON_GAME_THREAD() || in_pump || installing)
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
    int refused = mgtMailboxRefuseUnresolvableInstall(output, capacity);
    if (refused != 0) return refused;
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
