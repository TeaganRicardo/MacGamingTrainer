#if canImport(Darwin)
import CryptoKit
import Darwin
import Foundation

/// Shared event-driven `O_EVTONLY` directory/file log tailer for observing
/// target lifecycle events without process polling.
package final class BackendLogTail<Event: Sendable> {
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

    private let deliveryEpochLock = NSLock()
    private var deliveryEpochValue = UUID()
    private var deliveryEpoch: UUID {
        get { deliveryEpochLock.lock(); defer { deliveryEpochLock.unlock() }; return deliveryEpochValue }
        set { deliveryEpochLock.lock(); defer { deliveryEpochLock.unlock() }; deliveryEpochValue = newValue }
    }
    private var sourceEpoch = UUID()
    private var directorySourceID = UUID()
    private var fileSourceID = UUID()

    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var waitingForTarget = false
    private var targetRunning: Bool?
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
        queue.sync {
            if targetRunning == true { return directorySource != nil || fileSource != nil }
            return FileManager.default.fileExists(atPath: directoryURL.path)
        }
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
    @discardableResult
    package func targetLifetimeChanged(running: Bool, seedCurrentPID: Int32? = nil,
                               seedFinalEvents: (() -> [Event])? = nil) -> [Event] {
        deliveryEpoch = UUID()
        let epoch = deliveryEpoch
        return queue.sync {
            targetRunning = running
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
                // A late subscription can land between a reset and its ready
                // line. Restore the live parser AND its byte cursor from the
                // very same proven process-lifetime snapshot. Do not replay
                // historical events through the asynchronous delivery path.
                if let pid = seedCurrentPID, let snapshot = Self.currentLifetimeSnapshot(url: logURL, pid: pid),
                   let current = metadata(), current.identity == snapshot.identity,
                   current.size >= UInt64(snapshot.data.count) {
                    var hash = SHA256(); hash.update(data: snapshot.data)
                    let position = UInt64(snapshot.data.count)
                    if digest(at: position) == digest(of: hash), let fingerprint = fingerprint(at: position) {
                        fileIdentity = current.identity
                        offset = position
                        cursorFingerprint = fingerprint
                        cursorHasher = hash
                        let historical = parseCompleteLines(snapshot.data)
                        installDirectorySourceLocked()
                        // The file may already contain a newer reset after our
                        // verified snapshot. Fold that synchronous catch-up
                        // into the same seed, never publish superseded readiness
                        // ahead of a reset we have already parsed.
                        installFileSourceLocked(readExisting: true, suppressExistingDelivery: true)
                        idleCursor = nil
                        guard fileIdentity == snapshot.identity, digest(at: position) == digest(of: hash) else { return [] }
                        return seedFinalEvents?() ?? historical
                    }
                }
                startLocked(catchUp: catchUp)
                idleCursor = nil
            } else if catchUpOnTargetStart {
                waitingForTarget = true
                idleCursor = cursorAtEnd()
            }
            return []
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

    private func installFileSourceLocked(readExisting: Bool, suppressExistingDelivery: Bool = false) {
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
            readNewContentLocked(deliverEvents: !suppressExistingDelivery)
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

    private func readNewContentLocked(deliverEvents: Bool = true) {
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
            if deliverEvents { consumeLines(data) }
            else { _ = parseCompleteLines(data) }
        } catch {
            return
        }
    }

    /// Inspect complete historical lines newest-first for a conservative
    /// startup scene. All log file IO remains in the reusable backend tailer.
    package static func newestCompleteLines(url: URL, visit: (String) -> Bool) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              var end = data.lastIndex(of: 10) else { return }
        let lower = max(data.startIndex, end - 2 * 1024 * 1024)
        while end > lower {
            let delimiter = data[lower..<end].lastIndex(of: 10)
            // The boundary may be inside an older line; do not parse it.
            guard delimiter != nil || lower == data.startIndex else { return }
            let start = delimiter.map { $0 + 1 } ?? lower
            guard visit(String(decoding: data[start..<end], as: UTF8.self)), start > lower else { return }
            end = start - 1
        }
    }

    /// A Worker may start after its target. The lines already in the log are
    /// readiness evidence only when this process wrote them. The games reuse
    /// one file and truncate it at launch, so its last write, not its creation,
    /// must follow the process start: until the truncation, the last write is
    /// the previous process's. The Host sends no PID for a process that replaced
    /// a running one, whose last writes could follow that start. Bound this
    /// recovery read; the live tailer retains its ordinary cursor afterwards.
    private struct LifetimeSnapshot {
        let identity: UInt64?
        let data: Data
    }

    private static func currentLifetimeSnapshot(url: URL, pid: Int32) -> LifetimeSnapshot? {
        guard pid > 0 else { return nil }
        func processStart() -> Date? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
        }
        func prefix(_ size: Int) -> Data? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var data = Data()
            do {
                while data.count < size {
                    guard let chunk = try handle.read(upToCount: size - data.count), !chunk.isEmpty else { return nil }
                    data.append(chunk)
                }
                return data
            } catch { return nil }
        }
        guard let start = processStart(), let before = try? FileManager.default.attributesOfItem(atPath: url.path),
              let written = before[.modificationDate] as? Date, written >= start,
              let size = (before[.size] as? NSNumber)?.uint64Value, size <= 2 * 1024 * 1024,
              let identity = (before[.systemFileNumber] as? NSNumber)?.uint64Value,
              let data = prefix(Int(size)),
              let after = try? FileManager.default.attributesOfItem(atPath: url.path),
              (after[.systemFileNumber] as? NSNumber)?.uint64Value == identity,
              (after[.size] as? NSNumber)?.uint64Value ?? 0 >= size,
              processStart() == start else { return nil }
        if (before[.size] as? NSNumber) != (after[.size] as? NSNumber)
            || (before[.modificationDate] as? Date) != (after[.modificationDate] as? Date) {
            guard prefix(Int(size)) == data,
                  let checked = try? FileManager.default.attributesOfItem(atPath: url.path),
                  (checked[.systemFileNumber] as? NSNumber)?.uint64Value == identity,
                  processStart() == start else { return nil }
        }
        return LifetimeSnapshot(identity: identity, data: data)
    }

    package static func currentLifetimeLines(url: URL, pid: Int32?) -> [String]? {
        guard let pid, let data = currentLifetimeSnapshot(url: url, pid: pid)?.data,
              let end = data.lastIndex(of: 10) else { return nil }
        return String(decoding: data[...end], as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private func parseCompleteLines(_ data: Data) -> [Event] {
        lineBuffer.append(data)
        var events: [Event] = []
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let line = String(decoding: lineBuffer[..<newline], as: UTF8.self)
            lineBuffer.removeSubrange(...newline)
            if let event = parseLine(line) {
                events.append(event)
            }
        }
        return events
    }

    private func consumeLines(_ data: Data) {
        let events = parseCompleteLines(data)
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
#endif
