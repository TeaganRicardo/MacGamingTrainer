/* In-process fixture only. The shared pump calls the disposable GameFixture
 * instead of a game runtime. No image, debugger, install hook or listener. */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include "MailboxExports.h"

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;

static int fixtureMainThread(void) { return 1; }
#define pthread_main_np fixtureMainThread
#define MGT_MAILBOX_RUNTIME_TEST 1
#include "MailboxConsumer.h"

typedef size_t (*Exchange)(const unsigned char *, size_t, char *, size_t);
static Exchange exchange;

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    (void)status;
    return 0;
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    static char result[MGT_MAILBOX_RESULT_CAPACITY];
    size_t length = exchange(request->source, request->length, result, sizeof(result));
    finishRequest(lease, request, length ? MGT_MAILBOX_SUCCESS : MGT_MAILBOX_UNKNOWN,
                  0, result, length, started);
}

int fixtureInstall(MGTMailboxSlot *slot, uint64_t hi, uint64_t lo) {
    if (mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK) return INSTALL_FAILURE;
    int status = canRetireLease(NULL, 0);
    if (status == 0) active_lease = (MailboxLease){slot, hi, lo};
    return status;
}

void fixtureFrame(Exchange handler) {
    exchange = handler;
    mgtCommandMailboxPump();
    exchange = NULL;
}
