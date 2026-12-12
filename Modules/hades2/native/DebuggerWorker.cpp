// Read-only Hades II debugger sidecar. Only an owned fixture supplies an entry point.
#include "DebuggerWorker.h"
#include <lldb/API/LLDB.h>
#include <lldb/Host/Config.h>
#include <llvm/Support/JSON.h>

#include <cerrno>
#include <chrono>
#include <cstring>
#include <iostream>
#include <libproc.h>
#include <limits>
#include <mach-o/loader.h>
#include <memory>
#include <signal.h>
#include <sstream>
#include <sys/stat.h>
#include <thread>

static_assert(!LLDB_ENABLE_PYTHON);
namespace json = llvm::json;
using llvm::StringRef;
using Clock = std::chrono::steady_clock;

std::optional<DebuggerOwner> DebuggerOwner::observe(pid_t pid) {
    proc_bsdinfo info{};
    char path[PROC_PIDPATHINFO_MAXSIZE]{};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        proc_pidpath(pid, path, sizeof(path)) <= 0)
        return {};
    return DebuggerOwner{pid, info.pbi_start_tvsec, info.pbi_start_tvusec, path};
}

struct Failure {
    StringRef code;
    StringRef presentation;
    std::string detail;
    json::Array arguments{};
};

class DebuggerSession {
    lldb::SBDebugger debugger;
    std::string architecture;
    std::string expectedUUID;
    const std::optional<DebuggerOwner> owner;
    const std::optional<ResidentMailbox> mailbox;
    lldb::SBTarget target;
    lldb::SBProcess process;
    bool attempted = false;
    bool cleanupPending = false;
    bool pendingResume = false;
    json::Object profile;

    bool matchesImage(lldb::SBModule image, const std::string &identifier) const {
        auto uuid = image.GetUUIDString();
        auto observed = image.GetTriple();
        return uuid && identifier == uuid && observed &&
               (StringRef(observed).starts_with(architecture + "-") ||
                (architecture == "arm64" && StringRef(observed).starts_with("aarch64-")));
    }

    bool prewarm(StringRef executable) {
        if (attempted || process.IsValid() || (owner && executable != owner->executable)) return false;
        attempted = true;
        lldb::SBError error;
        // Keep the parsed modules until debugger destruction, as in Hades2LuaTransport.prewarm.
        auto triple = architecture + "-apple-macosx";
        auto file = debugger.CreateTarget(executable.str().c_str(), triple.c_str(), nullptr, true, error);
        return error.Success() && file.IsValid() && file.GetNumModules() &&
               matchesImage(file.GetModuleAtIndex(0), expectedUUID);
    }

    json::Object state() {
        return json::Object{
            {"pid", process.IsValid() ? json::Value(owner->pid) : json::Value(nullptr)},
            {"tainted", false},
            {"cleanupPending", cleanupPending},
            {"pendingResumePid", pendingResume ? json::Value(owner->pid) : json::Value(nullptr)},
            {"lastDuration", 0.0},
            {"lastExpressionDuration", 0.0},
            {"lastAttachProfile", json::Object(profile)},
            {"lastMailboxProfile", json::Object{}}};
    }

    json::Object rejection(json::Value id, Failure reason) {
        return json::Object{{"id", std::move(id)},
                            {"state", state()},
                            {"error", json::Object{{"code", reason.code},
                                                   {"presentation", reason.presentation},
                                                   {"diagnostic", std::move(reason.detail)},
                                                   {"arguments", std::move(reason.arguments)}}}};
    }

    json::Object rejection(json::Value id, StringRef detail) {
        return rejection(std::move(id),
                         Failure{"debugger_protocol", "hades2.error.debuggerProtocol", detail.str()});
    }

    lldb::StateType observedState() {
        auto listener = debugger.GetListener();
        lldb::SBEvent event;
        while (listener.GetNextEvent(event)) {
            // LLDB applies state changes as their events leave the queue.
        }
        return process.GetState();
    }

