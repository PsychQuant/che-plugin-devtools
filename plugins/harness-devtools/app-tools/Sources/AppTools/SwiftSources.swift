import Foundation

enum SwiftSources {
    /// Paths, relative to the app root, of the Swift files whose code holds one of the texts.
    /// Other apps below the root are not read.
    static func files(in root: URL, containing texts: [String]) throws -> [String] {
        try files(below: root).filter { url in
            let source: String
            do { source = String(decoding: try Data(contentsOf: url), as: UTF8.self) } catch {
                throw CommandFailure(.invalid, "讀不到 \(url.filePath)：\(error.localizedDescription)")
            }
            let code = codeOnly(source).filter { !$0.isWhitespace }
            return texts.contains { code.contains($0) }
        }
        .map { String($0.filePath.dropFirst(root.filePath.count + 1)) }
    }

    private static func files(below directory: URL) -> [URL] {
        let here = AppRoot.children(of: directory).filter { $0.pathExtension == "swift" && !$0.isDirectory }
        return here + AppRoot.subdirectories(of: directory).filter { !AppRoot.isXcodeRoot($0) }.flatMap(files(below:))
    }

    /// The source without comments and without the contents of string literals.
    static func codeOnly(_ source: String) -> String {
        var code = ""
        var rest = Substring(source)
        while let character = rest.first {
            if rest.hasPrefix("//") {
                rest = rest.drop { !$0.isNewline }
            } else if rest.hasPrefix("/*") {
                skipBlockComment(&rest)
                code.append(" ")
            } else if let quote = openingQuote(of: rest) {
                skipString(&rest, quote: quote)
                code += "\"\""
            } else {
                code.append(character)
                rest.removeFirst()
            }
        }
        return code
    }

    /// Block comments nest.
    private static func skipBlockComment(_ rest: inout Substring) {
        var depth = 0
        repeat {
            if rest.hasPrefix("/*") {
                depth += 1
                rest = rest.dropFirst(2)
            } else if rest.hasPrefix("*/") {
                depth -= 1
                rest = rest.dropFirst(2)
            } else {
                rest = rest.dropFirst()
            }
        } while depth > 0 && !rest.isEmpty
    }

    private struct Quote {
        let hashes: String
        let marks: String
        var isMultiline: Bool { marks.count == 3 }
    }

    private static func openingQuote(of rest: Substring) -> Quote? {
        let hashes = String(rest.prefix { $0 == "#" })
        let after = rest.dropFirst(hashes.count)
        if after.hasPrefix("\"\"\"") { return Quote(hashes: hashes, marks: "\"\"\"") }
        return after.hasPrefix("\"") ? Quote(hashes: hashes, marks: "\"") : nil
    }

    private static func skipString(_ rest: inout Substring, quote: Quote) {
        rest = rest.dropFirst(quote.hashes.count + quote.marks.count)
        let end = quote.marks + quote.hashes
        let escape = "\\" + quote.hashes
        while let character = rest.first {
            if rest.hasPrefix(end) {
                rest = rest.dropFirst(end.count)
                return
            }
            if character.isNewline, !quote.isMultiline { return }
            rest = rest.dropFirst(rest.hasPrefix(escape) ? escape.count + 1 : 1)
        }
    }
}
