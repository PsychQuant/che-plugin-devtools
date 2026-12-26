// check-cpu.swift: how much processor time a program uses while nobody asks it for anything (#119).
//
//   swift check-cpu.swift --mcp [options] -- <server> [arguments…]    start an MCP server, list its tools, then wait
//   swift check-cpu.swift --run [options] -- <program> [arguments…]   start a program that keeps running, then wait
//   swift check-cpu.swift --pid <pid> [options]                       a program that is already running, such as an app
//
//   --seconds N   how long to measure (60). A timer slower than this is not seen: take at least twice its interval.
//   --settle N    how long to wait before measuring, for work that belongs to the start (5)
//   --limit P     percent of one core that is still accepted: 0.01 with --mcp, because every open session starts a copy of
//                 its own, and 0.1 otherwise. docs/idle-cpu.md has the reasons
//
// Exit status: 0 within the limit, 1 over the limit, 2 not measured.
//
// Counted: the program and its descendants, also one that ended and one that detached itself from the program. Not counted:
// helpers that launchd starts (XPC services), and work that the program causes elsewhere, such as in WindowServer. A
// descendant that detaches itself within a tenth of a second and whose environment macOS hides (its own programs, such as
// /bin/sleep) is not found either.
//
// Everything that was started for the measurement is ended after it, also when the measurement is stopped with Ctrl-C.
import Darwin
import Foundation

struct Failure: Error { let text: String }

struct Usage {
    var nanoseconds: UInt64 = 0
    var wakeups: UInt64 = 0
}

/// `proc_pid_rusage` counts in ticks of the machine's clock, not in nanoseconds.
let ticks: (numer: UInt64, denom: UInt64) = {
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    return (UInt64(base.numer), UInt64(base.denom))
}()

func usage(of pid: pid_t) -> Usage? {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard status == 0 else { return nil }
    let time = info.ri_user_time + info.ri_system_time + info.ri_child_user_time + info.ri_child_system_time
    return Usage(nanoseconds: time * ticks.numer / ticks.denom,
                 wakeups: info.ri_interrupt_wkups + info.ri_child_interrupt_wkups)
}

func children(of pid: pid_t) -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: 4096)
    let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return Array(pids.prefix(max(0, Int(count))))
}

func details(of pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

/// The environment of a process holds this text. macOS gives it only for processes of the same user, and not for its own programs.
func environment(of pid: pid_t, holds text: String) -> Bool {
    var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
    guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return false }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return false }
    return Data(buffer.prefix(size)).range(of: Data(text.utf8)) != nil
}

/// A program and everything that comes from it. It looks ten times a second, because a process that detaches itself is no
/// longer found from its parent, and because the time of one that ended there would be lost.
final class Family: @unchecked Sendable {
    /// The number of a process is used again after it ended; with the time of its start it is one process.
    private struct Member: Hashable { let pid: pid_t, started: UInt64 }
    private struct Seen { var usage: Usage, orphan: Bool }

    private let lock = NSLock()
    private let root: Member
    private let mark: String?
    private var members: [Member: Seen] = [:]
    /// Of orphans that ended. The time of any other process moves to its parent.
    private var ended = Usage()
    private var over = false

    /// `mark` is in the environment of a program that was started here.
    init(root pid: pid_t, mark: String?) throws {
        guard let info = details(of: pid), let used = usage(of: pid) else {
            throw Failure(text: "process \(pid) cannot be read: it has ended, or it belongs to another user")
        }
        root = Member(pid: pid, started: Self.start(info))
        self.mark = mark
        members[root] = Seen(usage: used, orphan: false)
        Thread.detachNewThread { [weak self] in
            while let self, self.look() { usleep(100_000) }
        }
    }

    private static func start(_ info: proc_bsdinfo) -> UInt64 { info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec }

