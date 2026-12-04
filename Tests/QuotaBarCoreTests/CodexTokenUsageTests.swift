import Foundation
import Testing
@testable import QuotaBarCore

struct CodexTokenUsageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readsMixedVersionsAndExpiresOnlyTheSpeed() async throws {
        try await withLogs { root, active, archived in
            let log = active.appendingPathComponent("rollout-active.jsonl")
            try write([
                legacy(10, 5, secondsAgo: 60),
                legacy(10, 5, secondsAgo: 10),
                event("task_started", secondsAgo: 8),
                modern(20, 30, id: "response-1", secondsAgo: 6),
                legacy(30, 35, secondsAgo: 5),
                modern(20, 30, id: "response-1", secondsAgo: 4)
            ], to: log)
            let archive = archived.appendingPathComponent("rollout-archive.jsonl")
            try write([legacy(40, 2, secondsAgo: 60)], to: archive)

            let index = CodexTokenLogIndex(root: root)
            let reading = try await index.refresh(now: now)
            #expect(reading.totals == .init(input: 70, output: 37, total: 107))
            #expect(reading.outputTokensPerSecond == 1)
            #expect(!reading.hasUnreadableLogs)

            let expired = try await index.refresh(now: now.addingTimeInterval(31))
            #expect(expired.totals == reading.totals)
            #expect(expired.outputTokensPerSecond == 0)
        }
    }

    @Test func resumesARepeatedOrResetLegacyCounterAndIgnoresInheritedForkUsage() async throws {
        try await withLogs { root, active, _ in
            let fork = active.appendingPathComponent("rollout-fork.jsonl")
            let meta = row("session_meta", payload: [
                "id": "child", "forked_from_id": "parent", "timestamp": timestamp(secondsAgo: 10)
            ], secondsAgo: 10)
            try write([
                meta,
                legacy(1000, 100, secondsAgo: 15),
                modern(1000, 100, id: "copied", secondsAgo: 15, thread: "parent"),
                event("task_started", secondsAgo: 8),
                legacy(1010, 110, secondsAgo: 7),
                legacy(1010, 110, secondsAgo: 6),
                legacy(5, 3, secondsAgo: 2)
            ], to: fork)
            let snapshot = try await CodexTokenLogIndex(root: root).refresh(now: now)
            #expect(snapshot.totals == .init(input: 15, output: 13, total: 28))
            #expect(snapshot.outputTokensPerSecond == 13.0 / 30)
        }
    }

    @Test func handlesPartialWritesAndDuplicateArchivedFiles() async throws {
        try await withLogs { root, active, archived in
            let fileName = "rollout-2026-01-01T00-00-00-83F206C5-3C99-46DF-BB5F-74305A9C5AAC.jsonl"
            let log = active.appendingPathComponent(fileName)
            let archive = archived.appendingPathComponent(fileName)
            let response = modern(4, 60, id: "response", secondsAgo: 1)
            let midpoint = response.count / 2
            try response.prefix(midpoint).write(to: log)

            let index = CodexTokenLogIndex(root: root)
            let partial = try await index.refresh(now: now)
            #expect(!partial.hasUsage)
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            try handle.write(contentsOf: response.dropFirst(midpoint))
            try handle.close()
            try FileManager.default.copyItem(at: log, to: archive)
            let copied = try await index.refresh(now: now)
            #expect(copied.totals.total == 64)
            #expect(copied.outputTokensPerSecond == 2)
            try FileManager.default.removeItem(at: log)
            let moved = try await index.refresh(now: now)
            #expect(moved == copied)
        }
    }

    @Test func retainsUsageWhenCodexCompressesALog() async throws {
        let paths = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        try await withLogs { root, active, archived in
            let log = active.appendingPathComponent("rollout-compressed.jsonl")
            let archive = archived.appendingPathComponent("rollout-compressed.jsonl.zst")
            try write([modern(400, 15, id: "response", secondsAgo: 1)], to: log)
            let index = CodexTokenLogIndex(root: root)
            let before = try await index.refresh(now: now)
            #expect(before.totals.total == 415)

            let compressor = Process()
            compressor.executableURL = URL(fileURLWithPath: path)
            compressor.arguments = ["-q", log.path, "-o", archive.path]
            try compressor.run()
            compressor.waitUntilExit()
            try #require(compressor.terminationStatus == 0)
            let both = try await index.refresh(now: now)
            #expect(both == before)
            try FileManager.default.removeItem(at: log)
            let compressed = try await index.refresh(now: now)
            #expect(compressed == before)
        }
    }

    private func withLogs(_ work: (URL, URL, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let active = root.appendingPathComponent("sessions/2026/01/01")
        let archived = root.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: active, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try await work(root, active, archived)
    }

    private func write(_ lines: [Data], to url: URL) throws {
        try lines.reduce(into: Data()) { $0.append($1) }.write(to: url)
    }

    private func legacy(_ input: Int, _ output: Int, secondsAgo: TimeInterval) -> Data {
        let usage = counts(input, output)
        return row("event_msg", payload: [
            "type": "token_count", "info": ["total_token_usage": usage, "last_token_usage": usage]
        ], secondsAgo: secondsAgo)
    }

    private func modern(_ input: Int, _ output: Int, id: String, secondsAgo: TimeInterval, thread: String = "test") -> Data {
        row("token_usage_record", payload: [
            "thread_id": thread, "response_id": id, "usage": counts(input, output)
        ], secondsAgo: secondsAgo)
    }

    private func event(_ type: String, secondsAgo: TimeInterval) -> Data {
        row("event_msg", payload: ["type": type], secondsAgo: secondsAgo)
    }

    private func timestamp(secondsAgo: TimeInterval) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(-secondsAgo))
    }

    private func counts(_ input: Int, _ output: Int) -> [String: Int] {
        ["input_tokens": input, "output_tokens": output, "total_tokens": input + output]
    }

    private func row(_ type: String, payload: [String: Any], secondsAgo: TimeInterval) -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: [
                "type": type, "payload": payload, "timestamp": timestamp(secondsAgo: secondsAgo)
            ]) + Data([0x0A])
        } catch {
            preconditionFailure("Invalid fixture: \(error)")
        }
    }
}
