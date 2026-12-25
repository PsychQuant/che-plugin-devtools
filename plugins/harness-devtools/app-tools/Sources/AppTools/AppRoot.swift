import Foundation

/// Finds the directory an app lives in.
enum AppRoot {
    private static let depth = 3

    static func isXcodeRoot(_ directory: URL) -> Bool {
        directory.appending(path: "project.yml").exists || !xcodeProjects(in: directory).isEmpty
    }

    static func isPackage(_ directory: URL) -> Bool { directory.appending(path: "Package.swift").exists }

    static func xcodeProjects(in directory: URL) -> [URL] {
        children(of: directory).filter { $0.pathExtension == "xcodeproj" }
    }

    /// The start itself, then its parents up to the repository, then three levels below it. A Swift
    /// package counts only when none of these places holds an Xcode project.
    static func search(from start: URL) -> [URL] {
        let start = start.standardizedFileURL
        for isRoot in [isXcodeRoot, isPackage] {
            if let root = upwards(from: start).first(where: isRoot) { return [root] }
            let below = search(below: start, depth: depth, isRoot: isRoot)
            if !below.isEmpty { return below }
        }
        return []
    }

    /// Outside a repository only the start is looked at.
    private static func upwards(from start: URL) -> [URL] {
        var directories = [start]
        while let last = directories.last, !last.appending(path: ".git").exists {
            guard last.filePath != "/" else { return [start] }
            directories.append(last.deletingLastPathComponent())
        }
        return directories
    }

    private static func search(below directory: URL, depth: Int, isRoot: (URL) -> Bool) -> [URL] {
        guard depth > 0 else { return [] }
        return subdirectories(of: directory, skipping: ["Packages"]).flatMap {
            isRoot($0) ? [$0] : search(below: $0, depth: depth - 1, isRoot: isRoot)
        }
    }

    /// Without hidden directories, links, bundles and build products.
    static func subdirectories(of directory: URL, skipping extra: Set<String> = []) -> [URL] {
        let skipped = extra.union(["build", "DerivedData", "node_modules"])
        return children(of: directory).filter {
            let name = $0.lastPathComponent
            return !name.hasPrefix(".") && !skipped.contains(name) && $0.pathExtension != "xcodeproj"
                && !$0.isSymbolicLink && $0.isDirectory
        }
    }

    /// Built from the names: the URLs FileManager lists can spell the directory another way (/private/var).
    static func children(of directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.filePath)) ?? []
        return names.sorted().map { directory.appending(path: $0) }
    }
}
