/* The start of the arguments that Core's Arm64MachBootstrap hands an arm64
 * game's MGTCommandMailboxDirectEntry. The game's worker writes the block, so
 * a game's own fields follow this header at offsets its Swift layout repeats. */
#ifndef MGT_ARM64_BOOTSTRAP_ARGS_H
#define MGT_ARM64_BOOTSTRAP_ARGS_H
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#define MGT_ARM64_BOOTSTRAP_VERSION UINT32_C(1)
enum {
    MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY = 256,
    MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY = 4096,
    /* Nothing changed in the game; the same request may succeed later. */
    INSTALL_NOT_READY = -4
};

typedef struct {
    uint32_t version;
    _Atomic uint32_t done; /* The worker owns the block again once this is set. */
    int32_t status;
    uint32_t reserved;
    uint64_t image_base;
    uint64_t deadline_ns; /* CLOCK_MONOTONIC: no change to the game may start after it. */
    uint8_t expected_mailbox_uuid[16];
} MGTArm64BootstrapHeader;

_Static_assert(offsetof(MGTArm64BootstrapHeader, version) == 0, "version offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, done) == 4, "done offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, status) == 8, "status offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, reserved) == 12, "reserved offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, image_base) == 16, "image_base offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, deadline_ns) == 24, "deadline offset mismatch");
_Static_assert(offsetof(MGTArm64BootstrapHeader, expected_mailbox_uuid) == 32, "mailbox uuid offset mismatch");
_Static_assert(sizeof(MGTArm64BootstrapHeader) == 48, "MGTArm64BootstrapHeader size mismatch");

/* The whole block of a game that needs only the socket path. */
typedef struct {
    MGTArm64BootstrapHeader header;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char output[MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY];
} MGTSocketBootstrapArgs;

/* SocketDirectBootstrap.swift writes this layout. */
_Static_assert(offsetof(MGTSocketBootstrapArgs, socket_path) == 48, "socket_path offset mismatch");
_Static_assert(offsetof(MGTSocketBootstrapArgs, output) == 304, "output offset mismatch");
_Static_assert(sizeof(MGTSocketBootstrapArgs) == 4400, "MGTSocketBootstrapArgs size mismatch");

#endif