    static bool terminal(lldb::StateType state) {
        return state == lldb::eStateExited || state == lldb::eStateDetached || state == lldb::eStateInvalid;
    }

    bool alive() {
        return process.IsValid() && !terminal(observedState()) && DebuggerOwner::observe(owner->pid) == owner;
    }

    lldb::StateType awaitState(lldb::StateType wanted) {
        auto deadline = Clock::now() + std::chrono::seconds(3);
        auto state = observedState();
        while (state != wanted && !terminal(state) && Clock::now() < deadline) {
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
            state = observedState();
        }
        return state;
    }

    // Check the mapped image, not just prewarm's on-disk SBModule. No RPC
    // accepts an address, script or expression.
    bool verifyHeader() {
        auto image = target.GetModuleAtIndex(0);
        if (!matchesImage(image, expectedUUID)) return false;
        auto address = image.GetObjectFileHeaderAddress().GetLoadAddress(target);
        if (address == LLDB_INVALID_ADDRESS) return false;
        mach_header_64 header{};
        lldb::SBError error;
        auto size = process.ReadMemory(address, &header, sizeof(header), error);
        return error.Success() && size == sizeof(header) && header.magic == MH_MAGIC_64 &&
               header.filetype == MH_EXECUTE && header.cputype == CPU_TYPE_ARM64;
    }

    bool residentReady() {
        for (const auto &expected : mailbox->images) {
            auto image = target.FindModule(lldb::SBFileSpec(expected.path.c_str()));
            char path[PATH_MAX]{};
            if (!matchesImage(image, expected.uuid) || !image.GetFileSpec().GetPath(path, sizeof(path)) ||
                path != expected.path ||
                image.GetObjectFileHeaderAddress().GetLoadAddress(target) == LLDB_INVALID_ADDRESS)
                return false;
        }
        // The Swift client separately authenticates the live peer and mailbox UUIDs.
        struct stat socket{};
        return !mailbox->images.empty() && lstat(mailbox->socketPath.c_str(), &socket) == 0 &&
               S_ISSOCK(socket.st_mode);
    }

    std::optional<Failure> release() {
        cleanupPending = true;
        if (process.IsValid()) {
            auto state = observedState();
            if (state != lldb::eStateStopped && !terminal(state)) {
                // A target may exit between the kernel identity check and
                // LLDB's stop event. A confirmed exit needs no stop or resume.
                auto stop = process.Stop();
                state = awaitState(lldb::eStateStopped);
                if (state != lldb::eStateStopped && !terminal(state)) {
                    return Failure{"stop_failed", "hades2.error.pauseFailed",
                                   stop.Fail() ? stop.GetCString() : "Stop before detach timed out"};
                }
            }
            if (state == lldb::eStateStopped) {
                auto error = process.Detach();
                if (error.Fail() && !terminal(observedState()))
                    return Failure{"detach_failed", "hades2.error.debuggerCallFailed", error.GetCString()};
                pendingResume = error.Success();
            }
        }
        process = {};
        if (pendingResume) {
            // Recheck before the OS handoff. Never signal a replacement.
            auto current = DebuggerOwner::observe(owner->pid);
            if ((!current && errno != ESRCH) ||
                (current == owner && kill(owner->pid, SIGCONT) < 0 && errno != ESRCH)) {
                std::string message = strerror(errno);
                return Failure{"resume_failed", "hades2.error.resumeFailed", message, json::Array{message}};
            }
            pendingResume = false;
        }
        if (target.IsValid()) {
            debugger.DeleteTarget(target);
            target = {};
        }
        cleanupPending = false;
        return {};
    }

