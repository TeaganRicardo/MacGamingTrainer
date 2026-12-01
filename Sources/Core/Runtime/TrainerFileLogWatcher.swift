import CryptoKit
import Darwin
import Foundation

/// Shared event-driven `O_EVTONLY` directory/file log tailer for observing
/// target lifecycle events without process polling.
package final class TrainerFileLogWatcher<Event: Sendable> {
    private struct FileMetadata {
        let identity: UInt64?
        let size: UInt64
    }

    private struct Fingerprint: Equatable {
        let prefix: Data
        let middle: Data
        let suffix: Data
    }

    private struct Cursor {
        let identity: UInt64?
        let size: UInt64
        let digest: Data
        let hasher: SHA256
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
    private var cursorFingerprint: Fingerprint?
    private var cursorHasher = SHA256()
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
            let wasObserving = directorySource != nil || fileSource != nil
            let previousIdentity = fileIdentity
            let previousOffset = offset
            let previousDigest = catchUpOnTargetStart ? digest(of: cursorHasher) : nil
            stopLocked()
            sourceEpoch = epoch
            if running {
                let changedWhileObserved: Bool
                if catchUpOnTargetStart, wasObserving {
                    if let current = metadata() {
                        changedWhileObserved = current.identity != previousIdentity
                            || current.size < previousOffset
                            || digest(at: previousOffset) != previousDigest
                    } else {
                        changedWhileObserved = true
                    }
                } else {
                    changedWhileObserved = false
                }
                let catchUp = catchUpOnTargetStart && (waitingForTarget || changedWhileObserved)
                waitingForTarget = false
                startLocked(catchUp: catchUp)
                idleCursor = nil
            } else if catchUpOnTargetStart {
                waitingForTarget = true
                idleCursor = cursorAtEnd()
            }
        }
    }

    private func startLocked(catchUp: Bool = false) {
        guard !waitingForTarget, directorySource == nil,
              FileManager.default.fileExists(atPath: directoryURL.path) else { return }

        if catchUp, let current = metadata() {
            // Resume only when the bytes already consumed before exit are still
            // present. Same-inode truncation followed by rapid regrowth can
            // leave a larger file and therefore needs a content continuity check.
            fileIdentity = current.identity
            if let idleCursor,
               current.identity == idleCursor.identity,
               current.size >= idleCursor.size,
               digest(at: idleCursor.size) == idleCursor.digest {
                offset = idleCursor.size
                cursorFingerprint = fingerprint(at: idleCursor.size)
                cursorHasher = idleCursor.hasher
            } else {
                offset = 0
                cursorFingerprint = fingerprint(at: 0)
                cursorHasher = SHA256()
                lineBuffer.removeAll(keepingCapacity: false)
                resetParser()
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
                self.cursorFingerprint = nil
                self.cursorHasher = SHA256()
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

        var shouldReadExisting = readExisting
        if fileIdentity != metadata.identity {
            fileIdentity = metadata.identity
            if readExisting {
                offset = 0
                cursorHasher = SHA256()
            } else if !catchUpOnTargetStart {
                offset = metadata.size
            } else if let hasher = hasher(at: metadata.size) {
                offset = metadata.size
                cursorHasher = hasher
            } else {
                offset = 0
                cursorHasher = SHA256()
                shouldReadExisting = true
            }
            cursorFingerprint = fingerprint(at: offset)
            lineBuffer.removeAll(keepingCapacity: false)
            resetParser()
        } else if cursorFingerprint == nil {
            cursorFingerprint = fingerprint(at: offset)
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
                self.cursorFingerprint = nil
                self.cursorHasher = SHA256()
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

        if shouldReadExisting {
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
        cursorFingerprint = nil
        cursorHasher = SHA256()
        lineBuffer.removeAll(keepingCapacity: false)
        resetParser()
    }

    private func metadata() -> FileMetadata? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return nil }
        let identity = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return FileMetadata(identity: identity, size: size)
    }

    /// Samples fixed-size windows for inexpensive checks while the game is
    /// actively appending. The stopped-process checkpoint uses a full SHA-256
    /// digest so an unsampled in-place rewrite cannot be mistaken for an append.
    private func fingerprint(at position: UInt64) -> Fingerprint? {
        guard let metadata = metadata(), metadata.size >= position,
              let handle = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? handle.close() }

        func sample(_ start: UInt64, _ length: UInt64) throws -> Data {
            guard length > 0 else { return Data() }
            try handle.seek(toOffset: start)
            let data = try handle.read(upToCount: Int(length)) ?? Data()
            guard data.count == Int(length) else { throw CocoaError(.fileReadUnknown) }
            return data
        }

        do {
            let prefixLength = min(position, 64)
            let middleStart = position > 32 ? position / 2 - 16 : 0
            let middleLength = min(32, position - middleStart)
            let suffixStart = position > 64 ? position - 64 : 0
            let suffixLength = position - suffixStart
            return Fingerprint(
                prefix: try sample(0, prefixLength),
                middle: try sample(middleStart, middleLength),
                suffix: try sample(suffixStart, suffixLength)
            )
        } catch {
            return nil
        }
    }

    private func hasher(at position: UInt64) -> SHA256? {
        guard let metadata = metadata(), metadata.size >= position,
              let handle = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var remaining = position
        do {
            while remaining > 0 {
                let count = Int(min(remaining, 1024 * 1024))
                guard let data = try handle.read(upToCount: count), !data.isEmpty else { return nil }
                hasher.update(data: data)
                remaining -= UInt64(data.count)
            }
            return hasher
        } catch {
            return nil
        }
    }

    private func digest(of hasher: SHA256) -> Data {
        let copy = hasher
        return Data(copy.finalize())
    }

    private func digest(at position: UInt64) -> Data? {
        guard let hasher = hasher(at: position) else { return nil }
        return digest(of: hasher)
    }

    private func cursorAtEnd() -> Cursor? {
        guard let metadata = metadata(), let hasher = hasher(at: metadata.size) else { return nil }
        return Cursor(
            identity: metadata.identity,
            size: metadata.size,
            digest: digest(of: hasher),
            hasher: hasher
        )
    }

    private func primeCursorToEnd() {
        lineBuffer.removeAll(keepingCapacity: false)
        if catchUpOnTargetStart {
            let cursor = cursorAtEnd()
            fileIdentity = cursor?.identity
            offset = cursor?.size ?? 0
            cursorHasher = cursor?.hasher ?? SHA256()
        } else {
            // This module skips existing log bytes on launch and never needs
            // to prove their continuity across an idle checkpoint.
            let current = metadata()
            fileIdentity = current?.identity
            offset = current?.size ?? 0
        }
        cursorFingerprint = fingerprint(at: offset)
    }

    private func readNewContentLocked() {
        guard let metadata = metadata() else { return }
        if fileIdentity != metadata.identity || metadata.size < offset {
            fileIdentity = metadata.identity
            offset = 0
            cursorFingerprint = fingerprint(at: 0)
            cursorHasher = SHA256()
            lineBuffer.removeAll(keepingCapacity: false)
            resetParser()
        } else {
            guard let currentFingerprint = fingerprint(at: offset) else { return }
            if currentFingerprint != cursorFingerprint {
                offset = 0
                cursorFingerprint = fingerprint(at: 0)
                cursorHasher = SHA256()
                lineBuffer.removeAll(keepingCapacity: false)
                resetParser()
            }
        }
        guard metadata.size > offset,
              let handle = try? FileHandle(forReadingFrom: logURL) else { return }

        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
            let count = Int(min(metadata.size - offset, UInt64(Int.max)))
            guard count > 0, let data = try handle.read(upToCount: count), !data.isEmpty else { return }
            if catchUpOnTargetStart { cursorHasher.update(data: data) }
            offset += UInt64(data.count)
            cursorFingerprint = fingerprint(at: offset)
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
