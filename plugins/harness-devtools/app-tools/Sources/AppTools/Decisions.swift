import Foundation

enum DecisionsCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let rest = Array(arguments.dropFirst())
        switch arguments.first {
        case "find": return try find(rest)
        case "check": return try check(Context(rest))
        case "set": return try set(Context(rest, extra: ["--key", "--value", "--reason"]))
        case "verify": return try verify(Context(rest))
        default: throw CommandFailure(.usage, "decisions 的子指令是 find、check、set、verify。\n\(AppToolsCommand.usage)")
        }
    }

    private struct Context {
        let options: Options
        let catalog: Catalog
        let project: URL
        let platforms: Set<Platform>
        let file: DecisionFile

        init(_ arguments: [String], extra: Set<String> = []) throws {
            options = try Options(arguments, values: extra.union(["--catalog", "--project-dir", "--platforms"]))
            project = try options.directory("--project-dir")
            platforms = try options.platforms()
            catalog = try Catalog(contentsOf: URL(filePath: options.required("--catalog")))
            file = try DecisionFile(in: project, catalog: catalog, platforms: platforms)
        }
    }

    private static func find(_ arguments: [String]) throws -> CommandResult {
        let options = try Options(arguments, values: ["--from"])
        let start = try options.optional("--from") == nil
            ? URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
            : options.directory("--from")
        let roots = AppRoot.search(from: start)
        let output = roots.map(\.filePath).joined(separator: "\n")
        switch roots.count {
        case 0: return CommandResult(.incomplete, errors: "找不到 App：\(start.filePath) 附近沒有 project.yml、.xcodeproj 或 Package.swift。")
        case 1: return CommandResult(.ok, output: output)
        default: return CommandResult(.ambiguous, output: output, errors: "找到 \(roots.count) 個 App，請指定一個。")
        }
    }

    private static func check(_ context: Context) throws -> CommandResult {
        var isComplete = true
        let entries = context.catalog.questions.map { question -> [String: Any] in
            var entry: [String: Any] = ["key": question.key]
            guard question.applies(to: context.platforms) else {
                entry["status"] = "not_applicable"
                return entry
            }
            if let decision = context.file.decisions[question.key] {
                entry["status"] = "decided"
                return entry.merging(decision.json) { _, new in new }
            }
            isComplete = false
            entry["status"] = "undecided"
            entry["type"] = question.type.rawValue
            entry["question"] = question.question
            entry["guidance"] = question.guidance
            if question.type == .list {
                entry["choices"] = question.choices(for: context.platforms).map { ["value": $0.value, "label": $0.label] }
            }
            if let template = question.template { entry["template"] = template }
            return entry
        }
        return CommandResult(isComplete ? .ok : .incomplete,
                             output: try JSON.text(["complete": isComplete, "decisions": entries]))
    }

    private static func set(_ context: Context) throws -> CommandResult {
        let key = try context.options.required("--key")
        guard let question = context.catalog.question(key) else {
            throw CommandFailure(.usage, "題目目錄沒有 \(key)。Xcode 專案已經有的值（例如版本）與密碼不記在決定檔。")
        }
        guard question.applies(to: context.platforms) else {
            throw CommandFailure(.usage, "\(key) 不適用於這個 App 的平台。")
        }
        let text = try context.options.required("--value")
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) else {
            throw CommandFailure(.usage, "--value 不是 JSON：\(text)")
        }
        if let problem = question.problem(with: value, platforms: context.platforms) {
            throw CommandFailure(.usage, "\(key)：\(problem)。")
        }
        let reason = try context.options.required("--reason").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw CommandFailure(.usage, "--reason 不能是空白。") }
        let decision = Decision(value: value, reason: reason, decided: Day.today())
        try context.file.save(decision, for: key)
        return CommandResult(.ok, output: try JSON.text([key: decision.json]))
    }

    private static func verify(_ context: Context) throws -> CommandResult {
        var problems: [String] = []
        var undecided: [String] = []
        for question in context.catalog.questions where question.applies(to: context.platforms) {
            guard let decision = context.file.decisions[question.key] else {
                undecided.append(question.key)
                continue
            }
            guard let evidence = question.codeEvidence, let isWanted = JSON.bool(decision.value) else { continue }
            let files = try SwiftSources.files(in: context.project, containing: evidence)
            if isWanted, files.isEmpty {
                problems.append("\(question.key)：決定是要提供，但程式裡沒有 \(evidence.joined(separator: " 或 "))。"
                    + (question.template.map { "範本：\($0)" } ?? ""))
            } else if !isWanted, !files.isEmpty {
                problems.append("\(question.key)：決定是不提供，但程式裡有：\(files.joined(separator: "、"))")
            }
        }
        let status: ToolStatus = !problems.isEmpty ? .failed : !undecided.isEmpty ? .incomplete : .ok
        return CommandResult(status, output: problems.joined(separator: "\n"),
                             errors: undecided.isEmpty ? "" : "還沒決定：\(undecided.joined(separator: "、"))")
    }
}

