import Darwin
import Foundation
import FolioTranslate

/// The pipe to one agent process: lines out of its stdout, lines into its stdin. Tests replace it with a script.
public protocol ChatTransport: AnyObject, Sendable {
    /// Lines the agent writes, split on LF only (JSON allows U+2028 inside strings); ends when the agent exits.
    var lines: AsyncStream<Data> { get }
    func send(_ line: String) throws
    /// Closes the agent's stdin: an orderly end for agents that read until EOF.
    func closeInput()
    /// Ends the agent: SIGTERM, then SIGKILL two seconds later.
    func terminate()
    /// The end of what the agent wrote to stderr, for error messages.
    var diagnostics: String { get }
}

public struct ChatLaunch: Sendable, Hashable {
    public var executable: URL
    public var arguments: [String]
    public var workingDirectory: URL
    /// Added to the login shell's environment.
    public var environment: [String: String]

    public init(executable: URL, arguments: [String], workingDirectory: URL, environment: [String: String] = [:]) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
    }
}

public struct ChatTransportError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// A running agent process.
public final class ChatProcess: ChatTransport, @unchecked Sendable {
    public let lines: AsyncStream<Data>
    private let process = Process()
    private let input: FileHandle
    private let lock = NSLock()
    private let writing = NSLock()
    private var stderrTail = Data()
    private var ended = false
    /// Started under `agent-guard`: its process id is also its process group's.
    private var guarded = false

    private static let stderrLimit = 16_384

    /// `folio-cli`, which runs each agent under `agent-guard` so that the agent and what it starts end with Folio,
    /// however Folio ends. Unset (tests), agents are started directly.
    nonisolated(unsafe) public static var guardExecutable: URL?

    public init(_ launch: ChatLaunch) throws {
        if let guardian = Self.guardExecutable {
            guard FileManager.default.isExecutableFile(atPath: launch.executable.path) else {
                throw ChatTransportError(message: "\(launch.executable.lastPathComponent): \(String(localized: "找不到这个程序", bundle: .module))")
            }
            process.executableURL = guardian
            process.arguments = ["agent-guard", String(getpid()), launch.executable.path] + launch.arguments
            guarded = true
        } else {
            process.executableURL = launch.executable
            process.arguments = launch.arguments
        }
        process.currentDirectoryURL = launch.workingDirectory
        process.environment = AgentRuntime.environment().merging(launch.environment) { _, new in new }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        input = stdin.fileHandleForWriting
        // Writing to an agent that already exited must not raise SIGPIPE, which would end Folio.
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

        var continuation: AsyncStream<Data>.Continuation!
        lines = AsyncStream(bufferingPolicy: .unbounded) { continuation = $0 }
        let output = continuation!
        let splitter = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if let rest = splitter.finish() { output.yield(rest) }
                output.finish()
                return
            }
            for line in splitter.append(chunk) { output.yield(line) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            self?.keepDiagnostics(chunk)
        }
        let id = ObjectIdentifier(self)
        process.terminationHandler = { [weak self] _ in
            if let self { self.lock.withLock { self.ended = true } }
            ChatProcess.running.remove(id)
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            output.finish()
            throw ChatTransportError(message: "\(launch.executable.lastPathComponent): \(error.localizedDescription)")
        }
        ChatProcess.running.add(self)
    }

    private func keepDiagnostics(_ chunk: Data) {
        lock.withLock {
            stderrTail.append(chunk)
            if stderrTail.count > Self.stderrLimit { stderrTail = stderrTail.suffix(Self.stderrLimit) }
        }
    }

    public var diagnostics: String {
        lock.withLock { String(decoding: stderrTail, as: UTF8.self) }
    }

    public var isRunning: Bool { process.isRunning }

    public func send(_ line: String) throws {
        guard lock.withLock({ !ended }) else { throw ChatTransportError(message: "the agent has ended") }
        do {
            // One line at a time: a chat's title and its first message may be sent at the same moment.
            try writing.withLock { try input.write(contentsOf: Data((line + "\n").utf8)) }
        } catch {
            throw ChatTransportError(message: "the agent has ended")
        }
    }

    public func closeInput() {
        try? input.close()
    }

    /// Ends the agent: under the guard, the guard ends the agent's whole group (gently, then by force after 2 s).
    public func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        let group = guarded
        DispatchQueue.global().asyncAfter(deadline: .now() + (group ? 3 : 2)) { [process] in
            if process.isRunning { kill(group ? -pid : pid, SIGKILL) }
        }
    }

    /// Ends what a Folio that ended without cleaning up left running (its guard killed too): processes whose parent
    /// is gone and whose working folder is a chat's, and everything they started — never their whole process group,
    /// which may hold processes that are not theirs. Returns how many processes were ended.
    @discardableResult
    public static func endOrphans(in chatsFolder: URL) -> Int {
        let root = chatsFolder.standardizedFileURL.path + "/"
        let all = allProcesses()
        var children: [pid_t: [pid_t]] = [:]
        var orphans: [pid_t] = []
        for pid in all {
            guard let parent = parent(of: pid) else { continue }
            children[parent, default: []].append(pid)
            if parent == 1, let folder = workingDirectory(of: pid), (folder + "/").hasPrefix(root) { orphans.append(pid) }
        }
        var doomed: [pid_t] = []
        var queue = orphans
        while let pid = queue.popLast() {
            guard pid != getpid(), !doomed.contains(pid) else { continue }
            doomed.append(pid)
            queue += children[pid] ?? []
        }
        // The same processes two seconds on, not others that got their numbers.
        let started = doomed.map { ($0, startTime(of: $0)) }
        for pid in doomed { kill(pid, SIGTERM) }
        if !doomed.isEmpty {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                for (pid, time) in started where time != nil && startTime(of: pid) == time { kill(pid, SIGKILL) }
            }
        }
        return doomed.count
    }

    private static func allProcesses() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(found, 0)))).filter { $0 > 1 }
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    /// Every agent still running, so quitting Folio ends them all.
    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: [ObjectIdentifier: ChatProcess] = [:]

        func add(_ process: ChatProcess) { lock.withLock { processes[ObjectIdentifier(process)] = process } }
        func remove(_ id: ObjectIdentifier) { _ = lock.withLock { processes.removeValue(forKey: id) } }

        func terminateAll() {
            let all = lock.withLock { Array(processes.values) }
            all.forEach { $0.terminate() }
        }
    }

    static let running = Registry()

    /// Ends every agent the chat started (Folio is quitting).
    public static func terminateAll() { running.terminateAll() }
}

/// Splits a byte stream into lines on LF only, dropping a CR before it and empty lines.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [Data] {
        lock.withLock {
            buffer.append(chunk)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<newline]
                if line.last == 0x0D { line = line.dropLast() }
                if !line.isEmpty { lines.append(Data(line)) }
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
    }

    func finish() -> Data? {
        lock.withLock {
            defer { buffer = Data() }
            return buffer.isEmpty ? nil : buffer
        }
    }
}
