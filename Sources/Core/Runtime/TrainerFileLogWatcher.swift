import Darwin
import Foundation

/// Shared event-driven `O_EVTONLY` directory/file log tailer for observing
/// target lifecycle events without process polling.
package final class TrainerFileLogWatcher<Event: Sendable> {
    private struct Cursor {
        let identity: UInt64?
        let size: UInt64
    }

    private let queue: DispatchQueue
    private let directoryURL: URL
    private let logURL: URL
    private let catchUpOnTargetStart: Bool
    private let deliver: (@escaping () -> Void) -> Void
    private let parseLine: (String) -> Event?
    private let resetParser: () -> Void
    private let onEvent: (Event) -> Void

    private var deliveryEpoch = UUID()
    private var sourceEpoch = UUID()
    private var directorySourceID = UUID()
    private var fileSourceID = UUID()

    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var waitingForTarget = false
    private var idleCursor: Cursor?
    private var fileIdentity: UInt64?
    private var offset: UInt64 = 0
    private var lineBuffer = Data()

    package init(
        queueLabel: String,
        directoryURL: URL,
        logFileName: String,
        catchUpOnTargetStart: Bool = false,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        resetParser: @escaping () -> Void = {},
        parseLine: @escaping (String) -> Event?,
        onEvent: @escaping (Event) -> Void
    ) {
        self.queue = DispatchQueue(label: queueLabel, qos: .utility)
        self.directoryURL = directoryURL
        self.logURL = directoryURL.appendingPathComponent(logFileName)
        self.catchUpOnTargetStart = catchUpOnTargetStart
        self.deliver = deliver
        self.resetParser = resetParser
        self.parseLine = parseLine
        self.onEvent = onEvent
    }

    deinit {
        let existingFile = fileSource
        let existingDir = directorySource
        fileSource = nil
        directorySource = nil
        queue.async {
            existingFile?.cancel()
            existingDir?.cancel()
        }
    }

    package var canObserveLifecycle: Bool {
        FileManager.default.fileExists(atPath: directoryURL.path)
    }

    package func start() {
        let epoch = deliveryEpoch
        queue.async { [weak self] in
            guard let self else { return }
            self.sourceEpoch = epoch
            self.startLocked()
        }
    }

    package func stop() {
        deliveryEpoch = UUID()
        queue.async { [weak self] in self?.stopLocked() }
    }

    /// Host process replacement retires queued delivery before a new cursor is installed.
    package func targetLifetimeChanged(running: Bool) {
        deliveryEpoch = UUID()
        let epoch = deliveryEpoch
        queue.sync {
            stopLocked()
            sourceEpoch = epoch
            if running {
                let catchUp = catchUpOnTargetStart && waitingForTarget
                waitingForTarget = false
                startLocked(catchUp: catchUp)
                idleCursor = nil
            } else if catchUpOnTargetStart {
                waitingForTarget = true
                idleCursor = metadata()
            }
        }
    }

    private func startLocked(catchUp: Bool = false) {
        guard !waitingForTarget, directorySource == nil,
              FileManager.default.fileExists(atPath: directoryURL.path) else { return }

        if catchUp, let current = metadata() {
            // Read bytes written after the last observed exit or absence.
            // A replaced or truncated log starts at byte zero.
            fileIdentity = current.identity
            if let idleCursor, current.identity == idleCursor.identity, current.size >= idleCursor.size {
                offset = idleCursor.size
            }
        } else {
            primeCursorToEnd()
        }
        installDirectorySourceLocked()
        installFileSourceLocked(readExisting: catchUp)
    }

    private func installDirectorySourceLocked() {
        guard directorySource == nil else { return }
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let next = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: queue
        )
        directorySourceID = UUID()
        let identifier = directorySourceID
        let epoch = sourceEpoch
        next.setEventHandler { [weak self, weak next] in
            guard let self, let next, self.directorySourceID == identifier, self.sourceEpoch == epoch else { return }
            let data = next.data
            if data.contains(.rename) || data.contains(.delete) {
                self.stopLocked()
                self.startLocked()
                return
            }

            guard let metadata = self.metadata() else { return }
            if self.fileSource == nil || self.fileIdentity != metadata.identity {
                self.fileSourceID = UUID()
                self.fileSource?.cancel()
                self.fileSource = nil
                self.fileIdentity = metadata.identity
                self.offset = 0
                self.lineBuffer.removeAll(keepingCapacity: false)
                self.resetParser()
                self.installFileSourceLocked(readExisting: true)
            }
        }
        next.setCancelHandler { close(fd) }
        directorySource = next
        next.resume()
    }

    private func installFileSourceLocked(readExisting: Bool) {
        guard fileSource == nil, let metadata = metadata() else { return }

        if fileIdentity != metadata.identity {
            fileIdentity = metadata.identity
            offset = readExisting ? 0 : metadata.size
            lineBuffer.removeAll(keepingCapacity: false)
        }

        let fd = open(logURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let next = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke],
            queue: queue
        )
        fileSourceID = UUID()
        let identifier = fileSourceID
        let epoch = sourceEpoch
        next.setEventHandler { [weak self, weak next] in
            guard let self, let next, self.fileSourceID == identifier, self.sourceEpoch == epoch else { return }
            let data = next.data
            if data.contains(.rename) || data.contains(.delete) || data.contains(.revoke) {
                self.fileSourceID = UUID()
                self.fileSource?.cancel()
                self.fileSource = nil
                self.fileIdentity = nil
                self.offset = 0
                self.lineBuffer.removeAll(keepingCapacity: false)
                self.resetParser()

                if self.metadata() != nil {
                    self.installFileSourceLocked(readExisting: true)
                }
                return
            }
            self.readNewContentLocked()
        }
        next.setCancelHandler { close(fd) }
        fileSource = next
        next.resume()

        if readExisting {
            readNewContentLocked()
        }
    }

    private func stopLocked() {
        fileSourceID = UUID()
        directorySourceID = UUID()
        fileSource?.cancel()
        fileSource = nil
        directorySource?.cancel()
        directorySource = nil
        fileIdentity = nil
        offset = 0
        lineBuffer.removeAll(keepingCapacity: false)
        resetParser()
    }

    private func metadata() -> Cursor? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return nil }
        let identity = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return Cursor(identity: identity, size: size)
    }

    private func primeCursorToEnd() {
        lineBuffer.removeAll(keepingCapacity: false)
        guard let metadata = metadata() else {
            fileIdentity = nil
            offset = 0
            return
        }
        fileIdentity = metadata.identity
        offset = metadata.size
    }

    private func readNewContentLocked() {
        guard let metadata = metadata() else { return }
        if fileIdentity != metadata.identity || metadata.size < offset {
            fileIdentity = metadata.identity
            offset = 0
            lineBuffer.removeAll(keepingCapacity: false)
            resetParser()
        }
        guard metadata.size > offset,
              let handle = try? FileHandle(forReadingFrom: logURL) else { return }

        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
            let count = Int(min(metadata.size - offset, UInt64(Int.max)))
            guard count > 0, let data = try handle.read(upToCount: count), !data.isEmpty else { return }
            offset += UInt64(data.count)
            consumeLines(data)
        } catch {
            return
        }
    }

    private func consumeLines(_ data: Data) {
        lineBuffer.append(data)
        var events: [Event] = []
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let line = String(decoding: lineBuffer[..<newline], as: UTF8.self)
            lineBuffer.removeSubrange(...newline)
            if let event = parseLine(line) {
                events.append(event)
            }
        }
        guard !events.isEmpty else { return }
        let epoch = sourceEpoch
        deliver { [weak self] in
            guard let self, self.deliveryEpoch == epoch else { return }
            for event in events {
                guard self.deliveryEpoch == epoch else { return }
                self.onEvent(event)
            }
        }
    }
}