    std::optional<Failure> attach(pid_t pid, bool handoff) {
        Failure stale{"disconnected", "hades2.error.notAttached", "Target lifetime changed"};
        if (!owner || owner->pid != pid || DebuggerOwner::observe(pid) != owner) return stale;
        if (!handoff && !cleanupPending && alive()) {
            profile = json::Object{{"reused", true}, {"total", 0.0}};
            return {};
        }
        if (auto error = release()) return error;
        auto started = Clock::now();
        auto rollback = [&](Failure failure) -> std::optional<Failure> {
            profile["total"] = std::chrono::duration<double>(Clock::now() - started).count();
            if (auto error = release()) failure.detail += "; rollback: " + error->detail;
            return failure;
        };
        target = debugger.CreateTarget("");
        auto listener = debugger.GetListener();
        lldb::SBError error;
        auto phase = Clock::now();
        process = target.AttachToProcessWithID(listener, pid, error);
        profile =
            json::Object{{"attachProcess", std::chrono::duration<double>(Clock::now() - phase).count()}};
        if (error.Fail() || !process.IsValid()) {
            std::string reason = error.Fail() ? error.GetCString() : "Invalid process";
            return rollback({"attach_denied", "hades2.error.attachDenied", reason, json::Array{reason}});
        }
        if (process.GetProcessID() != static_cast<lldb::pid_t>(pid) || DebuggerOwner::observe(pid) != owner)
            return rollback(stale);
        if (observedState() != lldb::eStateStopped)
            return rollback({"stop_failed", "hades2.error.pauseFailed", "Missing attach stop"});
        if (!verifyHeader())
            return rollback({"incompatible", "hades2.error.unsupportedBuild", "Mismatched running image",
                             json::Array{"Hades II"}});
        if (handoff) {
            if (!residentReady())
                return rollback({"incompatible", "hades2.error.commandConnectionUnavailable",
                                 "Expected resident mailbox helper or socket not found"});
            auto error = release();
            profile["total"] = std::chrono::duration<double>(Clock::now() - started).count();
            if (error) return error;
            if (DebuggerOwner::observe(pid) != owner) return stale;
            return {};
        }
        auto resume = process.Continue();
        auto resumed = awaitState(lldb::eStateRunning);
        if (terminal(resumed)) return rollback(stale);
        if (resumed != lldb::eStateRunning) {
            std::string detail = resume.Fail() ? resume.GetCString() : "No running event";
            return rollback({"resume_failed", "hades2.error.resumeFailed", detail, json::Array{detail}});
        }
        profile["total"] = std::chrono::duration<double>(Clock::now() - started).count();
        return {};
    }

  public:
    DebuggerSession(std::string arch, std::string uuid, std::optional<DebuggerOwner> selected,
                    std::optional<ResidentMailbox> resident)
        : debugger(lldb::SBDebugger::Create(false)), architecture(std::move(arch)),
          expectedUUID(std::move(uuid)), owner(std::move(selected)), mailbox(std::move(resident)) {}

    std::optional<Failure> close() {
        if (auto error = release()) return error;
        if (debugger.IsValid()) lldb::SBDebugger::Destroy(debugger);
        return {};
    }

    bool configure() {
        if (!debugger.IsValid()) return false;
        debugger.SetAsync(true);
        for (auto setting :
             {"symbols.enable-external-lookup false", "target.preload-symbols true", "script-lang none",
              "target.load-script-from-symbol-file false", "symbols.load-on-demand true"}) {
            lldb::SBCommandReturnObject result;
            debugger.GetCommandInterpreter().HandleCommand(("settings set " + std::string(setting)).c_str(),
                                                           result);
            if (!result.Succeeded()) {
                std::cerr << result.GetError() << '\n';
                return false;
            }
        }
        return true;
    }

