// Opt-in, file-only slice of the Hades II debugger sidecar. No process control.
#include <lldb/API/LLDB.h>
#include <lldb/Host/Config.h>
#include <llvm/Support/JSON.h>

#include <iostream>
#include <limits>
#include <memory>
#include <sstream>
#include <string>

static_assert(!LLDB_ENABLE_PYTHON);
namespace json = llvm::json;
using llvm::StringRef;

// This worker never owns a process. Never reuse this state for an attaching
// worker: release there also needs the pending resume and taint observations.
static json::Object releasedState() {
    return json::Object{{"pid", nullptr},
                        {"tainted", false},
                        {"cleanupPending", false},
                        {"pendingResumePid", nullptr},
                        {"lastDuration", 0.0},
                        {"lastExpressionDuration", 0.0},
                        {"lastAttachProfile", json::Object{}},
                        {"lastMailboxProfile", json::Object{}}};
}

static json::Object rejection(json::Value id, StringRef detail) {
    return json::Object{{"id", std::move(id)},
                        {"state", releasedState()},
                        {"error", json::Object{{"code", "debugger_protocol"},
                                               {"presentation", "hades2.error.debuggerProtocol"},
                                               {"diagnostic", detail},
                                               {"arguments", json::Array{}}}}};
}

class PrewarmSession {
    lldb::SBDebugger debugger;
    std::string architecture;
    std::string expectedUUID;
    bool attempted = false;

    bool prewarm(StringRef executable) {
        if (attempted) return false;
        attempted = true;
        lldb::SBError error;
        // CreateTarget retains the parsed modules until debugger destruction,
        // just like Hades2LuaTransport.prewarm. No process is started or stopped.
        auto triple = architecture + "-apple-macosx";
        auto target = debugger.CreateTarget(executable.str().c_str(), triple.c_str(), nullptr, true, error);
        if (error.Fail() || !target.IsValid() || !target.GetNumModules()) return false;
        auto image = target.GetModuleAtIndex(0);
        auto uuid = image.GetUUIDString();
        auto observed = image.GetTriple();
        return uuid && expectedUUID == uuid && observed &&
               StringRef(observed).starts_with(architecture + "-");
    }

  public:
    PrewarmSession(std::string arch, std::string uuid)
        : debugger(lldb::SBDebugger::Create(false)), architecture(std::move(arch)),
          expectedUUID(std::move(uuid)) {}
    ~PrewarmSession() { close(); }

    void close() {
        if (debugger.IsValid()) lldb::SBDebugger::Destroy(debugger);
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
            result = json::Object{{"protocolVersion", 1}, {"capabilities", json::Array{"prewarm"}}};
        } else if (*method == "transport.prewarm") {
            auto path = params ? params->getString("executable") : std::nullopt;
            if (!path || path->empty() || path->contains('\0'))
                return rejection(id->str(), "invalid executable");
            result = prewarm(*path);
        } else if (*method == "transport.alive") {
            result = false;
        } else if (*method == "transport.detach") {
            result = true;
        } else if (*method == "transport.close") {
            close();
            result = true;
        } else {
            return rejection(id->str(), "unsupported prewarm worker method");
        }
        return json::Object{{"id", id->str()}, {"state", releasedState()}, {"result", std::move(result)}};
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

int main(int argc, char **argv) {
    if (argc != 3) return 2; // Expected architecture and UUID, from the adapter.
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
        PrewarmSession session(argv[1], argv[2]);
        if (session.configure()) status = session.serve();
    }
    lldb::SBDebugger::Terminate();
    return status;
}
