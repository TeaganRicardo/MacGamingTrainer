/* An owned, unshared slot models an incompatible older or newer peer.
 * The incompatible header must not claim, settle or acknowledge a request,
 * write caller outputs, or turn a refused operation into a lease mutation. */
#ifdef __APPLE__
#define _DARWIN_C_SOURCE 1
#endif
#define _POSIX_C_SOURCE 200809L
#include "MailboxExports.h"
#include "Arm64BootstrapArgs.h"
#include "MailboxImageUUID.h"
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>

static const uint64_t hi = UINT64_C(0x1122334455667788);
static const uint64_t lo = UINT64_C(0x99aabbccddeeff00);
static const char source[] = { 'a', '\0', 'b' };
static const char answer[] = { 'x', '\0', 'y' };

/* Every public operation must reject before touching the slot. Also check the
 * request/receipt views and diagnostics/readback buffers, including padding,
 * immediately after their respective calls. No game or concurrent actor owns
 * this fixture's memory, so full byte comparisons are well-defined. */
static void refuses(MGTMailboxSlot *slot, unsigned char *before) {
    MGTMailboxRequest request;
    MGTMailboxReceipt receipt;
    unsigned char output[sizeof(answer)], request_before[sizeof(request)], receipt_before[sizeof(receipt)];
    uint64_t diagnostics[6], diagnostics_before[6];
    memset(&request, 0xa5, sizeof(request));
    request.source = (const unsigned char *)source;
    memcpy(request_before, &request, sizeof(request));
    memset(&receipt, 0x5a, sizeof(receipt));
    memcpy(receipt_before, &receipt, sizeof(receipt));
    memset(output, 0x7b, sizeof(output));
    memset(diagnostics, 0x6c, sizeof(diagnostics));
    memcpy(diagnostics_before, diagnostics, sizeof(diagnostics));
    memcpy(before, slot, sizeof(*slot));

#define REFUSE(call) do { \
        assert((call) == MGT_MAILBOX_INVALID); \
        assert(memcmp(slot, before, sizeof(*slot)) == 0); \
    } while (0)
    REFUSE(mgt_mailbox_validate(slot, hi, lo));
    REFUSE(MGTMailboxInit(slot, sizeof(*slot), hi, lo, 1, 2));
    REFUSE(MGTMailboxSubmit(slot, hi, lo, 2, source, sizeof(source)));
    REFUSE(mgt_mailbox_claim(slot, hi, lo, &request));
    assert(memcmp(&request, request_before, sizeof(request)) == 0);
    REFUSE(mgt_mailbox_complete(slot, hi, lo, 1, MGT_MAILBOX_SUCCESS, 0, answer, sizeof(answer), 7));
    REFUSE(MGTMailboxRead(slot, hi, lo, 1, &receipt, output, sizeof(output)));
    assert(memcmp(&receipt, receipt_before, sizeof(receipt)) == 0);
    for (size_t i = 0; i < sizeof(output); ++i) assert(output[i] == 0x7b);
    REFUSE(MGTMailboxDiagnostics(slot, hi, lo, diagnostics, 6));
    assert(memcmp(diagnostics, diagnostics_before, sizeof(diagnostics)) == 0);
    REFUSE(MGTMailboxAck(slot, hi, lo, 1));
    REFUSE(MGTMailboxCancel(slot, hi, lo, 1));
    REFUSE(MGTMailboxClose(slot, hi, lo));
    REFUSE(MGTMailboxPoison(slot, hi, lo));
    REFUSE(mgt_mailbox_tick(slot, 123));
#undef REFUSE
}

enum InvalidField { INVALID_ABI_FIELD, INVALID_SIZE_FIELD };

static void incompatibility(enum InvalidField field, uint32_t wrong) {
    MGTMailboxSlot *slot = calloc(1, sizeof(*slot));
    unsigned char *before = malloc(sizeof(*slot));
    assert(slot && before);
    assert(MGTMailboxInit(slot, sizeof(*slot), hi, lo, 1, 2) == MGT_MAILBOX_OK);
    uint32_t *header = field == INVALID_ABI_FIELD ? &slot->abi : &slot->slot_size;
    const uint32_t original = *header;
    assert(original != wrong);
    for (unsigned stage = 0; stage < 5; ++stage) {
        *header = wrong;
        refuses(slot, before);
        /* Restore only this fixture's header; the attempted operations did
         * not mutate it. The original valid command must still settle once. */
        *header = original;
        assert(mgt_mailbox_validate(slot, hi, lo) == MGT_MAILBOX_OK);
        if (stage == 0) {
            assert(mgt_mailbox_state(slot) == MGT_MAILBOX_IDLE);
            assert(MGTMailboxSubmit(slot, hi, lo, 1, source, sizeof(source)) == MGT_MAILBOX_OK);
        } else if (stage == 1) {
            MGTMailboxRequest request;
            assert(mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED);
            assert(mgt_mailbox_claim(slot, hi, lo, &request) == MGT_MAILBOX_OK);
            assert(request.sequence == 1 && request.length == sizeof(source));
            assert(memcmp(request.source, source, sizeof(source)) == 0);
        } else if (stage == 2) {
            assert(mgt_mailbox_state(slot) == MGT_MAILBOX_EXECUTING);
            assert(mgt_mailbox_complete(slot, hi, lo, 1, MGT_MAILBOX_SUCCESS, 0, answer, sizeof(answer), 7)
                   == MGT_MAILBOX_OK);
        } else if (stage == 3) {
            MGTMailboxReceipt receipt;
            char output[sizeof(answer)];
            assert(mgt_mailbox_state(slot) == MGT_MAILBOX_COMPLETE);
            assert(MGTMailboxRead(slot, hi, lo, 1, &receipt, output, sizeof(output)) == MGT_MAILBOX_OK);
            assert(receipt.generation_hi == hi && receipt.generation_lo == lo && receipt.sequence == 1
                   && receipt.outcome == MGT_MAILBOX_SUCCESS && receipt.status == 0
                   && receipt.length == sizeof(answer) && receipt.execution_ns == 7);
            assert(memcmp(output, answer, sizeof(answer)) == 0);
        } else {
            // The read flag now exists: ACK would really retire this receipt
            // if the incompatible-header guard were skipped.
            assert(MGTMailboxAck(slot, hi, lo, 1) == MGT_MAILBOX_OK);
        }
    }
    assert(mgt_mailbox_state(slot) == MGT_MAILBOX_IDLE && mgt_mailbox_flags(slot) == 0);
    assert(atomic_load(&slot->highest_sequence) == 1 && atomic_load(&slot->claimed_count) == 1
           && atomic_load(&slot->completed_count) == 1 && atomic_load(&slot->heartbeat_count) == 0);
    free(before);
    free(slot);
}

