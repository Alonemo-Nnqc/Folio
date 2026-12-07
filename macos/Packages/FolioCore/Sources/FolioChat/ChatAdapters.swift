import CryptoKit
import Foundation
import FolioTranslate

/// ACP adapters for agents that do not speak a session protocol themselves (CHAT-14). Downloaded only when the user asks
/// (设置 ▸ AI ▸ 对话), from the release the ACP registry lists, and checked against its SHA-256 before use.
public enum ChatAdapters {
    public struct Adapter: Sendable {
        public var agent: LocalAgent
        public var name: String
        public var version: String
        public var repository: String
        public var license: String
        /// Archive and its SHA-256 for this Mac's architecture.
        public var archive: URL
        public var sha256: String
        /// The executable inside the archive.
        public var command: String
    }

    /// ACP registry 1.0.0, amp-acp 0.13.0 (checked 2026-12-01).
    public static func adapter(for agent: LocalAgent) -> Adapter? {
        guard agent == .amp else { return nil }
        #if arch(arm64)
        let (file, sum) = ("amp-acp-darwin-aarch64.tar.gz", "ca3315e3e54ea85c7e5db09d19a1908cd2ea149c8e83a728cefb814c7a490edf")
        #else
        let (file, sum) = ("amp-acp-darwin-x86_64.tar.gz", "75aeeb10a346276151fb38812a8aafd95d108765e794da0e1ff30b0aebfc6752")
        #endif
        return Adapter(agent: .amp, name: "amp-acp", version: "0.13.0", repository: "https://github.com/tao12345666333/amp-acp",
                       license: "Apache-2.0",
                       archive: URL(string: "https://github.com/tao12345666333/amp-acp/releases/download/v0.13.0/\(file)")!,
                       sha256: sum, command: "amp-acp")
    }

    public static func folder(for adapter: Adapter, in base: URL) -> URL {
        base.appending(path: "\(adapter.name)-\(adapter.version)", directoryHint: .isDirectory)
    }

    /// The adapter's executable when it is installed.
    public static func installed(_ agent: LocalAgent, in base: URL) -> URL? {
        guard let adapter = adapter(for: agent) else { return nil }
        let url = folder(for: adapter, in: base).appending(path: adapter.command)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    public struct InstallError: Error, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// Downloads, checks and unpacks the adapter; returns its executable.
    public static func install(_ agent: LocalAgent, in base: URL) async throws -> URL {
        guard let adapter = adapter(for: agent) else { throw InstallError(message: "No adapter for \(agent.command)") }
        let (download, response) = try await URLSession.shared.download(from: adapter.archive)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw InstallError(message: String(localized: "下载失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）", bundle: .module))
        }
        let digest = SHA256.hash(data: try Data(contentsOf: download)).map { String(format: "%02x", $0) }.joined()
        guard digest == adapter.sha256 else {
            throw InstallError(message: String(localized: "下载的文件校验不符，已丢弃", bundle: .module))
        }
        let target = folder(for: adapter, in: base)
        let manager = FileManager.default
        try? manager.removeItem(at: target)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-xzf", download.path, "-C", target.path]
        try tar.run()
        tar.waitUntilExit()
        let executable = target.appending(path: adapter.command)
        guard tar.terminationStatus == 0, manager.fileExists(atPath: executable.path) else {
            try? manager.removeItem(at: target)
            throw InstallError(message: String(localized: "无法解压组件", bundle: .module))
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    public static func remove(_ agent: LocalAgent, in base: URL) {
        guard let adapter = adapter(for: agent) else { return }
        try? FileManager.default.removeItem(at: folder(for: adapter, in: base))
    }
}
