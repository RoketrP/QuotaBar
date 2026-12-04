import Foundation

public struct CodexTokenTotals: Decodable, Equatable, Sendable {
    public let input: Int64
    public let output: Int64
    public let total: Int64

    static let zero = Self(input: 0, output: 0, total: 0)

    private enum CodingKeys: String, CodingKey {
        case input = "input_tokens"
        case output = "output_tokens"
        case total = "total_tokens"
    }

    init(input: Int64, output: Int64, total: Int64) {
        self.input = input
        self.output = output
        self.total = total
    }

    var isValid: Bool { input >= 0 && output >= 0 && total >= 0 }

    static func +(lhs: Self, rhs: Self) -> Self {
        Self(input: sum(lhs.input, rhs.input), output: sum(lhs.output, rhs.output), total: sum(lhs.total, rhs.total))
    }

    func increase(from previous: Self) -> Self {
        Self(input: max(0, input - previous.input), output: max(0, output - previous.output),
             total: max(0, total - previous.total))
    }

    private static func sum(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}

public struct CodexTokenSnapshot: Equatable, Sendable {
    public static let rateWindow: TimeInterval = 30
    public let totals: CodexTokenTotals
    public let outputTokensPerSecond: Double
    public let hasUsage: Bool
    public let hasUnreadableLogs: Bool
}

/// Reads local JSONL logs incrementally. The index only retains token counts and recent event times.
public actor CodexTokenLogIndex {
    private let root: URL
    private let fileManager = FileManager.default
    private let decoder = JSONDecoder()
    private let timestamp = ISO8601DateFormatter()
    private let wholeSecondsTimestamp = ISO8601DateFormatter()
    private var logs: [String: Log] = [:]

    public init(root: URL) {
        self.root = root
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public func refresh(now: Date? = nil) throws -> CodexTokenSnapshot {
        let candidates = try discoverLogs()
        let cutoff = (now ?? Date()).addingTimeInterval(-CodexTokenSnapshot.rateWindow)
        var totals = CodexTokenTotals.zero
        var recentOutput: Double = 0
        var hasUsage = false
        var hasUnreadableLogs = candidates.hasErrors
        logs = logs.filter { candidates.files[$0.key] != nil }

        for (id, file) in candidates.files {
            try Task.checkCancellation()
            var log = logs.removeValue(forKey: id) ?? Log()
            do {
                if log.identity != file.identity || file.size < log.offset
                    || (file.size == log.offset && log.modified != file.modified) {
                    log = Log()
                }
                if file.size > log.offset {
                    if file.isCompressed {
                        log = try readCompressed(file, cutoff: cutoff)
                    } else {
                        log.identity = file.identity
                        log.modified = file.modified
                        try read(file, into: &log, cutoff: cutoff)
                    }
                }
            } catch is CancellationError {
                logs[id] = log
                throw CancellationError()
            } catch {
                hasUnreadableLogs = true
            }
            log.prune(before: cutoff)
            logs[id] = log
        }

        let end = now ?? Date()
        let start = end.addingTimeInterval(-CodexTokenSnapshot.rateWindow)
        for log in logs.values {
            totals = totals + log.finished.totals + log.current.totals
            hasUsage = hasUsage || log.finished.hasUsage || log.current.hasUsage
            recentOutput += log.finished.output(from: start, through: end) + log.current.output(from: start, through: end)
        }
        return CodexTokenSnapshot(totals: totals, outputTokensPerSecond: recentOutput / CodexTokenSnapshot.rateWindow,
                                  hasUsage: hasUsage, hasUnreadableLogs: hasUnreadableLogs)
    }

    public enum SourceError: Error {
        case noSessionDirectories
    }

    private struct File {
        let url: URL
        let size: UInt64
        let modified: Date?
        let identity: NSObject?
        var isCompressed: Bool { url.pathExtension == "zst" }
    }

    private func discoverLogs() throws -> (files: [String: File], hasErrors: Bool) {
        var files: [String: File] = [:]
        var foundDirectory = false
        var hasErrors = false
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
                                         .fileResourceIdentifierKey]
        for folder in ["sessions", "archived_sessions"] {
            let directory = root.appendingPathComponent(folder, isDirectory: true)
            do {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                foundDirectory = true
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                hasErrors = true
                continue
            }
            guard let entries = fileManager.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                                       options: [.skipsHiddenFiles], errorHandler: { _, _ in
                hasErrors = true
                return true
            }) else {
                hasErrors = true
                continue
            }
            for case let url as URL in entries {
                try Task.checkCancellation()
                let plainURL = url.pathExtension == "zst" ? url.deletingPathExtension() : url
                let filename = plainURL.lastPathComponent
                guard filename.hasPrefix("rollout-"), plainURL.pathExtension == "jsonl" else { continue }
                guard let attrs = try? url.resourceValues(forKeys: keys) else {
                    hasErrors = true
                    continue
                }
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let size = attrs.fileSize else { continue }
                let id = UUID(uuidString: String(plainURL.deletingPathExtension().lastPathComponent.suffix(36)))?
                    .uuidString ?? filename
                let file = File(url: url, size: UInt64(size), modified: attrs.contentModificationDate,
                                identity: attrs.fileResourceIdentifier as? NSObject)
                if let existing = files[id] {
                    if file.isCompressed, !existing.isCompressed { continue }
                    if file.isCompressed == existing.isCompressed,
                       (existing.modified ?? .distantPast) >= (file.modified ?? .distantPast) { continue }
                }
                files[id] = file
            }
        }
        guard foundDirectory else { throw SourceError.noSessionDirectories }
        return (files, hasErrors)
    }