/* First-UUID rendezvous lookup and whole-executable verification must share
 * the same bounds, but a bad later command invalidates only the latter. */
static int image_read(const void *source, uint64_t offset, void *bytes, size_t length) {
    memcpy(bytes, (const uint8_t *)source + offset, length);
    return 1;
}

static void image_uuid(void) {
    uint32_t image[] = {0xfeedfacf, 0x0100000c, 0, 2, 2, 48, 0, 0,
        0x1b, 24, 1, 2, 3, 4, 0x1b, 24, 5, 6, 7, 8};
    uint32_t identity[] = {0x0100000c, 2};
    uint8_t uuid[16];
#define LOOKUP(full) mgtMachOFindUUID(image_read, image, sizeof(image), identity, full, uuid)
    assert(LOOKUP(0) == MGT_MACHO_OK && memcmp(uuid, image + 10, sizeof(uuid)) == 0);
    assert(LOOKUP(1) == MGT_MACHO_OK && memcmp(uuid, image + 16, sizeof(uuid)) == 0);
    char path[] = "/tmp/mgt-mailbox-macho-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    for (unsigned words = 0; words <= 10; words += words == 0 ? 7 : 3) {
        /* Thin, FAT32, and FAT64 all bind the first UUID of the requested slice. */
        uint32_t fat[10] = {htonl(words == 7 ? 0xcafebabe : 0xcafebabf), htonl(1), htonl(identity[0])};
        if (words == 7) { fat[4] = htonl(words * 4); fat[5] = htonl(sizeof(image)); }
        if (words == 10) { fat[5] = htonl(words * 4); fat[7] = htonl(sizeof(image)); }
        assert(ftruncate(fd, 0) == 0);
        if (words) assert(pwrite(fd, fat, words * 4, 0) == (ssize_t)(words * 4));
        assert(pwrite(fd, image, sizeof(image), words * 4) == (ssize_t)sizeof(image));
        assert(mgtRdvReadFileUuid(path, identity[0], identity[1], uuid));
        assert(memcmp(uuid, image + 10, sizeof(uuid)) == 0);
        assert(!mgtRdvReadFileUuid(path, 7, identity[1], uuid));
        assert(!mgtRdvReadFileUuid(path, identity[0], 6, uuid));
        assert(ftruncate(fd, words * 4 + sizeof(image) - 1) == 0);
        assert(!mgtRdvReadFileUuid(path, identity[0], identity[1], uuid));
    }
    assert(close(fd) == 0 && unlink(path) == 0);
    assert(mgtMachOFindUUID(image_read, image, sizeof(image) - 1, identity, 0, uuid) == MGT_MACHO_HEADER);
    identity[1] = 6;
    assert(LOOKUP(0) == MGT_MACHO_HEADER);
    identity[1] = 2;
    image[15] = 4;
    assert(LOOKUP(0) == MGT_MACHO_OK && LOOKUP(1) == MGT_MACHO_COMMAND);
    image[15] = 16;
    assert(LOOKUP(1) == MGT_MACHO_UUID);
    image[8] = 0; image[14] = 0; image[15] = 24;
    assert(LOOKUP(1) == MGT_MACHO_MISSING);
#undef LOOKUP
}

int main(void) {
    image_uuid();
    assert(MGTMailboxABI() == MGT_MAILBOX_ABI && MGTMailboxSize() == sizeof(MGTMailboxSlot));
    assert(MGT_MAILBOX_ABI > 0 && MGT_MAILBOX_ABI < UINT32_MAX);
    /* Never reinitialize an undersized/oversized mapping, even when the
     * fixture supplies a sufficiently large all-zero backing store. */
    MGTMailboxSlot *fresh = calloc(1, sizeof(*fresh));
    MGTMailboxSlot *zero = calloc(1, sizeof(*zero));
    assert(fresh && zero);
    for (size_t size = sizeof(*fresh) - 1; size <= sizeof(*fresh) + 1; size += 2) {
        assert(MGTMailboxInit(fresh, size, hi, lo, 1, 2) == MGT_MAILBOX_INVALID);
        assert(memcmp(fresh, zero, sizeof(*fresh)) == 0);
    }
    free(zero);
    free(fresh);

    incompatibility(INVALID_ABI_FIELD, MGT_MAILBOX_ABI - 1);
    incompatibility(INVALID_ABI_FIELD, MGT_MAILBOX_ABI + 1);
    incompatibility(INVALID_SIZE_FIELD, (uint32_t)sizeof(MGTMailboxSlot) - 1);
    incompatibility(INVALID_SIZE_FIELD, (uint32_t)sizeof(MGTMailboxSlot) + 1);
    puts("owned_mailbox_wire_versions_refused_ok");
    return 0;
}
