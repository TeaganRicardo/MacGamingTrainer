#pragma once

#include <optional>
#include <string>
#include <sys/types.h>

// Selected once at worker launch. An RPC may refer to this lifetime, never
// retarget the worker by supplying a different PID.
struct DebuggerOwner {
    pid_t pid;
    uint64_t seconds;
    uint64_t micros;
    std::string executable;

    static std::optional<DebuggerOwner> observe(pid_t pid);
    bool operator==(const DebuggerOwner &) const = default;
};

int runDebuggerWorker(const char *architecture, const char *uuid, std::optional<DebuggerOwner> owner);
