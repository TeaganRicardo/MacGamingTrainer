#define _DARWIN_C_SOURCE 1
#include "CommandMailbox.c"
__attribute__((visibility("default")))
int definite(uint32_t outcome, int32_t status, const unsigned char *bytes, size_t length) {
    return mgtMailboxReceiptIsDefinite(outcome, status, bytes, length);
}
__attribute__((visibility("default"))) const uint32_t success = MGT_MAILBOX_SUCCESS, error = MGT_MAILBOX_ERROR;