    private func look() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !over { update() }
        return !over
    }

    private func update() {
        for (member, seen) in members {
            guard let info = details(of: member.pid), Self.start(info) == member.started, let used = usage(of: member.pid) else {
                if seen.orphan {
                    ended.nanoseconds += seen.usage.nanoseconds
                    ended.wakeups += seen.usage.wakeups
                }
                members[member] = nil
                continue
            }
            members[member] = Seen(usage: used, orphan: member != root && info.pbi_ppid == 1)
        }
        var open = members.keys.map(\.pid)
        while let pid = open.popLast() {
            for child in children(of: pid) where add(child) { open.append(child) }
        }
    }

    private func add(_ pid: pid_t) -> Bool {
        guard let info = details(of: pid), let used = usage(of: pid) else { return false }
        let member = Member(pid: pid, started: Self.start(info))
        guard members[member] == nil else { return false }
        members[member] = Seen(usage: used, orphan: info.pbi_ppid == 1)
        return true
    }

    /// Those that detached themselves before anybody looked.
    private func findDetached() {
        guard let mark else { return }
        var pids = [pid_t](repeating: 0, count: 16_384)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        for pid in pids.prefix(max(0, count)) {
            guard let info = details(of: pid), info.pbi_ppid == 1, info.pbi_uid == getuid(), Self.start(info) >= root.started,
                  environment(of: pid, holds: mark) else { continue }
            _ = add(pid)
        }
    }

    func total() -> Usage {
        lock.lock(); defer { lock.unlock() }
        findDetached()
        update()
        return members.values.reduce(into: ended) {
            $0.nanoseconds += $1.usage.nanoseconds
            $0.wakeups += $1.usage.wakeups
        }
    }

    /// Ends every member but the program itself.
    func endOthers() {
        lock.lock(); defer { lock.unlock() }
        for signal in [SIGTERM, SIGKILL] {
            findDetached()
            update()
            let others = members.keys.filter { $0 != root }
            if others.isEmpty { break }
            for member in others { kill(member.pid, signal) }
            let deadline = Date(timeIntervalSinceNow: 2)
            while Date() < deadline, others.contains(where: { details(of: $0.pid).map(Self.start) == $0.started }) { usleep(20_000) }
        }
        over = true
    }
}

struct Options {
    enum Target { case mcp([String]), run([String]), pid(pid_t) }
    var target: Target?
    var seconds = 60.0, settle = 5.0, limit = 0.1
    private var limitGiven = false

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        var mode: String?
        func number(_ name: String, above least: Double) throws -> Double {
            guard let text = rest.popFirst(), let value = Double(text), value.isFinite, value >= least else {
                throw Failure(text: "\(name) needs a number of at least \(least)")
            }
            return value
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--mcp", "--run":
                guard mode == nil, target == nil else { throw Failure(text: "give one of --mcp, --run and --pid") }
                mode = argument
            case "--pid":
                guard mode == nil, target == nil else { throw Failure(text: "give one of --mcp, --run and --pid") }
                guard let text = rest.popFirst(), let pid = pid_t(text), pid > 0 else {
                    throw Failure(text: "--pid needs the number of a process")
                }
                target = .pid(pid)
            case "--seconds": seconds = try number(argument, above: 1)
            case "--settle": settle = try number(argument, above: 0)
            case "--limit": (limit, limitGiven) = (try number(argument, above: 0), true)
            case "--":
                guard let mode, !rest.isEmpty else { throw Failure(text: "-- <program> goes with --mcp or --run") }
                target = mode == "--mcp" ? .mcp(Array(rest)) : .run(Array(rest))
                rest = []
            default: throw Failure(text: "unknown argument: \(argument)")
            }
        }
        guard target != nil else { throw Failure(text: "nothing to measure: give --mcp -- <server>, --run -- <program> or --pid <pid>") }
        if case .mcp = target, !limitGiven { limit = 0.01 }
    }
}

/// A started program. Its input stays open. What it writes is read by threads that do little else, because a program that
/// waits for a reader looks idle.
final class Started: @unchecked Sendable {
    let process = Process()
    private(set) var family: Family!
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let changed = NSCondition()
    private var answers: [Int: [String: Any]] = [:]
    private var lastWords = Data()
    private var listening: Bool
    private var stopped = false
    private let stopping = NSLock()

    init(_ command: [String], listening: Bool) throws {
        self.listening = listening
        let mark = "CHECK_CPU_RUN=\(UUID().uuidString)"
        // `env` looks the program up in PATH and replaces itself with it, so the process is the program.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [mark] + command
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        read(output) { [self] in takeLines($0) }
        read(errors) { [self] in lastWords = (lastWords + $0.suffix(4096)).suffix(4096) }
        do { family = try Family(root: process.processIdentifier, mark: mark) } catch {
            process.waitUntilExit()
            throw Failure(text: "\((command[0] as NSString).lastPathComponent) ended at once\(lastErrors())")
        }
    }

