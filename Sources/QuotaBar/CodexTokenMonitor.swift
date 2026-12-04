import AppKit
import QuotaBarCore
import SwiftUI

@MainActor
final class CodexTokenMonitor: ObservableObject {
    static let shared = CodexTokenMonitor()

    enum State: Equatable {
        case unconfigured, loading, ready(CodexTokenSnapshot), unavailable
    }

    @Published private(set) var state: State = .unconfigured
    @Published private(set) var source: URL?
    @Published private(set) var selectionError: String?
    @Published private(set) var revision = UUID()

    private let defaults = UserDefaults.standard
    private let bookmarkKey = "codexTokenLogFolderBookmark"
    private var index: CodexTokenLogIndex?

    private init() {
        guard let bookmark = defaults.data(forKey: bookmarkKey) else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale, url.startAccessingSecurityScopedResource() {
                defer { url.stopAccessingSecurityScopedResource() }
                try saveBookmark(for: url)
            }
            use(url)
        } catch {
            state = .unavailable
        }
    }

    func selectFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 Codex 数据目录"
        panel.message = "请选择包含 sessions 或 archived_sessions 的目录，通常是 ~/.codex。"
        panel.prompt = "授权读取"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = source ?? suggestedFolder
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let hasLogsDirectory = ["sessions", "archived_sessions"].contains { name in
            let child = url.appendingPathComponent(name)
            let attrs = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return attrs?.isDirectory == true && attrs?.isSymbolicLink != true
        }
        guard hasLogsDirectory else {
            selectionError = "请选择包含 sessions 或 archived_sessions 的 Codex 数据目录。"
            return
        }
        do {
            try saveBookmark(for: url)
            selectionError = nil
            use(url)
        } catch {
            selectionError = "无法保存目录访问权限，请重新选择。"
        }
    }

    func removeFolder() {
        defaults.removeObject(forKey: bookmarkKey)
        source = nil
        index = nil
        state = .unconfigured
        selectionError = nil
        revision = UUID()
    }

    func monitor(revision expectedRevision: UUID) async {
        guard revision == expectedRevision, let source, let index else { return }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        while !Task.isCancelled, revision == expectedRevision {
            let next: State
            do {
                let snapshot = try await index.refresh()
                next = .ready(snapshot)
            } catch is CancellationError {
                return
            } catch {
                next = .unavailable
            }
            guard !Task.isCancelled, revision == expectedRevision else { return }
            if state != next { state = next }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func use(_ url: URL) {
        source = url
        index = CodexTokenLogIndex(root: url)
        state = .loading
        revision = UUID()
    }

    private func saveBookmark(for url: URL) throws {
        let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                            includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: bookmarkKey)
    }

    private var suggestedFolder: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let userHome = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
        return URL(fileURLWithPath: userHome, isDirectory: true).appendingPathComponent(".codex", isDirectory: true)
    }
}

struct CodexTokenCard: View {
    @ObservedObject private var monitor = CodexTokenMonitor.shared

    var body: some View {
        let revision = monitor.revision
        VStack(alignment: .leading, spacing: 8) {
            Label("Codex Token 统计", systemImage: "speedometer")
                .font(.subheadline.weight(.semibold))
            switch monitor.state {
            case .unconfigured:
                Text("授权读取本机 Codex Desktop 和 CLI 日志后即可查看。")
                    .font(.caption).foregroundStyle(.secondary)
                chooseFolder
            case .loading:
                ProgressView("正在读取本地日志…").controlSize(.small).font(.caption)
            case .unavailable:
                Text("无法读取 Codex 日志目录。").font(.caption).foregroundStyle(.orange)
                chooseFolder
            case .ready(let snapshot):
                if snapshot.hasUsage {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        GridRow {
                            Text("近 30 秒输出").foregroundStyle(.secondary)
                            Text("\(snapshot.outputTokensPerSecond, format: .number.precision(.fractionLength(1...2))) tok/s")
                                .foregroundStyle(.blue)
                        }
                        GridRow {
                            Text("本机累计").foregroundStyle(.secondary)
                            Text("\(snapshot.totals.total, format: .number) tokens")
                        }
                    }
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    Text("输入 \(snapshot.totals.input, format: .number) · 输出 \(snapshot.totals.output, format: .number)")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !snapshot.hasUnreadableLogs {
                    Text("本机日志里还没有 token 用量记录。").font(.caption).foregroundStyle(.secondary)
                }
                if snapshot.hasUnreadableLogs {
                    Text("部分日志无法读取。读取 .zst 压缩日志需要本机安装 zstd。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if let message = monitor.selectionError {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .help("速度为最近 30 秒内 Codex 日志记录的输出 token 数除以 30。用量随日志分批更新。")
        .task(id: revision) { await monitor.monitor(revision: revision) }
    }

    private var chooseFolder: some View {
        Button("选择 Codex 目录…") { monitor.selectFolder() }
            .controlSize(.small)
    }
}

struct CodexTokenSettings: View {
    @ObservedObject private var monitor = CodexTokenMonitor.shared

    var body: some View {
        Section("Codex Token 统计") {
            if let source = monitor.source {
                LabeledContent("日志目录", value: source.path)
            }
            HStack {
                Button("选择 Codex 目录…") { monitor.selectFolder() }
                if monitor.state != .unconfigured {
                    Button("移除授权") { monitor.removeFolder() }
                }
            }
            Text("从当前目录的会话和归档日志读取 token 用量。数据在本机处理。")
                .font(.caption).foregroundStyle(.secondary)
            if let message = monitor.selectionError {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
