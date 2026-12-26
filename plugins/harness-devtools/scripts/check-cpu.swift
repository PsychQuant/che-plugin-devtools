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
// Counted: the program, its running descendants, and descendants that ended and were waited for. Not counted: helpers
// that launchd starts (XPC services), and work that the program causes elsewhere, such as in WindowServer.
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

/// The program and all its running descendants. A child that ends in between moves into the count of its parent, so the
/// difference of two totals stays right.
func total(of root: pid_t) throws -> Usage {
    guard var sum = usage(of: root) else {
        throw Failure(text: "process \(root) cannot be read: it has ended, or it belongs to another user")
    }
    var open = children(of: root)
    while let pid = open.popLast() {
        if let one = usage(of: pid) {
            sum.nanoseconds += one.nanoseconds
            sum.wakeups += one.wakeups
        }
        open += children(of: pid)
    }
    return sum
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

/// A started program whose input stays open and whose output is read all the time, so that it never waits for us.
final class Started: @unchecked Sendable {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    private let errors = FileManager.default.temporaryDirectory.appendingPathComponent("check-cpu-\(UUID().uuidString)")
    private let changed = NSCondition()
    private var buffer = Data(), answered = Set<Int>()

    init(_ command: [String]) throws {
        signal(SIGPIPE, SIG_IGN)
        // `env` looks the program up in PATH and replaces itself with it, so the process is the program.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.standardInput = input
        process.standardOutput = output
        FileManager.default.createFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
        process.standardError = try FileHandle(forWritingTo: errors)
        output.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            take(data)
        }
        try process.run()
    }

    private func take(_ data: Data) {
        changed.lock(); defer { changed.unlock() }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<end]
            if let message = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               message["method"] == nil, let id = message["id"] as? Int { answered.insert(id) }
            buffer.removeSubrange(buffer.startIndex...end)
        }
        changed.broadcast()
    }

    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func waitForAnswer(_ id: Int, to method: String) throws {
        let deadline = Date(timeIntervalSinceNow: 60)
        changed.lock(); defer { changed.unlock() }
        while !answered.contains(id) {
            guard process.isRunning else { throw Failure(text: "the server ended before it answered \(method)\(lastErrors())") }
            guard Date() < deadline else { throw Failure(text: "no answer to \(method) in 60 seconds\(lastErrors())") }
            _ = changed.wait(until: min(deadline, Date(timeIntervalSinceNow: 0.2)))
        }
    }

    func lastErrors() -> String {
        guard let text = try? String(contentsOf: errors, encoding: .utf8), !text.isEmpty else { return "" }
        return "; its last error output:\n" + text.split(separator: "\n").suffix(5).map { "    \($0)" }.joined(separator: "\n")
    }

    func stop() {
        let descendants = children(of: process.processIdentifier)
        try? input.fileHandleForWriting.close()
        for step in [nil, SIGTERM, SIGKILL] {
            if let step, process.isRunning { kill(process.processIdentifier, step) }
            let deadline = Date(timeIntervalSinceNow: 3)
            while process.isRunning, Date() < deadline { usleep(50_000) }
        }
        for pid in descendants where getppid(of: pid) == 1 { kill(pid, SIGTERM) }
        try? FileManager.default.removeItem(at: errors)
    }

    /// A child that lost its parent belongs to launchd. The check keeps us from ending a process that got the number later.
    private func getppid(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : nil
    }
}

func measure(_ options: Options) throws -> Bool {
    let pid: pid_t, name: String
    var started: Started?
    defer { started?.stop() }
    switch options.target! {
    case .pid(let given):
        (pid, name) = (given, "process \(given)")
    case .run(let command), .mcp(let command):
        let program = try Started(command)
        started = program
        (pid, name) = (program.process.processIdentifier, (command[0] as NSString).lastPathComponent)
    }
    if case .mcp = options.target!, let server = started {
        try server.send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [
            "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
            "clientInfo": ["name": "check-cpu", "version": "1"]]])
        try server.waitForAnswer(1, to: "initialize")
        try server.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        try server.send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        try server.waitForAnswer(2, to: "tools/list")
    }
    func read() throws -> Usage {
        // An ended child stays readable until it is waited for, so ask the process itself first.
        if let started, !started.process.isRunning {
            throw Failure(text: "\(name) ended, so there is nothing to measure\(started.lastErrors())")
        }
        return try total(of: pid)
    }
    Thread.sleep(forTimeInterval: options.settle)
    let clock = ContinuousClock(), before = try read(), start = clock.now
    Thread.sleep(forTimeInterval: options.seconds)
    let after = try read(), spent = start.duration(to: clock.now) / .seconds(1)
    let milliseconds = Double(after.nanoseconds - min(before.nanoseconds, after.nanoseconds)) / 1e6
    let percent = milliseconds / 10 / spent
    let fine = percent <= options.limit
    print(String(format: "%@ %@: %.3f%% of a core while idle (%.1f ms in %.0f s, %llu wakeups; limit %g%%)", fine ? "ok  " : "OVER",
                 name, percent, milliseconds, spent, after.wakeups - min(before.wakeups, after.wakeups), options.limit))
    return fine
}

do {
    exit(try measure(Options(Array(CommandLine.arguments.dropFirst()))) ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("check-cpu: not measured: \((error as? Failure)?.text ?? "\(error)")\n".utf8))
    exit(2)
}