    json::Object reply(StringRef line) {
        auto parsed = json::parse(line);
        if (!parsed) {
            llvm::consumeError(parsed.takeError());
            return rejection(nullptr, "invalid JSON");
        }
        auto request = parsed->getAsObject();
        if (!request) return rejection(nullptr, "expected a request object");
        auto id = request->getString("id");
        if (!id || id->empty()) return rejection(nullptr, "missing request id");
        auto method = request->getString("method");
        auto params = request->getObject("params");
        if (!method || (request->get("params") && !params)) return rejection(id->str(), "invalid request");
        json::Value result = nullptr;
        if (*method == "hello") {
            json::Array capabilities{"prewarm"};
            if (owner) capabilities.push_back("verifiedReadOnlyAttach");
            if (mailbox) capabilities.push_back("verifiedResidentHandoff");
            result = json::Object{{"protocolVersion", 1}, {"capabilities", std::move(capabilities)}};
        } else if (*method == "transport.prewarm") {
            auto path = params ? params->getString("executable") : std::nullopt;
            if (!path || path->empty() || path->contains('\0'))
                return rejection(id->str(), "invalid executable");
            result = prewarm(*path);
        } else if (*method == "transport.alive") {
            result = alive();
        } else if (*method == "transport.attach" || *method == "transport.bootstrap_mailbox") {
            const auto *value = params ? params->get("pid") : nullptr;
            // getInteger also accepts integral doubles. The v1 PID is an integer.
            auto pid = value ? value->getAsUINT64() : std::nullopt;
            if (!pid || !*pid || *pid > std::numeric_limits<pid_t>::max())
                return rejection(id->str(), "invalid pid");
            bool handoff = *method == "transport.bootstrap_mailbox";
            if (handoff) {
                auto identity = params->getString("processIdentity");
                auto socket = params->getString("socketPath");
                if (!identity || !socket) return rejection(id->str(), "missing mailbox owner");
                if (!mailbox || *identity != mailbox->processIdentity || *socket != mailbox->socketPath)
                    return rejection(id->str(), Failure{"disconnected", "hades2.error.notAttached",
                                                        "Mailbox owner or endpoint changed"});
            }
            if (auto error = attach(static_cast<pid_t>(*pid), handoff))
                return rejection(id->str(), std::move(*error));
            result = true;
        } else if (*method == "transport.detach" || *method == "transport.close") {
            if (auto error = *method == "transport.close" ? close() : release())
                return rejection(id->str(), std::move(*error));
            result = true;
        } else {
            return rejection(id->str(), "unsupported debugger worker method");
        }
        return json::Object{{"id", id->str()}, {"state", state()}, {"result", std::move(result)}};
    }

    int serve() {
        // Same 8 MiB including newline as core.sidecar. Never parse an
        // oversized prefix as an independent request.
        constexpr size_t limit = 8 * 1024 * 1024;
        auto buffer = std::make_unique_for_overwrite<char[]>(limit + 1);
        while (debugger.IsValid()) {
            std::cin.getline(buffer.get(), limit + 1);
            if (std::cin.bad()) return 1;
            size_t size = std::cin.gcount();
            if (!size) break;
            bool tooLong = std::cin.fail() || size > limit;
            if (std::cin.fail()) {
                std::cin.clear();
                std::cin.ignore(std::numeric_limits<std::streamsize>::max(), '\n');
            }
            auto response = tooLong ? rejection(nullptr, "oversized request")
                                    : reply(StringRef(buffer.get(), size - (std::cin.eof() ? 0 : 1)));
            std::string text;
            llvm::raw_string_ostream(text) << json::Value(std::move(response));
            if (text.size() >= limit || !(std::cout << text << std::endl)) return 1;
        }
        return 0;
    }
};

int runDebuggerWorker(const char *architecture, const char *uuid, std::optional<DebuggerOwner> owner,
                      std::optional<ResidentMailbox> mailbox) {
    std::istringstream description(lldb::SBDebugger::GetVersionString());
    std::string name, label, version;
    description >> name >> label >> version;
    if (version != PINNED_LLDB_VERSION) return 1;
    auto error = lldb::SBDebugger::InitializeWithErrorHandling();
    if (error.Fail()) {
        std::cerr << error.GetCString() << '\n';
        return 1;
    }
    int status = 1;
    {
        DebuggerSession session(architecture, uuid, std::move(owner), std::move(mailbox));
        if (session.configure()) status = session.serve();
        if (auto failure = session.close()) {
            std::cerr << failure->detail << '\n';
            status = 1;
        }
    }
    lldb::SBDebugger::Terminate();
    return status;
}