struct Decision {
    /// Checked against the catalog when it was read or set.
    let value: Any
    let reason: String
    let decided: String

    var json: [String: Any] { ["value": value, "reason": reason, "decided": decided] }
}

/// `app-decisions.json` in the app root. A file that cannot be understood stops the command: it is
/// never taken for "undecided" and never overwritten.
struct DecisionFile {
    static let name = "app-decisions.json"

    let decisions: [String: Decision]
    private let url: URL
    /// Everything in the file, with keys of newer versions of the catalog.
    private let contents: [String: Any]

    init(in project: URL, catalog: Catalog, platforms: Set<Platform>) throws {
        url = project.appending(path: Self.name)
        guard url.exists || url.isSymbolicLink else {
            contents = [:]
            decisions = [:]
            return
        }
        guard !url.isSymbolicLink else { throw Self.invalid("是符號連結，請改成一般檔案") }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Self.invalid("讀不到：\(error.localizedDescription)") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Self.invalid("不是 JSON 物件")
        }
        contents = object
        var decisions: [String: Decision] = [:]
        for question in catalog.questions {
            guard let entry = object[question.key] else { continue }
            // An answer to a question that does not apply is not used, but it still has to be valid.
            let applies = question.applies(to: platforms)
            let decision = try Self.decision(entry, for: question, platforms: applies ? platforms : question.platforms)
            if applies { decisions[question.key] = decision }
        }
        self.decisions = decisions
    }

    func save(_ decision: Decision, for key: String) throws {
        let updated = contents.merging([key: decision.json]) { _, new in new }
        do {
            try Data(JSON.text(updated).utf8).write(to: url, options: .atomic)
        } catch {
            throw Self.invalid("寫不進去：\(error.localizedDescription)")
        }
    }

    private static func decision(_ entry: Any, for question: Catalog.Question, platforms: Set<Platform>) throws -> Decision {
        guard let entry = entry as? [String: Any], let value = entry["value"] else {
            throw invalid("\(question.key) 要有 value、reason、decided")
        }
        if let problem = question.problem(with: value, platforms: platforms) { throw invalid("\(question.key)：\(problem)") }
        guard let reason = entry["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("\(question.key) 缺少 reason")
        }
        guard let decided = entry["decided"] as? String, Day.isValid(decided) else {
            throw invalid("\(question.key) 的 decided 要是 YYYY-MM-DD 的日期")
        }
        return Decision(value: value, reason: reason, decided: decided)
    }

    private static func invalid(_ problem: String) -> CommandFailure {
        CommandFailure(.invalid, "\(name)：\(problem)。檔案沒有更動，請先修正。")
    }
}

enum Day {
    private static var calendar: Calendar { Calendar(identifier: .gregorian) }

    static func today() -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    static func isValid(_ text: String) -> Bool {
        guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return DateComponents(calendar: calendar, year: parts[0], month: parts[1], day: parts[2]).isValidDate
    }
}