    private static let recordMarkers = ["session_meta", "task_started", "token_count", "token_usage_record"].map {
        Data("\"\($0)\"".utf8)
    }

    private func read(_ file: File, into log: inout Log, cutoff: Date) throws {
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: log.offset)
        while log.offset < file.size {
            try Task.checkCancellation()
            let length = Int(min(256 * 1024, file.size - log.offset))
            guard let bytes = try handle.read(upToCount: length), !bytes.isEmpty else { break }
            consume(bytes, into: &log, cutoff: cutoff)
            log.offset += UInt64(bytes.count)
        }
    }

    private func readCompressed(_ file: File, cutoff: Date) throws -> Log {
        let paths = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
        guard let path = paths.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            throw CocoaError(.executableNotLoadable)
        }
        // Feed the authorized file through stdin without granting the decoder access to its path.
        let input = try FileHandle(forReadingFrom: file.url)
        defer { try? input.close() }
        let pipe = Pipe()
        let decoder = Process()
        decoder.executableURL = URL(fileURLWithPath: path)
        decoder.arguments = ["-d", "-q", "-c"]
        decoder.standardInput = input
        decoder.standardOutput = pipe
        decoder.standardError = FileHandle.nullDevice
        try decoder.run()
        let output = pipe.fileHandleForReading
        defer {
            if decoder.isRunning { decoder.terminate() }
            try? output.close()
        }
        var log = Log(identity: file.identity, modified: file.modified, offset: file.size)
        while let bytes = try output.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            consume(bytes, into: &log, cutoff: cutoff)
        }
        decoder.waitUntilExit()
        guard decoder.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        // A compressed file is a complete snapshot and won't have another append.
        if !log.skippingLine, !log.partial.isEmpty { process(log.partial, into: &log, cutoff: cutoff) }
        log.partial.removeAll()
        return log
    }

    private func consume(_ bytes: Data, into log: inout Log, cutoff: Date) {
        // Bound unfinished lines so large tool outputs cannot accumulate in memory.
        let lineLimit = 4 * 1024 * 1024
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.endIndex
            if !log.skippingLine {
                let segment = bytes[start..<end]
                if log.partial.count + segment.count > lineLimit {
                    log.partial.removeAll()
                    log.skippingLine = true
                } else if end == bytes.endIndex {
                    log.partial.append(segment)
                } else if log.partial.isEmpty {
                    process(segment, into: &log, cutoff: cutoff)
                } else {
                    log.partial.append(segment)
                    process(log.partial, into: &log, cutoff: cutoff)
                    log.partial.removeAll(keepingCapacity: true)
                }
            }
            if end == bytes.endIndex { break }
            log.skippingLine = false
            start = bytes.index(after: end)
        }
    }

    private func process(_ line: Data, into log: inout Log, cutoff: Date) {
        guard Self.recordMarkers.contains(where: { line.range(of: $0) != nil }),
              let row = try? decoder.decode(Row.self, from: line) else { return }
        let payload = row.payload
        if row.type == "session_meta" {
            log.sessionID = payload.id
            if payload.forkedFromID != nil, let start = payload.timestamp {
                log.forkStart = parseDate(start)
            }
            return
        }

        let date = parseDate(row.timestamp)
        let inherited = log.forkStart.map { (date ?? .distantPast) < $0 } ?? false
        switch (row.type, payload.type) {
        case ("event_msg", "task_started"):
            guard !inherited else { return }
            log.finished.merge(log.current, cutoff: cutoff)
            log.legacy = Usage()
            log.modern = Usage()
        case ("token_usage_record", _):
            guard !inherited, let usage = payload.usage, usage.isValid,
                  payload.threadID == nil || log.sessionID == nil || payload.threadID == log.sessionID else { return }
            if let id = payload.responseID, !log.responses.insert(id).inserted { return }
            log.modern.add(usage, at: date, cutoff: cutoff)
        case ("event_msg", "token_count"):
            guard let info = payload.info, let total = info.total, total.isValid,
                  total != log.previousLegacy else { return }
            let previous = log.previousLegacy
            log.previousLegacy = total
            guard !inherited else { return }
            let delta: CodexTokenTotals
            if let previous, total.total >= previous.total {
                delta = total.increase(from: previous)
            } else if let last = info.last, last.isValid, last.total <= total.total,
                      previous != nil || log.forkStart != nil {
                delta = last
            } else {
                delta = total
            }
            log.legacy.add(delta, at: date, cutoff: cutoff)
        default:
            break
        }
    }

    private func parseDate(_ value: String) -> Date? {
        timestamp.date(from: value) ?? wholeSecondsTimestamp.date(from: value)
    }

    private struct Log {
        var identity: NSObject?
        var modified: Date?
        var offset: UInt64 = 0
        var partial = Data()
        var skippingLine = false
        var sessionID: String?
        var forkStart: Date?
        var previousLegacy: CodexTokenTotals?
        var responses: Set<String> = []
        var finished = Usage()
        var legacy = Usage()
        var modern = Usage()

        // Modern logs can also mirror the same requests as legacy cumulative events.
        var current: Usage { modern.hasUsage ? modern : legacy }

        mutating func prune(before cutoff: Date) {
            finished.prune(before: cutoff)
            legacy.prune(before: cutoff)
            modern.prune(before: cutoff)
        }
    }

    private struct Usage {
        var totals = CodexTokenTotals.zero
        var hasUsage = false
        var recent: [(date: Date, tokens: Int64)] = []

        mutating func add(_ counts: CodexTokenTotals, at date: Date?, cutoff: Date) {
            hasUsage = true
            totals = totals + counts
            if let date, date >= cutoff, counts.output > 0 { recent.append((date, counts.output)) }
        }

        mutating func merge(_ usage: Self, cutoff: Date) {
            hasUsage = hasUsage || usage.hasUsage
            totals = totals + usage.totals
            recent.append(contentsOf: usage.recent.filter { $0.date >= cutoff })
        }

        mutating func prune(before cutoff: Date) {
            recent.removeAll { $0.date < cutoff }
        }

        func output(from start: Date, through end: Date) -> Double {
            recent.reduce(0) { sum, event in
                event.date >= start && event.date <= end ? sum + Double(event.tokens) : sum
            }
        }
    }

    private struct Row: Decodable {
        let timestamp: String
        let type: String
        let payload: Payload
    }

    private struct Payload: Decodable {
        let type: String?
        let id: String?
        let timestamp: String?
        let forkedFromID: String?
        let threadID: String?
        let responseID: String?
        let usage: CodexTokenTotals?
        let info: LegacyInfo?

        private enum CodingKeys: String, CodingKey {
            case type, id, timestamp, usage, info
            case forkedFromID = "forked_from_id"
            case threadID = "thread_id"
            case responseID = "response_id"
        }
    }

    private struct LegacyInfo: Decodable {
        let total: CodexTokenTotals?
        let last: CodexTokenTotals?

        private enum CodingKeys: String, CodingKey {
            case total = "total_token_usage"
            case last = "last_token_usage"
        }
    }
}
