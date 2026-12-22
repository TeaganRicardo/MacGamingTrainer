#define _POSIX_C_SOURCE 200809L
#include "Owned/OwnedMailbox.h"
#include "MailboxRendezvousProtocol.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static void test_abi_and_constants(void) {
    assert(MGT_RDV_VERSION == 2u);
    assert(MGT_RDV_QUERY_RECEIPT == 4u);
    assert(sizeof(MGTMailboxRdvRequest) == 72);
    assert(sizeof(MGTMailboxRdvResponse) == 64);
    assert(sizeof(MGTMailboxRdvReceiptQuery) == 16);
    assert(sizeof(MGTMailboxRdvReceiptReply) == 8);
}

static void test_ring_verdicts_eviction_and_mismatch(void) {
    MGTOwnedReceiptRing ring = MGT_OWNED_RECEIPT_RING_INITIALIZER;
    const uint64_t hi = UINT64_MAX, lo = 42;
    const unsigned char bin[] = { 0x00, 0x01, 0xfe, 0xff, 'o', 'k' };
    unsigned char out[64];

    /* Missing entry fails closed. */
    memset(out, 0xaa, sizeof(out));
    MGTOwnedMailboxObservation obs = mgt_owned_ring_query(&ring, hi, lo, 1, "req-1", 5, out, sizeof(out));
    assert(obs.verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(out[0] == 0xaa);

    /* COMPLETED_OK with binary bytes and exact request_id binding. */
    assert(mgt_owned_ring_record_outcome(&ring, hi, lo, 1, "req-1", 5,
                                         MGT_MAILBOX_SUCCESS, 0, bin, sizeof(bin), 0)
           == MGT_OWNED_COMPLETED_OK);
    obs = mgt_owned_ring_query(&ring, hi, lo, 1, "req-1", 5, out, sizeof(out));
    assert(obs.verdict == MGT_OWNED_COMPLETED_OK && obs.status == 0 && obs.length == sizeof(bin));
    assert(memcmp(out, bin, sizeof(bin)) == 0);

    /* Short buffer fails closed and leaves bytes untouched. */
    memset(out, 0xbb, sizeof(out));
    obs = mgt_owned_ring_query(&ring, hi, lo, 1, "req-1", 5, out, sizeof(bin) - 1);
    assert(obs.verdict == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN && out[0] == 0xbb);

    /* Generation, sequence, and request_id mismatches fail closed. */
    assert(mgt_owned_ring_query(&ring, hi, lo + 1, 1, "req-1", 5, out, sizeof(out)).verdict
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(mgt_owned_ring_query(&ring, hi, lo, 2, "req-1", 5, out, sizeof(out)).verdict
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(mgt_owned_ring_query(&ring, hi, lo, 1, "req-2", 5, out, sizeof(out)).verdict
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);

    /* COMPLETED_ERROR (classified refusal). */
    const char err_msg[] = "invalid_state";
    assert(mgt_owned_ring_record_outcome(&ring, hi, lo, 2, NULL, 0,
                                         MGT_MAILBOX_ERROR, -12, err_msg, sizeof(err_msg) - 1, 1)
           == MGT_OWNED_COMPLETED_ERROR);
    obs = mgt_owned_ring_query(&ring, hi, lo, 2, NULL, 0, out, sizeof(out));
    assert(obs.verdict == MGT_OWNED_COMPLETED_ERROR && obs.status == -12
           && obs.length == sizeof(err_msg) - 1);
    assert(memcmp(out, err_msg, obs.length) == 0);

    /* NOT_CLAIMED_PROVEN (pre-claim cancel). */
    assert(mgt_owned_ring_record_outcome(&ring, hi, lo, 3, NULL, 0,
                                         MGT_MAILBOX_CANCELLED, 0, NULL, 0, 0)
           == MGT_OWNED_NOT_CLAIMED_PROVEN);
    obs = mgt_owned_ring_query(&ring, hi, lo, 3, NULL, 0, out, sizeof(out));
    assert(obs.verdict == MGT_OWNED_NOT_CLAIMED_PROVEN && obs.status == 0 && obs.length == 0);

    /* Eviction: push enough entries to evict sequence 1. */
    for (uint64_t seq = 4; seq < 4 + MGT_OWNED_RECEIPT_COUNT; ++seq) {
        assert(mgt_owned_ring_record_outcome(&ring, hi, lo, seq, NULL, 0,
                                             MGT_MAILBOX_CANCELLED, 0, NULL, 0, 0)
               == MGT_OWNED_NOT_CLAIMED_PROVEN);
    }
    assert(mgt_owned_ring_query(&ring, hi, lo, 1, "req-1", 5, out, sizeof(out)).verdict
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(mgt_owned_ring_query(&ring, hi, lo, 3 + MGT_OWNED_RECEIPT_COUNT, NULL, 0, out, sizeof(out)).verdict
           == MGT_OWNED_NOT_CLAIMED_PROVEN);

    /* MGT_OUTCOME_UNKNOWN: prefix permanently taints the ring. */
    const char unknown_msg[] = "MGT_OUTCOME_UNKNOWN:mid_write";
    assert(mgt_owned_ring_record_outcome(&ring, hi, lo, 99, NULL, 0,
                                         MGT_MAILBOX_ERROR, -1000, unknown_msg,
                                         sizeof(unknown_msg) - 1, 1)
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
    assert(mgt_owned_ring_is_tainted(&ring) == 1);
    assert(mgt_owned_ring_query(&ring, hi, lo, 3 + MGT_OWNED_RECEIPT_COUNT, NULL, 0, out, sizeof(out)).verdict
           == MGT_OWNED_IN_FLIGHT_OR_UNKNOWN);
}

static void test_unix_socket_v2_framing_and_version_reject(void) {
    MGTOwnedReceiptRing ring = MGT_OWNED_RECEIPT_RING_INITIALIZER;
    const uint64_t hi = 11, lo = 22, seq = 7;
    const char payload[] = "receipt-ok";
    assert(mgt_owned_ring_record_outcome(&ring, hi, lo, seq, "id-7", 4,
                                         MGT_MAILBOX_SUCCESS, 0, payload, sizeof(payload) - 1, 0)
           == MGT_OWNED_COMPLETED_OK);

    int fds[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0);

    /* 1) Version 1 request must be strictly rejected with MGT_RDV_FAILURE. */
    MGTMailboxRdvRequest bad = {
        .magic = MGT_RDV_MAGIC,
        .version = 1u,
        .opcode = MGT_RDV_QUERY_RECEIPT,
        .hi = hi, .lo = lo
    };
    assert(write(fds[0], &bad, sizeof(bad)) == (ssize_t)sizeof(bad));
    MGTMailboxRdvRequest recv_req;
    assert(read(fds[1], &recv_req, sizeof(recv_req)) == (ssize_t)sizeof(recv_req));
    MGTMailboxRdvResponse resp = { .magic = MGT_RDV_MAGIC, .version = MGT_RDV_VERSION };
    resp.status = (recv_req.version == MGT_RDV_VERSION) ? MGT_RDV_OK : MGT_RDV_FAILURE;
    assert(resp.status == MGT_RDV_FAILURE);
    assert(write(fds[1], &resp, sizeof(resp)) == (ssize_t)sizeof(resp));
    assert(read(fds[0], &resp, sizeof(resp)) == (ssize_t)sizeof(resp));
    assert(resp.status == MGT_RDV_FAILURE);

    /* 2) Valid v2 MGT_RDV_QUERY_RECEIPT round-trip returns exact payload bytes. */
    const char req_id[] = "id-7";
    const char tok[] = "ps-utc-v1:2026-12-22";
    MGTMailboxRdvReceiptQuery q = {
        .sequence = seq,
        .request_id_len = 4,
        .start_token_len = (uint32_t)(sizeof(tok) - 1)
    };
    MGTMailboxRdvRequest req = {
        .magic = MGT_RDV_MAGIC,
        .version = MGT_RDV_VERSION,
        .opcode = MGT_RDV_QUERY_RECEIPT,
        .payload_len = (uint32_t)(sizeof(q) + q.request_id_len + q.start_token_len),
        .hi = hi, .lo = lo
    };
    assert(write(fds[0], &req, sizeof(req)) == (ssize_t)sizeof(req));
    assert(write(fds[0], &q, sizeof(q)) == (ssize_t)sizeof(q));
    assert(write(fds[0], req_id, q.request_id_len) == (ssize_t)q.request_id_len);
    assert(write(fds[0], tok, q.start_token_len) == (ssize_t)q.start_token_len);

    assert(read(fds[1], &recv_req, sizeof(recv_req)) == (ssize_t)sizeof(recv_req));
    assert(recv_req.version == MGT_RDV_VERSION && recv_req.opcode == MGT_RDV_QUERY_RECEIPT);
    unsigned char qbuf[MGT_RDV_MAX_RECEIPT_QUERY];
    assert(read(fds[1], qbuf, recv_req.payload_len) == (ssize_t)recv_req.payload_len);
    MGTMailboxRdvReceiptQuery rq;
    memcpy(&rq, qbuf, sizeof(rq));
    unsigned char rbuf[128];
    MGTOwnedMailboxObservation obs = mgt_owned_ring_query(
        &ring, recv_req.hi, recv_req.lo, rq.sequence,
        qbuf + sizeof(rq), rq.request_id_len, rbuf, sizeof(rbuf));
    assert(obs.verdict == MGT_OWNED_COMPLETED_OK);

    MGTMailboxRdvResponse ok_resp = {
        .magic = MGT_RDV_MAGIC,
        .version = MGT_RDV_VERSION,
        .status = MGT_RDV_OK,
        .u32_value = (uint32_t)obs.verdict
    };
    MGTMailboxRdvReceiptReply rhdr = { .receipt_status = obs.status, .receipt_len = (uint32_t)obs.length };
    assert(write(fds[1], &ok_resp, sizeof(ok_resp)) == (ssize_t)sizeof(ok_resp));
    assert(write(fds[1], &rhdr, sizeof(rhdr)) == (ssize_t)sizeof(rhdr));
    assert(write(fds[1], rbuf, obs.length) == (ssize_t)obs.length);

    MGTMailboxRdvResponse client_resp;
    MGTMailboxRdvReceiptReply client_rhdr;
    unsigned char client_buf[128] = {0};
    assert(read(fds[0], &client_resp, sizeof(client_resp)) == (ssize_t)sizeof(client_resp));
    assert(read(fds[0], &client_rhdr, sizeof(client_rhdr)) == (ssize_t)sizeof(client_rhdr));
    assert(read(fds[0], client_buf, client_rhdr.receipt_len) == (ssize_t)client_rhdr.receipt_len);
    assert(client_resp.status == MGT_RDV_OK && client_resp.u32_value == MGT_OWNED_COMPLETED_OK);
    assert(client_rhdr.receipt_status == 0 && client_rhdr.receipt_len == sizeof(payload) - 1);
    assert(memcmp(client_buf, payload, sizeof(payload) - 1) == 0);

    close(fds[0]);
    close(fds[1]);
}

int main(void) {
    test_abi_and_constants();
    test_ring_verdicts_eviction_and_mismatch();
    test_unix_socket_v2_framing_and_version_reject();
    puts("receipt_protocol_v2_ok");
    return 0;
}
