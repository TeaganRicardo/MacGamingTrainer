import AppKit
import Combine
import Darwin
import Foundation

/// Atomically published process presence and definitive launch generation.
/// Consumers must never see an intermediate running=true / old-generation
/// snapshot from a single NSWorkspace didLaunch notification.
package struct TrainerTargetObservation: Equatable {
    package let isRunning: Bool
    let launchGeneration: UInt
    package let processIdentifier: pid_t?
    package let runningProcessIdentifiers: Set<pid_t>

    init(
        isRunning: Bool,
        launchGeneration: UInt,
        processIdentifier: pid_t? = nil,
        runningProcessIdentifiers: Set<pid_t>? = nil
    ) {
        self.isRunning = isRunning
        self.launchGeneration = launchGeneration
        self.processIdentifier = processIdentifier
        self.runningProcessIdentifiers = runningProcessIdentifiers
            ?? (processIdentifier.map { [$0] } ?? [])
    }
}

/// Event-driven target-app presence monitor shared by all game modules.
///
/// It uses NSWorkspace launch/activation/termination notifications and a narrow
/// kernel-path probe when taking a snapshot. It never polls on a timer, so keeping
/// the trainer open does not add background process-scan traffic. Activation is a
/// useful second attach opportunity after launch because the target game is already
/// foreground and cannot be paused merely to focus the trainer. The initial snapshot
/// covers the case where the target game was already running before the trainer launched.
@MainActor
final class TrainerTargetProcessMonitor: ObservableObject {
    @Published private(set) var targetObservation = TrainerTargetObservation(
        isRunning: false,
        launchGeneration: 0
    )
    @Published private(set) var activationGeneration: UInt = 0

    var isRunning: Bool { targetObservation.isRunning }
    var launchGeneration: UInt { targetObservation.launchGeneration }

    private let processName: String
    private let bundleIdentifier: String
    private let executablePathSuffix: String
    private let workspace: NSWorkspace
    private let snapshot: (() -> TrainerTargetObservation)?
    private var observers: [NSObjectProtocol] = []
    private var displayRefresh: Task<Void, Never>?

