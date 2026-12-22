import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

let args = CommandLine.arguments
let fm = FileManager.default
if args[1] == "worker" {
    var mask = sigset_t()
    sigemptyset(&mask)
    sigaddset(&mask, SIGTERM)
    precondition(pthread_sigmask(SIG_BLOCK, &mask, nil) == 0)
    try Data("\(getpid()) \(getpgrp())\n".utf8).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
    print("fixture-worker-ready")
    fflush(stdout)
    if args[2] == "graceful" {
        var received: Int32 = 0
        precondition(sigwait(&mask, &received) == 0 && received == SIGTERM)
        print("fixture-worker-graceful-stop")
    } else if args[2] == "signal-dispositions" {
        var activeMask = sigset_t()
        precondition(pthread_sigmask(SIG_BLOCK, nil, &activeMask) == 0)
        for number in [SIGPIPE, SIGXFSZ] {
            precondition(sigismember(&activeMask, number) == 0)
            precondition(raise(number) == 0)
        }
        print("fixture-worker-sigpipe-sigxfsz-ignored")
    } else {
        while true { Thread.sleep(forTimeInterval: 0.1) }
    }
} else {
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: args[2])
    probe.arguments = ["worker", args[3], args[4]]
    probe.standardOutput = FileHandle.standardOutput
    probe.standardError = FileHandle.standardError
    try probe.run()
    let end = ProcessInfo.processInfo.systemUptime + 3
    while !fm.fileExists(atPath: args[4]) {
        precondition(probe.isRunning && ProcessInfo.processInfo.systemUptime < end)
        Thread.sleep(forTimeInterval: 0.005)
    }
    if args[3] == "graceful" {
        probe.terminate()
        probe.waitUntilExit()
        precondition(probe.terminationReason == .exit && probe.terminationStatus == 0)
        print("fixture-host-done")
    } else if args[3] == "signal-dispositions" {
        probe.waitUntilExit()
        precondition(probe.terminationReason == .exit && probe.terminationStatus == 0)
        print("fixture-host-done")
    } else if args[3] == "held-pipe" {
        exit(0)  // This owned worker still holds the inherited output streams.
    } else {
        while true { Thread.sleep(forTimeInterval: 0.1) }
    }
}
