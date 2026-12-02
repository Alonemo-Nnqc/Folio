import Darwin

/// `folio-cli agent-guard <folio pid> <executable> [arguments…]`: runs a reading chat's agent so that it ends with Folio.
///
/// The guard leads a process group of its own; the agent, and whatever the agent starts, are in it. The agent gets
/// Folio's pipes directly (the guard keeps none of them open). The group is ended — SIGTERM, then SIGKILL after two
/// seconds — when Folio exits for any reason (quit, crash, force quit), or when Folio asks the guard to stop the agent.
/// When the agent exits by itself, the guard exits with its status after ending what the agent left running.
enum AgentGuard {
    static func run(_ arguments: [String]) -> Never {
        guard arguments.count >= 2, let parent = pid_t(arguments[0]) else {
            fputs("usage: folio-cli agent-guard <parent pid> <executable> [arguments…]\n", stderr)
            exit(64)
        }
        setpgid(0, 0)
        let group = getpgrp()
        // Folio's stop request and a closed terminal come through kqueue; the default action would skip the cleanup.
        for signal in [SIGTERM, SIGINT, SIGHUP] { Darwin.signal(signal, SIG_IGN) }
        if getppid() != parent { exit(1) }

        let child = spawn(Array(arguments.dropFirst()))
        // Folio's pipes belong to the agent alone: Folio sees the end of its output when the agent's ends.
        let null = open("/dev/null", O_RDWR)
        for descriptor in [STDIN_FILENO, STDOUT_FILENO] { dup2(null, descriptor) }

        let queue = kqueue()
        var changes = [
            event(UInt(child), EVFILT_PROC, NOTE_EXIT),
            event(UInt(parent), EVFILT_PROC, NOTE_EXIT),
            event(UInt(SIGTERM), EVFILT_SIGNAL, 0),
            event(UInt(SIGINT), EVFILT_SIGNAL, 0),
            event(UInt(SIGHUP), EVFILT_SIGNAL, 0),
        ]
        var results = Array(repeating: event(0, 0, 0), count: changes.count)
        // Registering does not wait (zero timeout); a process already gone comes back as an error (ESRCH).
        var now = timespec(tv_sec: 0, tv_nsec: 0)
        let count = keventCall(queue, &changes, Int32(changes.count), &results, Int32(results.count), &now)
        if count < 0 || getppid() != parent { stop(group: group, child: child) }
        for index in 0..<Int(count) { handle(results[index], group: group, child: child) }
        // An agent that exited before it was watched is never reported: look once.
        var early: Int32 = 0
        if waitpid(child, &early, WNOHANG) == child { finish(group: group, status: early) }

        while true {
            var fired = event(0, 0, 0)
            guard keventCall(queue, nil, 0, &fired, 1, nil) == 1 else { continue }
            handle(fired, group: group, child: child)
        }
    }

    /// The agent's exit ends the guard with its status; anything else (Folio gone, a stop request) ends the group.
    private static func handle(_ fired: kevent, group: pid_t, child: pid_t) {
        if fired.ident == UInt(child), fired.filter == Int16(EVFILT_PROC) { finish(group: group, child: child) }
        stop(group: group, child: child)
    }

    /// The `kevent` call (the name is also the struct's).
    nonisolated(unsafe) private static let keventCall: (Int32, UnsafePointer<kevent>?, Int32, UnsafeMutablePointer<kevent>?, Int32, UnsafePointer<timespec>?) -> Int32 = kevent

    private static func event(_ ident: UInt, _ filter: Int32, _ flags: UInt32) -> kevent {
        kevent(ident: ident, filter: Int16(filter), flags: UInt16(EV_ADD | EV_ENABLE), fflags: flags, data: 0, udata: nil)
    }

    /// Starts the agent in the guard's group, with default signal handling (ignored signals would carry over).
    private static func spawn(_ command: [String]) -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let status = posix_spawn(&pid, command[0], nil, &attributes, &argv, environ)
        posix_spawnattr_destroy(&attributes)
        guard status == 0 else {
            fputs("folio-cli agent-guard: cannot start \(command[0]): \(String(cString: strerror(status)))\n", stderr)
            exit(127)
        }
        return pid
    }

    /// The agent exited: what it left running ends too, and the guard exits as the agent did.
    private static func finish(group: pid_t, child: pid_t) -> Never {
        var status: Int32 = 0
        waitpid(child, &status, 0)
        finish(group: group, status: status)
    }

    private static func finish(group: pid_t, status: Int32) -> Never {
        kill(-group, SIGTERM)
        let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        exit(code)
    }

    /// Folio is gone, or asked for the agent to stop: the whole group ends, gently first.
    private static func stop(group: pid_t, child: pid_t) -> Never {
        kill(-group, SIGTERM)
        for _ in 0..<20 {
            var status: Int32 = 0
            if waitpid(child, &status, WNOHANG) == child { break }
            usleep(100_000)
        }
        kill(-group, SIGKILL)
        exit(0)
    }
}
