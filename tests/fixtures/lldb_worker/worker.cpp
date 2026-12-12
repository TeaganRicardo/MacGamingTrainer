// Opt-in SB API feasibility fixture. The only debug target is our own child.
#include <lldb/API/LLDB.h>
#include <lldb/Host/Config.h>
#include <mach-o/dyld.h>

#include <chrono>
#include <iostream>
#include <signal.h>
#include <spawn.h>
#include <sstream>
#include <string>
#include <string_view>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

using Clock = std::chrono::steady_clock;
extern char **environ;

// A script-enabled LLDB may dlopen libpython during initialization even
// without the Python package. Linked-library inspection alone misses it.
static bool pythonMapped(const char *phase) {
    bool found = false;
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        std::string_view image(path);
        auto name = image.substr(image.rfind('/') + 1);
        if (name.starts_with("libpython") || name.starts_with("liblldbPluginScriptInterpreterPython") ||
            name == "Python" || name == "Python3" || name.starts_with("_lldb.")) {
            std::cerr << phase << ": " << name << '\n';
            found = true;
        }
    }
    return found;
}

static int run(lldb::SBDebugger &debugger, pid_t child, const std::string &arch) {
    debugger.SetAsync(true);
    std::vector<std::string> settings = {
        "symbols.enable-external-lookup false",
        arch == "arm64" ? "target.preload-symbols true" : "target.preload-symbols false",
        "target.load-script-from-symbol-file false",
        "symbols.load-on-demand true",
        "script-lang none"};
    if (arch == "x86_64") settings.emplace_back("target.process.memory-cache-line-size 4096");
    for (const auto &setting : settings) {
        lldb::SBCommandReturnObject result;
        debugger.GetCommandInterpreter().HandleCommand(("settings set " + setting).c_str(), result);
        if (!result.Succeeded()) {
            std::cerr << result.GetError() << '\n';
            return 1;
        }
    }
    auto listener = debugger.GetListener();
    const auto mapped = pythonMapped("created");
    if (!LLDB_ENABLE_PYTHON && mapped) return 1;
    std::cout << "ready " << mapped << std::endl;
    std::string expected;
    while (std::getline(std::cin, expected)) {
        auto target = debugger.CreateTarget("");
        lldb::SBError error;
        const auto start = Clock::now();
        auto process = target.AttachToProcessWithID(listener, child, error);
        const auto elapsed = std::chrono::duration<double>(Clock::now() - start).count();
        if (error.Fail() || !process.IsValid()) {
            if (process.IsValid() && process.Detach().Fail()) std::cerr << "release_failed\n";
            std::cerr << "attach_denied\n";
            return 1;
        }
        auto image = target.GetModuleAtIndex(0);
        const auto *uuid = image.GetUUIDString();
        const auto *triple = image.GetTriple();
        bool match = process.GetProcessID() == static_cast<lldb::pid_t>(child) &&
                     uuid && expected == uuid && triple && std::string(triple).starts_with(arch + "-");
        const auto modules = target.GetNumModules();
        const auto during = pythonMapped("attached");
        auto release = process.Detach();
        const auto after = pythonMapped("detached");
        if (!LLDB_ENABLE_PYTHON && (during || after)) return 1;
        if (release.Fail() || !debugger.DeleteTarget(target)) {
            std::cerr << "release_failed\n";
            return 1;
        }
        struct rusage usage{};
        if (getrusage(RUSAGE_SELF, &usage)) return 1;
        std::cout << (match ? "released" : "incompatible") << ' ' << elapsed << ' '
                  << modules << ' ' << usage.ru_maxrss << std::endl;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    std::istringstream description(lldb::SBDebugger::GetVersionString());
    std::string name, label, version;
    description >> name >> label >> version;
    if (version != PINNED_LLDB_VERSION) {
        std::cerr << "toolchain_mismatch\n";
        return 1;
    }
    auto init = lldb::SBDebugger::InitializeWithErrorHandling();
    if (init.Fail()) {
        std::cerr << "initialize_failed: " << init.GetCString() << '\n';
        return 1;
    }
    const auto mapped = pythonMapped("initialized");
    if (!LLDB_ENABLE_PYTHON && mapped) return 1;
    pid_t child;
    char path[] = "./heartbeat";
    char *args[] = {path, nullptr};
    if (posix_spawn(&child, path, nullptr, nullptr, args, environ)) return 1;
    auto debugger = lldb::SBDebugger::Create(false);
    int result = run(debugger, child, argv[1]);
    lldb::SBDebugger::Destroy(debugger);
    lldb::SBDebugger::Terminate();
    kill(child, SIGTERM);
    waitpid(child, nullptr, 0);
    return result;
}
