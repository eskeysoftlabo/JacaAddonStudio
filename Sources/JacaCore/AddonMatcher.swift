import Foundation

/// Finds the source folders of add-ons that are already on Bethesda.net.
public struct AddonMatcher: Sendable {
    public struct Match: Sendable, Equatable {
        public let contentID: String
        public let project: URL
        public let folder: URL
    }

    public static func normalized(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Whether a folder's manifest title or name is this title, ignoring case, spaces and punctuation.
    /// A remark in brackets at the end, "(Beta)", does not count. The author's name in front may be shortened: "PB's Clock" and "PBsClock" are "PinkB's Clock", "Votan's Clock" is not.
    public static func matches(_ folder: AddonFolder, title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces).replacing(/\s*[(（][^()（）]*[)）]$/, with: "")
        let whole = normalized(title)
        guard !whole.isEmpty else { return false }
        if [folder.manifest.title, folder.name].map(normalized).contains(whole) { return true }
        guard let (author, rest) = splitAuthor(title) else { return false }
        if let mine = splitAuthor(folder.manifest.title), mine.rest == rest, isShort(mine.author, of: author) { return true }
        let name = normalized(folder.name)
        return name.hasSuffix("s" + rest) && isShort(String(name.dropLast(rest.count + 1)), of: author)
    }

    /// "PB's Clock" -> ("pb", "clock")
    private static func splitAuthor(_ title: String) -> (author: String, rest: String)? {
        guard let mark = title.firstIndex(where: { "'’‘`".contains($0) }) else { return nil }
        let author = title[..<mark], after = title[title.index(after: mark)...]
        guard !author.contains(" "), after.lowercased().hasPrefix("s ") else { return nil }
        let result = (normalized(String(author)), normalized(String(after.dropFirst(2))))
        return result.0.isEmpty || result.1.isEmpty ? nil : result
    }

    /// Whether one name abbreviates the other: same first letter, and its letters appear in order.
    private static func isShort(_ a: String, of b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard let first = short.first, first == long.first else { return false }
        var rest = Substring(long)
        for letter in short {
            guard let i = rest.firstIndex(of: letter) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }

    /// Looks through the projects directly inside `parent`. `titles` maps content IDs to titles.
    /// An add-on that fits several folders equally well (say, a backup copy) is reported, not guessed.
    public static func find(in parent: URL, titles: [String: String]) -> (found: [Match], ambiguous: [String]) {
        let children = ((try? FileManager.default.contentsOfDirectory(
            at: parent.standardizedFileURL, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let projects = AddonFolder.candidates(in: parent).first == parent.standardizedFileURL ? [parent.standardizedFileURL] : children

        var likely: [String: [Match]] = [:], possible: [String: [Match]] = [:]
        for project in projects {
            let project = project.standardizedFileURL
            let folders = AddonFolder.candidates(in: project)
            for url in folders {
                guard let folder = try? AddonFolder(url: url) else { continue }
                let ids = titles.filter { matches(folder, title: $0.value) }.map(\.key)
                guard ids.count == 1 else { continue }
                let match = Match(contentID: ids[0], project: project, folder: url)
                if url.path == project.path || url.lastPathComponent == project.lastPathComponent { likely[ids[0], default: []].append(match) }
                else if folders.count == 1 { possible[ids[0], default: []].append(match) }
            }
        }
        var found: [Match] = [], ambiguous: [String] = []
        for id in titles.keys.sorted() {
            guard let options = likely[id] ?? possible[id] else { continue }
            if options.count == 1 { found.append(options[0]) } else { ambiguous.append(id) }
        }
        return (found, ambiguous)
    }
}
