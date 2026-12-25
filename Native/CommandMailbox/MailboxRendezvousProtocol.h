/* Wire layout shared by the listener and Swift producer. */
#ifndef MGT_MAILBOX_RENDEZVOUS_PROTOCOL_H
#define MGT_MAILBOX_RENDEZVOUS_PROTOCOL_H
#include "MailboxProtocol.h"
#include <stdio.h>

#define MGT_RDV_MAGIC UINT32_C(0x4d475452)
#define MGT_RDV_VERSION UINT32_C(1)
#define MGT_RDV_MAX_DIAG 1024u
#define MGT_RDV_MAX_PAYLOAD 24u

/* The listener's socket name in the private temporary directory. The library
 * and the worker derive the same one for a game's tag and process. */
static inline int mgtRdvSocketName(char *output, size_t capacity, const char *tag, int32_t pid) {
    int length = snprintf(output, capacity, "mgt-r-%s-%d.sock", tag, pid);
    return length > 0 && (size_t)length < capacity;
}

enum {
    MGT_RDV_PING = 1u,
    MGT_RDV_INSTALL_SLOT = 2u,
    MGT_RDV_CONTROL = 3u,
    MGT_RDV_RETAINED_RECEIPT = 4u
};

/* Subops of MGT_RDV_RETAINED_RECEIPT. Each carries a MGTMailboxRdvRetainedKey
 * payload, and the header names the current lease. READ also carries one
 * descriptor: a private regular file that receives the header and bytes. */
enum {
    MGT_RDV_RETAINED_READ = 1u,
    MGT_RDV_RETAINED_ACCEPT = 2u,
    MGT_RDV_RETAINED_REJECT = 3u
};

enum {
    MGT_RDV_OK = 0,
    MGT_RDV_FAILURE = MGT_MAILBOX_INSTALL_FAILURE,
    MGT_RDV_WAITING = -3,
    MGT_RDV_MISMATCH = -4,
    MGT_RDV_UNSUPPORTED = -5,
    MGT_RDV_UNAUTHORIZED = -6
};

enum {
    MGT_RDV_RESP_READY = 1u << 0,
    MGT_RDV_RESP_TAINTED = 1u << 1,
    /* A retired lease's receipt waits for the current producer to resolve it. */
    MGT_RDV_RESP_RECEIPT_PENDING = 1u << 2
};

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t opcode;
    uint32_t subop;
    uint32_t payload_len;
    uint32_t reserved;
    uint64_t hi;
    uint64_t lo;
    uint8_t dylib_uuid[16];
    uint8_t game_uuid[16];
} MGTMailboxRdvRequest;

typedef struct {
    uint32_t magic;
    uint32_t version;
    int32_t status;
    uint32_t flags;
    uint32_t u32_value;
    uint32_t diag_len;
    double f64_value;
    uint8_t dylib_uuid[16];
    uint8_t game_uuid[16];
} MGTMailboxRdvResponse;

_Static_assert(sizeof(MGTMailboxRdvRequest) == 72, "Rendezvous request ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvResponse) == 64, "Rendezvous response ABI mismatch");

/* The retired lease's generation and the sequence of its receipt. */
typedef struct {
    uint64_t generation_hi;
    uint64_t generation_lo;
    uint64_t sequence;
} MGTMailboxRdvRetainedKey;

#define MGT_RDV_RETAINED_MAGIC UINT32_C(0x4d475252)
#define MGT_RDV_RETAINED_VERSION UINT32_C(1)

/* Written at offset 0 of a READ descriptor; `length` result bytes follow. */
typedef struct {
    uint32_t magic;
    uint32_t version;
    uint64_t generation_hi;
    uint64_t generation_lo;
    uint64_t sequence;
    uint32_t outcome;
    int32_t status;
    uint32_t length;
    uint32_t reserved;
} MGTMailboxRdvRetainedHeader;

_Static_assert(sizeof(MGTMailboxRdvRetainedKey) == 24, "Retained receipt key ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvRetainedKey) <= MGT_RDV_MAX_PAYLOAD, "Retained receipt key exceeds payload");
_Static_assert(sizeof(MGTMailboxRdvRetainedHeader) == 48, "Retained receipt header ABI mismatch");

#endif
