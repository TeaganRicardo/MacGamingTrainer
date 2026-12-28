/* C <-> HashLink 1.10 globals-block bridge contract for Dead Cells Route C
 * (#1721 -> #1722).
 *
 * The slim Direct overlay appends a helper-owned globals region immediately
 * after stock globals (index >= stock_nglobals, 20405 on Steam build 23762174).
 * CommandMailbox.c allocates this appended region within +/-2 GiB of
 * m1->globals_data (so signed 32-bit hl_module.globals_indexes reach every slot
 * under macOS ASLR + Rosetta 2) and registers every pointer-typed appended
 * global (kind >= HL_HBYTES) with hl_add_root before patching any entry point.
 *
 * The first DC_DIRECT_BRIDGE_GLOBAL_COUNT (8) appended globals form the fixed
 * mailbox handshake between SDL_GL_SwapWindow (C) and Boot.update (fn 6130,
 * HL), both executing on the game's main thread:
 *
 *   offset +0  requestSequence   (HI32,    int32_t)        C -> HL
 *   offset +1  requestBytes      (HBYTES,  const uint8_t*) C -> HL (GC root)
 *   offset +2  requestLength     (HI32,    int32_t)        C -> HL
 *   offset +3  startedSequence   (HI32,    int32_t)        HL -> C
 *   offset +4  responseSequence  (HI32,    int32_t)        HL -> C
 *   offset +5  responseStatus    (HI32,    int32_t)        HL -> C
 *   offset +6  responseText      (HOBJ,    hl_string*)     HL -> C (GC root)
 *   offset +7  frameCount        (HI32,    int32_t)        HL -> C
 *
 * Main-thread handshake & Hard Rule 2 (never replay unknown outcomes):
 *   1. C writes requestBytes (pointing to an immutable C-owned packet buffer
 *      starting with fields.py REQUEST_HEADER <iiiii>) and requestLength, then
 *      publishes requestSequence = ++transport_seq (> 0, monotonic across
 *      trainer reconnects).
 *   2. On the next Boot.update, HL increments frameCount and compares
 *      requestSequence against startedSequence. If requestSequence <=
 *      startedSequence, HL skips request handling immediately.
 *   3. If requestBytes == NULL or requestLength < 20, HL sets
 *      startedSequence = requestSequence, responseText = NULL,
 *      responseStatus = DC_RESP_MALFORMED (3), responseSequence = requestSequence.
 *   4. If the game is outside an active run (any of Game.ME, hero, data,
 *      _level, map, inventory, user, itemMeta is NULL), HL mutates zero game
 *      state and sets startedSequence = requestSequence, responseText = NULL,
 *      responseStatus = DC_RESP_WAITING (2), responseSequence = requestSequence.
 *   5. Otherwise HL commits at-most-once execution by setting
 *      startedSequence = requestSequence BEFORE running any command, wraps
 *      (requestBytes, requestLength) in a haxe.io.Bytes view without disk I/O,
 *      runs the native command/observation handlers (preserving Hero.addMoney /
 *      removeMoney and all receipt tokens, including metric locks), and finally writes responseText,
 *      responseStatus = DC_RESP_READY (1), and responseSequence = requestSequence.
 *   6. If an uncaught HL exception aborts Boot.update between steps 5's commit
 *      and completion, C observes startedSequence == requestSequence while
 *      responseSequence < requestSequence on the next SDL_GL_SwapWindow and
 *      immediately fences the mailbox as MGT_MAILBOX_UNKNOWN; Boot.update will
 *      never replay requestSequence on subsequent frames.
 *   7. If Boot.update ticks without reaching requestSequence, or does not tick
 *      before the bridge deadline (loading screens present frames without it),
 *      startedSequence < requestSequence proves that no command ran. C advances
 *      startedSequence to requestSequence itself, so the request can never run
 *      late, and refuses it as not started.
 */
#ifndef MGT_DEADCELLS_DIRECT_OVERLAY_ABI_H
#define MGT_DEADCELLS_DIRECT_OVERLAY_ABI_H

#include <stddef.h>
#include <stdint.h>
#include "HashLinkABI.h"

#define DC_DIRECT_OVERLAY_ABI_VERSION 1
/* overlaySHA256 of data/direct_overlay_patch.json. The library's identity covers
 * this folder, so a game still running another overlay is refused on reconnect. */
#define DC_DIRECT_OVERLAY_SHA256 "1a12c5f9e4a5060adc8cd1885bfafeffa1bb114eeaee7dbb5d453e1fbe5fdfd1"
#define DC_DIRECT_BRIDGE_GLOBAL_COUNT 8
/* Receipt tokens are UTF-8 and separated by ASCII Unit Separator (0x1f), so
 * dynamic game strings may safely contain spaces or non-ASCII characters. */
#define DC_RECEIPT_SEPARATOR 0x1f

/* Pinned Steam build 23762174 (hlboot.dat SHA-256 3d0b4b5b...dd84e). */
#define DC_STOCK_HL_VERSION 4
#define DC_STOCK_NTYPES 25079
#define DC_STOCK_NGLOBALS 20405
#define DC_STOCK_NNATIVES 503
#define DC_STOCK_NFUNCTIONS 37448
#define DC_STOCK_NFLOATS 1939
#define DC_STOCK_NCONSTANTS 16574
#define DC_BOOT_UPDATE_FINDEX 6130

/* Relative indices from stock_nglobals into the appended globals region. */
enum {
    DC_GLOBAL_REQ_SEQ = 0,
    DC_GLOBAL_REQ_BYTES = 1,
    DC_GLOBAL_REQ_LEN = 2,
    DC_GLOBAL_STARTED_SEQ = 3,
    DC_GLOBAL_RESP_SEQ = 4,
    DC_GLOBAL_RESP_STATUS = 5,
    DC_GLOBAL_RESP_TEXT = 6,
    DC_GLOBAL_FRAME_COUNT = 7
};

/* Response status values written by Boot.update into DC_GLOBAL_RESP_STATUS. */
enum {
    DC_RESP_NONE = 0,
    DC_RESP_READY = 1,
    DC_RESP_WAITING = 2,
    DC_RESP_MALFORMED = 3
};

/* HashLink 1.10 String object layout (type 13 in hlboot.dat):
 * field 0: bytes (HBYTES, UTF-16LE hl_uchar*, NUL-terminated)
 * field 1: length (HI32, UTF-16 code unit count) */
typedef struct {
    hl_type *t;
    const hl_uchar *bytes;
    int32_t length;
} hl_string;

#if UINTPTR_MAX == UINT64_MAX
_Static_assert(offsetof(hl_string, t) == 0, "HashLink hl_string.t offset");
_Static_assert(offsetof(hl_string, bytes) == 8, "HashLink hl_string.bytes offset");
_Static_assert(offsetof(hl_string, length) == 16, "HashLink hl_string.length offset");
#endif

#endif