    private func read(_ pipe: Pipe, _ take: @escaping @Sendable (Data) -> Void) {
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 1 << 18)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                changed.lock()
                take(Data(buffer.prefix(count)))
                changed.broadcast()
                changed.unlock()
            }
            _ = pipe
        }
    }

    private var line = Data()

    private func takeLines(_ data: Data) {
        guard listening else { return }
        for (index, part) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            if index > 0 { takeAnswer(line); line = Data() }
            // No answer to these two questions is that long.
            if line.count < 1 << 26 { line.append(part) }
        }
    }

    private func takeAnswer(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], message["method"] == nil,
              let id = message["id"] as? Int else { return }
        answers[id] = message
    }

    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func waitForAnswer(_ id: Int, to method: String) throws {
        let deadline = Date(timeIntervalSinceNow: 60)
        changed.lock(); defer { changed.unlock() }
        while true {
            if let answer = answers[id] {
                guard let error = answer["error"] as? [String: Any] else { return }
                // A server without tools does not know the question. That is an answer.
                if method == "tools/list", error["code"] as? Int == -32601 { return }
                throw Failure(text: "the server answered \(method) with an error: \(error["message"] ?? error)")
            }
            guard process.isRunning else { throw Failure(text: "the server ended before it answered \(method)\(words)") }
            guard Date() < deadline else { throw Failure(text: "no answer to \(method) in 60 seconds\(words)") }
            _ = changed.wait(until: min(deadline, Date(timeIntervalSinceNow: 0.2)))
        }
    }

    /// From here on what the program writes is read and dropped.
    func stopListening() { changed.lock(); listening = false; line = Data(); changed.unlock() }

    func lastErrors() -> String { usleep(50_000); changed.lock(); defer { changed.unlock() }; return words }

    private var words: String {
        let lines = String(decoding: lastWords, as: UTF8.self).split(separator: "\n").suffix(5)
        return lines.isEmpty ? "" : "; its last error output:\n" + lines.map { "    \($0)" }.joined(separator: "\n")
    }

    /// Ends the program and everything that came from it. A second call waits for the first one.
    func stop() {
        stopping.lock(); defer { stopping.unlock() }
        if stopped { return }
        stopped = true
        try? input.fileHandleForWriting.close()
        for step in [nil, SIGTERM, SIGKILL] {
            if let step, process.isRunning { kill(process.processIdentifier, step) }
            let deadline = Date(timeIntervalSinceNow: 3)
            while process.isRunning, Date() < deadline { usleep(20_000) }
        }
        family?.endOthers()
    }
}

/// Ctrl-C and `timeout` do not reach the program, because it has a process group of its own.
func stopOnSignals(_ started: Started) -> [any DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            started.stop()
            FileHandle.standardError.write(Data("check-cpu: not measured: stopped\n".utf8))
            exit(2)
        }
        source.resume()
        return source
    }
}

func measure(_ options: Options) throws -> Bool {
    let family: Family, name: String
    var started: Started?, sources: [any DispatchSourceSignal] = []
    defer { started?.stop(); sources.forEach { $0.cancel() } }
    switch options.target! {
    case .pid(let given):
        (family, name) = (try Family(root: given, mark: nil), "process \(given)")
    case .run(let command), .mcp(let command):
        var listening = false
        if case .mcp = options.target! { listening = true }
        let program = try Started(command, listening: listening)
        started = program
        sources = stopOnSignals(program)
        (family, name) = (program.family, (command[0] as NSString).lastPathComponent)
    }
    if case .mcp = options.target!, let server = started {
        try server.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
            "clientInfo": ["name": "check-cpu", "version": "1"]]])
        try server.waitForAnswer(1, to: "initialize")
        try server.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        try server.send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        try server.waitForAnswer(2, to: "tools/list")
        server.stopListening()
    }
    func read() throws -> Usage {
        if let started, !started.process.isRunning {
            throw Failure(text: "\(name) ended, so there is nothing to measure\(started.lastErrors())")
        }
        if case .pid(let given) = options.target!, kill(given, 0) != 0, errno == ESRCH {
            throw Failure(text: "\(name) ended, so there is nothing to measure")
        }
        return family.total()
    }
    Thread.sleep(forTimeInterval: options.settle)
    let clock = ContinuousClock(), before = try read(), start = clock.now
    Thread.sleep(forTimeInterval: options.seconds)
    let after = try read(), spent = start.duration(to: clock.now) / .seconds(1)
    guard after.nanoseconds >= before.nanoseconds else {
        throw Failure(text: "a process of \(name) went away and took its time with it; measure again")
    }
    let milliseconds = Double(after.nanoseconds - before.nanoseconds) / 1e6
    let percent = milliseconds / 10 / spent
    let fine = percent <= options.limit
    print(String(format: "%@ %@: %.3f%% of a core while idle (%.1f ms in %.0f s, %llu wakeups; limit %g%%)", fine ? "ok  " : "OVER",
                 name, percent, milliseconds, spent, after.wakeups - min(before.wakeups, after.wakeups), options.limit))
    return fine
}

signal(SIGPIPE, SIG_IGN)
do {
    exit(try measure(Options(Array(CommandLine.arguments.dropFirst()))) ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("check-cpu: not measured: \((error as? Failure)?.text ?? "\(error)")\n".utf8))
    exit(2)
}