    init(processName: String, bundleIdentifier: String, executablePathSuffix: String = "", workspace: NSWorkspace = .shared) {
        self.processName = processName
        self.bundleIdentifier = bundleIdentifier
        self.executablePathSuffix = executablePathSuffix
        self.workspace = workspace
        snapshot = nil
        let currentPIDs = currentTargetProcessIdentifiers()
        targetObservation = TrainerTargetObservation(
            isRunning: !currentPIDs.isEmpty,
            launchGeneration: 0,
            processIdentifier: currentPIDs.first,
            runningProcessIdentifiers: Set(currentPIDs)
        )

        let center = workspace.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: workspace,
            queue: .main
        ) { [weak self] note in
            // NotificationCenter delivers this observer on the requested main queue.
            MainActor.assumeIsolated {
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      self.matches(app) else { return }
                var running = Set(self.currentTargetProcessIdentifiers())
                running.insert(app.processIdentifier)
                self.targetObservation = TrainerTargetObservation(
                    isRunning: true,
                    launchGeneration: self.launchGeneration &+ 1,
                    processIdentifier: app.processIdentifier,
                    runningProcessIdentifiers: running
                )
            }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: workspace,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      self.matches(app) else { return }
                // Activation proves the game is running for Save safety, but it
                // does not grant a launch-time automatic debugger attachment.
                self.publishPresence(app)
                self.activationGeneration &+= 1
            }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: workspace,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      self.matches(app) else { return }
                var currentPIDs = self.currentTargetProcessIdentifiers()
                currentPIDs.removeAll { $0 == app.processIdentifier }
                self.publishPresence(
                    processIdentifier: currentPIDs.first,
                    runningProcessIdentifiers: Set(currentPIDs)
                )
            }
        })
    }

    init(snapshot: @escaping () -> TrainerTargetObservation) {
        processName = ""
        bundleIdentifier = ""
        executablePathSuffix = ""
        workspace = .shared
        self.snapshot = snapshot
        targetObservation = snapshot()
    }

    isolated deinit {
        displayRefresh?.cancel()
        let center = workspace.notificationCenter
        observers.forEach(center.removeObserver)
    }

    func refresh() {
        if let snapshot {
            let observed = snapshot()
            if observed != targetObservation { targetObservation = observed }
        } else {
            publishCurrentPresence()
        }
    }

    /// Repeated page appearances can share this lookup. Launch, save and
    /// activation decisions still take a fresh synchronous snapshot.
    @discardableResult
    func refreshForDisplay() -> Task<Void, Never>? {
        guard snapshot == nil, needsProcessLookup else { refresh(); return nil }
        if let displayRefresh, !displayRefresh.isCancelled { return displayRefresh }
        let task = Task { [weak self, processName] in
            guard !Task.isCancelled else { return }
            let candidates = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Self.processIdentifiers(named: processName))
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.displayRefresh = nil
            self.publishCurrentPresence(candidates: candidates)
        }
        displayRefresh = task
        return task
    }

    private func publishPresence(_ application: NSRunningApplication?) {
        guard let application else {
            publishCurrentPresence()
            return
        }
        var running = Set(currentTargetProcessIdentifiers())
        running.insert(application.processIdentifier)
        publishPresence(processIdentifier: application.processIdentifier, runningProcessIdentifiers: running)
    }

    private func publishCurrentPresence(candidates: [pid_t]? = nil) {
        let currentPIDs = currentTargetProcessIdentifiers(candidates: candidates)
        publishPresence(processIdentifier: currentPIDs.first, runningProcessIdentifiers: Set(currentPIDs))
    }

    private func publishPresence(processIdentifier: pid_t?, runningProcessIdentifiers: Set<pid_t>) {
        let next = TrainerTargetObservation(
            isRunning: processIdentifier != nil,
            launchGeneration: launchGeneration,
            processIdentifier: processIdentifier,
            runningProcessIdentifiers: runningProcessIdentifiers
        )
        guard next != targetObservation else { return }
        targetObservation = next
    }

    private func currentTargetProcessIdentifiers(candidates: [pid_t]? = nil) -> [pid_t] {
        // Every explicit refresh and workspace event supersedes an earlier
        // appearance lookup, even if it publishes the same observation.
        displayRefresh?.cancel()
        displayRefresh = nil
        var seen = Set<pid_t>()
        var identifiers: [pid_t] = []
        for application in currentRunningApplications() where seen.insert(application.processIdentifier).inserted {
            identifiers.append(application.processIdentifier)
        }
        guard needsProcessLookup else { return identifiers }
        for pid in candidates ?? Self.processIdentifiers(named: processName) where !seen.contains(pid) {
            guard let path = TrainerTargetExecutable.path(for: pid), matchesExecutablePath(path) else { continue }
            seen.insert(pid)
            identifiers.append(pid)
        }
        return identifiers
    }

    /// Some targets may start without an NSRunningApplication record. Restrict
    /// candidates by process name, then verify their kernel executable path against
    /// the declared suffix; a same-named unrelated process must never match.
    private var needsProcessLookup: Bool {
        !processName.isEmpty && !executablePathSuffix.isEmpty
            && URL(fileURLWithPath: executablePathSuffix).lastPathComponent == processName
    }

    nonisolated private static func processIdentifiers(named processName: String) -> [pid_t] {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        probe.arguments = ["-x", processName]
        let output = Pipe()
        probe.standardOutput = output
        probe.standardError = FileHandle.nullDevice
        // Explicit presence checks must return one uninterrupted snapshot.
        // Process.waitUntilExit() spins the caller's run loop, allowing a
        // later workspace event to publish before this older result.
        let didExit = DispatchSemaphore(value: 0)
        probe.terminationHandler = { _ in didExit.signal() }

        do {
            try probe.run()
        } catch {
            return []
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        didExit.wait()
        guard probe.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else {
            return []
        }

        return text.split(whereSeparator: { $0.isNewline }).compactMap { pid_t($0) }
    }

    private func matchesExecutablePath(_ path: String) -> Bool {
        TrainerTargetExecutable(path).matches(suffix: executablePathSuffix, bundleID: bundleIdentifier)
    }

    private func currentRunningApplications() -> [NSRunningApplication] {
        var applications: [NSRunningApplication] = []
        if !bundleIdentifier.isEmpty {
            applications.append(contentsOf: NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleIdentifier)
                .filter(matches))
        }
        applications.append(contentsOf: workspace.runningApplications.filter(matches))
        return applications
    }

    private func matches(_ app: NSRunningApplication) -> Bool {
        // Reject unrelated workspace entries before resolving symlinks or
        // reading bundle files. A matching identity still needs its suffix.
        if !bundleIdentifier.isEmpty,
           let actual = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !actual.isEmpty {
            guard actual == bundleIdentifier else { return false }
        } else {
            guard bundleIdentifier.isEmpty || !executablePathSuffix.isEmpty,
                  !processName.isEmpty,
                  app.executableURL?.lastPathComponent == processName || app.localizedName == processName else { return false }
        }
        guard !executablePathSuffix.isEmpty else { return true }
        guard let path = app.executableURL?.standardizedFileURL.path else { return false }
        return matchesExecutablePath(path)
    }
}
