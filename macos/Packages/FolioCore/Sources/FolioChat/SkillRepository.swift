import Foundation

/// Skills from a repository on the web (设置 ▸ 智能体 ▸ 技能 ▸ 添加): the address is understood as people copy it, the
/// repository fetched into a temporary folder, and the skills in it found for the user to choose from.
public enum SkillRepository {
    public enum Failure: LocalizedError, Equatable {
        case notALink, notFound, noSkill, network(String), tooLarge

        public var errorDescription: String? {
            switch self {
            case .notALink: String(localized: "这不是仓库链接", bundle: .module)
            case .notFound: String(localized: "找不到这个仓库，或者它不是公开的", bundle: .module)
            case .noSkill: String(localized: "这个仓库里没有技能（含有 SKILL.md 的文件夹）", bundle: .module)
            case .network(let message): String(localized: "无法下载：\(message)", bundle: .module)
            case .tooLarge: String(localized: "仓库太大，请改用其中某个技能文件夹的链接，或下载后从文件夹添加", bundle: .module)
            }
        }
    }

    /// A repository's address, and the part of it that was meant.
    public struct Link: Sendable, Hashable {
        public var host: String
        /// "owner/name"; with groups on GitLab, all of them.
        public var name: String
        /// What follows /tree/ or /blob/: the branch and a path, not yet told apart (a branch may have slashes).
        var tail: [String] = []
        /// One skill by name (skills.sh/owner/repo/skill, `--skill name`).
        var skill: String?
        var overSSH = false

        public var repository: String { (host + "/" + name).lowercased() }
        public var home: String { "https://\(host)/\(name)" }
        public var title: String { name }
        public var address: String {
            let place = tail.isEmpty ? home : home + (host.contains("gitlab") ? "/-/tree/" : "/tree/") + tail.joined(separator: "/")
            return skill.map { "\(place) --skill \($0)" } ?? place
        }

