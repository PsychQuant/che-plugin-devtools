import Foundation

/// The questions every app has to answer. The catalog file is the only place they are defined.
struct Catalog {
    struct Question: Decodable {
        enum Kind: String, Decodable { case boolean, list }

        let key: String
        let platforms: Set<Platform>
        let type: Kind
        let question: String
        let guidance: String
        let choices: [Choice]?
        /// Directory below the app templates that provides the feature.
        let template: String?
        /// Source text that shows the feature is present.
        let codeEvidence: [String]?

        enum CodingKeys: String, CodingKey {
            case key, platforms, type, question, guidance, choices, template
            case codeEvidence = "code_evidence"
        }

        func applies(to platforms: Set<Platform>) -> Bool { !self.platforms.isDisjoint(with: platforms) }

        func choices(for platforms: Set<Platform>) -> [Choice] {
            (choices ?? []).filter { !$0.platforms.isDisjoint(with: platforms) }
        }

        /// Why the value is not an answer to this question, or nil when it is.
        func problem(with value: Any, platforms: Set<Platform>) -> String? {
            switch type {
            case .boolean:
                return JSON.bool(value) == nil ? "value 必須是 true 或 false" : nil
            case .list:
                guard let items = value as? [Any], let names = items as? [String] else { return "value 必須是文字的陣列" }
                let allowed = choices(for: platforms).map(\.value)
                if let unknown = names.first(where: { !allowed.contains($0) }) {
                    return "「\(unknown)」不適用；這個 App 的平台可用的是 \(allowed.joined(separator: "、"))"
                }
                return Set(names).count == names.count ? nil : "value 有重複的項目"
            }
        }
    }

    struct Choice: Decodable {
        let value: String
        let label: String
        let platforms: Set<Platform>
    }

    let questions: [Question]

    init(contentsOf url: URL) throws {
        struct File: Decodable { let questions: [Question] }
        do {
            questions = try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).questions
        } catch {
            throw CommandFailure(.usage, "讀不到題目目錄 \(url.filePath)：\(error)")
        }
        guard !questions.isEmpty else { throw CommandFailure(.usage, "題目目錄沒有題目：\(url.filePath)") }
        guard Set(questions.map(\.key)).count == questions.count else {
            throw CommandFailure(.usage, "題目目錄有重複的 key：\(url.filePath)")
        }
        for question in questions {
            guard !question.platforms.isEmpty, (question.type == .list) == (question.choices?.isEmpty == false) else {
                throw CommandFailure(.usage, "題目 \(question.key) 要有平台；list 要有 choices，boolean 不能有。")
            }
        }
    }

    func question(_ key: String) -> Question? { questions.first { $0.key == key } }
}

enum JSON {
    /// `true` and `1` are both NSNumber; only a real JSON boolean counts.
    static func bool(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func text(_ object: Any) throws -> String {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: options), as: UTF8.self) + "\n"
    }
}
