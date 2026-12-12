// Only this test executable supplies a target to the read-only Hades II worker.
#include "../../native/DebuggerWorker.h"

#include <ctime>
#include <libproc.h>
#include <limits.h>
#include <unistd.h>

static std::optional<DebuggerOwner> heartbeat(const std::string &identity) {
    char expected[PATH_MAX];
    if (!realpath("./heartbeat", expected)) return {};
    pid_t children[8]{};
    if (getppid() == 1 || proc_listchildpids(getppid(), children, sizeof(children)) <= 0) return {};
    for (auto pid : children) {
        if (pid <= 0 || pid == getpid()) continue;
        auto child = DebuggerOwner::observe(pid);
        if (!child || child->executable != expected) continue;
        // Match the UTC identity from Core, then retain the kernel microseconds too.
        time_t seconds = child->seconds;
        struct tm utc{};
        char stamp[64];
        gmtime_r(&seconds, &utc);
        strftime(stamp, sizeof(stamp), "ps-utc-v1:%a %b %e %T %Y", &utc);
        std::string normalized(stamp);
        auto space = normalized.find("  ");
        if (space != std::string::npos) normalized.erase(space, 1);
        if (normalized == identity) return child;
    }
    return {};
}

int main(int argc, char **argv) {
    if (argc < 3 || argc > 6) return 2;
    auto owner = argc >= 4 ? heartbeat(argv[3]) : std::nullopt;
    std::optional<ResidentMailbox> mailbox;
    if (owner && argc >= 5) {
        char directory[PATH_MAX];
        if (!getcwd(directory, sizeof(directory))) return 2;
        auto root = std::string(directory);
        mailbox = ResidentMailbox{argv[3],
                                  root + "/mgt-r-test-" + std::to_string(owner->pid) + ".sock",
                                  {{root + "/owned.dylib", argv[4]}}};
        if (argc == 6) {
            char helper[PATH_MAX];
            if (!realpath("../../../Backend/core/native/libMGTTimeWarp.dylib", helper)) return 2;
            mailbox->images.push_back({helper, argv[5]});
        }
    }
    return runDebuggerWorker(argv[1], argv[2], std::move(owner), std::move(mailbox));
}