        public init(_ text: String) throws {
            var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
            // The command skill sites give: npx skills add owner/repo --skill name
            if let add = words.firstIndex(of: "add"), add > 0 { words.removeFirst(add + 1) }
            if let flag = words.firstIndex(where: { $0 == "--skill" || $0 == "-s" }), flag + 1 < words.count {
                skill = words[flag + 1]
                words.removeSubrange(flag...flag + 1)
            }
            words.removeAll { $0.hasPrefix("-") }
            guard words.count == 1, var address = words.first else { throw Failure.notALink }
            if let match = address.wholeMatch(of: /(?:ssh:\/\/)?git@([A-Za-z0-9.-]+)[:\/](.+)/) {
                address = "https://\(match.1)/\(match.2)"
                overSSH = true
            }
            // owner/repo alone is GitHub's.
            if !address.contains("://") {
                address = (address.split(separator: "/").first.map { $0.contains(".") } ?? false ? "https://" : "https://github.com/") + address
            }
            guard let url = URL(string: address), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.user() == nil,
                  var host = url.host()?.lowercased(), host.contains(".") else { throw Failure.notALink }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            var parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2, !parts.contains(where: { $0 == ".." || $0.hasPrefix("-") && $0 != "-" }) else { throw Failure.notALink }
            switch host {
            case "skills.sh":
                host = "github.com"
                if parts.count > 2 { skill = parts[2]; parts = Array(parts.prefix(2)) }
            case "raw.githubusercontent.com":
                host = "github.com"
                tail = Array(parts.dropFirst(2))
                if tail.starts(with: ["refs", "heads"]) { tail.removeFirst(2) }
                parts = Array(parts.prefix(2))
            default:
                if let mark = parts.firstIndex(where: { ["tree", "blob", "src"].contains($0) }), mark >= 2 {
                    tail = Array(parts[(mark + 1)...])
                    if parts[mark] == "src", tail.first == "branch" { tail.removeFirst() }
                    parts = Array(parts[..<mark])
                }
                if parts.last == "-" { parts.removeLast() }
                // A page of the repository (its issues, say), not a part of it.
                if !host.contains("gitlab") { parts = Array(parts.prefix(2)) }
            }
            if tail.last?.lowercased() == "skill.md" { tail.removeLast() }
            if parts[parts.count - 1].hasSuffix(".git") { parts[parts.count - 1].removeLast(4) }
            guard parts.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil }) else { throw Failure.notALink }
            self.host = host
            name = parts.joined(separator: "/")
        }

        /// The branch and the path, as they may be told apart; the likeliest first. An empty branch is the default one.
        var places: [(branch: String, path: String)] {
            guard !tail.isEmpty else { return [("", "")] }
            return (1...min(3, tail.count)).map { (tail.prefix($0).joined(separator: "/"), tail.dropFirst($0).joined(separator: "/")) }
        }
    }

    public struct Found: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var description: String
        public var folder: URL
        /// Programs among its files, which an agent may run.
        public var hasPrograms: Bool
    }

    /// A repository fetched into a folder of its own; `discard` it when done.
    public struct Checkout: Sendable {
        public var link: Link
        public var folder: URL
        public var skills: [Found]

        public func discard() { try? FileManager.default.removeItem(at: folder) }
    }

    static let sizeLimit: Int64 = 300_000_000

    public static func fetch(_ address: String) async throws -> Checkout {
        let link = try Link(address)
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-skills-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var failure = Failure.notFound
            for (branch, path) in link.places {
                do {
                    let root = try await download(link, branch: branch, into: folder)
                    try Task.checkCancellation()
                    let start = path.isEmpty ? root : root.appending(path: path, directoryHint: .isDirectory)
                    guard FileManager.default.fileExists(atPath: start.path) else { continue }
                    var skills = find(in: start)
                    if let skill = link.skill { skills = skills.filter { $0.id == skill || $0.name == skill || $0.folder.lastPathComponent == skill } }
                    guard !skills.isEmpty else { throw Failure.noSkill }
                    return Checkout(link: link, folder: folder, skills: skills)
                } catch Failure.notFound {
                    failure = .notFound
                }
            }
            throw failure
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// The folders with a SKILL.md, one of each name: many repositories hold copies for several agents (.claude/skills…).
    static func find(in start: URL) -> [Found] {
        let manager = FileManager.default
        var found: [(Found, hidden: Bool, depth: Int)] = []
        func visit(_ folder: URL, hidden: Bool, depth: Int) {
            if manager.fileExists(atPath: folder.appending(path: "SKILL.md").path), let about = ChatSkillLibrary.describe(folder) {
                found.append((Found(id: ChatSkillLibrary.id(of: folder), name: about.name, description: about.description, folder: folder, hasPrograms: hasPrograms(folder)), hidden, depth))
                // A skill at the top of a repository may have others beside it; inside one there are none.
                if depth > 0 { return }
            }
            guard depth < 8, found.count < 500 else { return }
            for entry in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [] {
                guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), values.isDirectory == true, values.isSymbolicLink != true,
                      ![".git", "node_modules"].contains(entry.lastPathComponent) else { continue }
                visit(entry, hidden: hidden || entry.lastPathComponent.hasPrefix("."), depth: depth + 1)
            }
        }
        visit(start, hidden: false, depth: 0)
        var seen: Set<String> = []
        return found.sorted { ($0.hidden ? 1 : 0, $0.depth, $0.0.folder.path) < ($1.hidden ? 1 : 0, $1.depth, $1.0.folder.path) }
            .map(\.0).filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func hasPrograms(_ folder: URL) -> Bool {
        let kinds: Set<String> = ["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "php", "swift", "go", "command", "applescript", "ps1", "bat", "exe"]
        return (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).contains { kinds.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    // MARK: Fetching

    /// GitHub's and GitLab's archives need no git; other hosts, and repositories only the user can read, go through it.
    private static func download(_ link: Link, branch: String, into folder: URL) async throws -> URL {
        let ref = branch.isEmpty ? "HEAD" : branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        let archive: String? = switch link.host {
        case _ where link.overSSH: nil
        case "github.com": "\(link.home)/archive/\(ref).zip"
        case "gitlab.com": "\(link.home)/-/archive/\(ref)/archive.zip"
        default: nil
        }
        if let archive, let url = URL(string: archive) {
            do { return try await unpack(url, into: folder) } catch Failure.notFound { if git == nil { throw Failure.notFound } }
        }
        return try await clone(link, branch: branch, into: folder)
    }

    private static func unpack(_ url: URL, into folder: URL) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Folio", forHTTPHeaderField: "User-Agent")
        let file: URL, response: URLResponse
        do { (file, response) = try await URLSession.shared.download(for: request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure.network(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw [401, 403, 404].contains(status) ? Failure.notFound : Failure.network("HTTP \(status)") }
        guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ Int64($0) <= sizeLimit }) ?? false else { throw Failure.tooLarge }
        // A page that asks to sign in is not an archive.
        guard let head = try? FileHandle(forReadingFrom: file).read(upToCount: 2), head == Data("PK".utf8) else { throw Failure.notFound }
        let target = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let result = await run(URL(filePath: "/usr/bin/ditto"), ["-x", "-k", file.path, target.path])
        guard result.status == 0 else { throw Failure.network(result.error) }
        // Everything is in one folder named after the repository and the branch.
        let entries = (try? FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)) ?? []
        return entries.count == 1 ? entries[0] : target
    }

    /// Git where it is installed. (/usr/bin/git only offers to install the developer tools when they are missing.)
    private static let git = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                              "/Applications/Xcode.app/Contents/Developer/usr/bin/git"].first(where: FileManager.default.isExecutableFile).map { URL(filePath: $0) }

    private static func clone(_ link: Link, branch: String, into folder: URL) async throws -> URL {
        guard let git else { throw Failure.notFound }
        let target = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let address = link.overSSH ? "ssh://git@\(link.host)/\(link.name).git" : "\(link.home).git"
        // Links as plain files; no hooks; never a question in a terminal nobody sees.
        let result = await run(git, ["-c", "core.symlinks=false", "-c", "core.hooksPath=/dev/null", "clone", "--quiet", "--depth", "1", "--single-branch"]
            + (branch.isEmpty ? [] : ["--branch", branch]) + ["--", address, target.path],
            environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "/usr/bin/true", "GIT_ALLOW_PROTOCOL": "https:ssh", "GIT_LFS_SKIP_SMUDGE": "1",
                          "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"])
        try Task.checkCancellation()
        guard result.status == 0 else {
            let network = ["Could not resolve host", "Failed to connect", "Connection timed out", "unable to access"].contains(where: result.error.contains)
            throw network && !result.error.contains("404") && !result.error.contains("403") ? Failure.network(result.error) : Failure.notFound
        }
        return target
    }

    /// Runs a command to its end (or ends it when the task is cancelled); its error output's last line.
    private static func run(_ command: URL, _ arguments: [String], environment: [String: String] = [:]) async -> (status: Int32, error: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = command
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.standardError = pipe
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try process.run() } catch { return continuation.resume(returning: (-1, error.localizedDescription)) }
                    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    continuation.resume(returning: (process.terminationStatus, text.split(separator: "\n").last.map(String.init) ?? ""))
                }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
    }
}
