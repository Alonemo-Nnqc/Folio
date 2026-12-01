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
    private var stderrTail = Data()
    private var ended = false

    private static let stderrLimit = 16_384

    public init(_ launch: ChatLaunch) throws {
        process.executableURL = launch.executable
        process.arguments = launch.arguments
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
            try input.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            throw ChatTransportError(message: "the agent has ended")
        }
    }

    public func closeInput() {
        try? input.close()
    }

    public func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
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
