/* Reference command mailbox consumer: the native half of a module's command
 * mailbox, in the shape a game module copies. Core (Native/CommandMailbox)
 * owns the protocol, the exports, the pump and the install steps. The module
 * owns its lease, the exact-image check and how one claimed request runs on
 * the game main thread. This reference echoes the request; the test target
 * process (tests/fixtures/reference_fixture/mailbox_target.c) stands in for a
 * game. A game module declares this file under `nativeLibraries` and gets
 * SupportedBuildIdentity.h from Tools/supported_build.py. */
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__) || defined(__x86_64__))
#include <mach/machine.h>

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi;
    uint64_t lo;
} MailboxLease;

#define MGT_MAILBOX_IMAGE_NAME "Reference Fixture Target"
#include "MailboxConsumer.h"

/* Module status for a request refused before any of it ran. */
enum { REQUEST_REFUSED = -1000 };

/* The stand-in target supplies this gate; a normal echo needs no test hooks. */
static void (*testHoldGate)(void);

EXPORT void MGTReferenceMailboxSetHoldGate(void (*gate)(void)) { testHoldGate = gate; }

static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == REQUEST_REFUSED; }

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    static const char refused[] = "referenceFixture.error.commandRefused";
    if (request->length == 6 && memcmp(request->source, "refuse", 6) == 0) {
        finishRequest(lease, request, MGT_MAILBOX_ERROR, REQUEST_REFUSED, refused, sizeof(refused) - 1, started);
        return;
    }
    /* The test can hold a claimed request until it has observed the unknown outcome. */
    if (testHoldGate && request->length == 4 && memcmp(request->source, "hold", 4) == 0) {
        testHoldGate();
    }
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, (const char *)request->source, request->length, started);
}

/* Called on the idle game main thread with the game's image header address. */
EXPORT int MGTCommandMailboxInstall(uintptr_t image_base, const char *path, uint64_t hi, uint64_t lo,
                                    char *output, size_t capacity) {
    static const uint8_t expected_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
#if defined(__x86_64__)
    const uint32_t cputype = CPU_TYPE_X86_64;
#else
    const uint32_t cputype = CPU_TYPE_ARM64;
#endif
    result = mgtMailboxVerifyImage(image_base, cputype, 0, expected_uuid,
                                   "Mailbox requires " MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (result != 0) return result;
    MailboxLease candidate = {0};
    result = mgtMailboxMapSlot(path, hi, lo, &candidate.slot, output, capacity);
    if (result != 0) return result;
    candidate.hi = hi;
    candidate.lo = lo;
    installing = 1;
    return mgtMailboxFinishInstall(&candidate, 0);
}

/* A game calls the pump from its per-frame update hook. */
EXPORT void MGTReferenceMailboxPump(void) { mgtCommandMailboxPump(); }
#endif
