/* Wire layout shared by the listener and Swift producer. */
#ifndef MGT_MAILBOX_RENDEZVOUS_PROTOCOL_H
#define MGT_MAILBOX_RENDEZVOUS_PROTOCOL_H
#include "MailboxProtocol.h"

#define MGT_RDV_MAGIC UINT32_C(0x4d475452)
#define MGT_RDV_VERSION UINT32_C(2)
#define MGT_RDV_MAX_DIAG 1024u
#define MGT_RDV_MAX_PAYLOAD 24u
#define MGT_RDV_MAX_RECEIPT_QUERY 1040u /* 16-byte header + 512 request_id + 512 start_token */

enum {
    MGT_RDV_PING = 1u,
    MGT_RDV_INSTALL_SLOT = 2u,
    MGT_RDV_CONTROL = 3u,
    MGT_RDV_QUERY_RECEIPT = 4u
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
    MGT_RDV_RESP_TAINTED = 1u << 1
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

typedef struct {
    uint64_t sequence;
    uint32_t request_id_len;
    uint32_t start_token_len;
} MGTMailboxRdvReceiptQuery;

typedef struct {
    int32_t receipt_status;
    uint32_t receipt_len;
} MGTMailboxRdvReceiptReply;

_Static_assert(sizeof(MGTMailboxRdvRequest) == 72, "Rendezvous request ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvResponse) == 64, "Rendezvous response ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvReceiptQuery) == 16, "Receipt query ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvReceiptReply) == 8, "Receipt reply ABI mismatch");

#endif
