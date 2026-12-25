import Foundation
import Testing
@testable import JacaCore

/// A temporary directory with helpers to fill it.
final class Sandbox {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("jaca-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ path: String, _ text: String = "x") throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @discardableResult
    func git(_ args: String..., at path: String = "") async throws -> String {
        let out = try await Shell.run(Shell.find("git")!, args, cwd: url.appendingPathComponent(path))
        guard out.status == 0 else { throw GitError.failed(args.joined(separator: " "), out.stderr) }
        return out.trimmed
    }
}

let manifest = """
\u{FEFF}## Title: |cFF69B4PB's Sample|r 1.2.0
## Version: 1.2.0
## APIVersion: 101050
; comment
lang/$(language).lua
Main.lua
"""

@Suite struct AddonFolderTests {
    @Test func manifestIsParsed() {
        let m = AddonManifest(text: manifest)
        #expect(m.title == "PB's Sample")
        #expect(m.version == "1.2.0")
        #expect(m.files == ["lang/$(language).lua", "Main.lua"])
        #expect(AddonManifest(text: "## Title: Plain\r\n## Version: 2\r\nA.lua\r\n").files == ["A.lua"])
    }

    @Test func registeredAddonsFindTheirFolders() throws {
        let box = try Sandbox()
        try box.write("Sample/Sample.addon", manifest)                              // by title, manifest at the top
        try box.write("ClockRepo/PBsClock/PBsClock.addon", "## Title: Other\n")     // by folder name, nested
        try box.write("Twin/Twin.addon", "## Title: Twin\n")
        try box.write("Twin copy/Twin.addon", "## Title: Twin\n")                   // equally likely: not guessed
        try box.write("Real/Real.addon", "## Title: Real\n")
        try box.write("old/Real/Real.addon", "## Title: Real\n")                    // an archive never beats the project
        try box.write("old/Gone/Gone.addon", "## Title: Gone\n")
        try box.write("Notes/readme.txt")
        let titles = ["1": "PB's Sample", "2": "PB's Clock", "3": "Twin", "4": "Real", "5": "Gone", "6": "Missing"]
        let result = AddonMatcher.find(in: box.url, titles: titles)
        #expect(result.found.map(\.contentID) == ["1", "2", "4"])
        #expect(result.found.map { $0.folder.path.replacingOccurrences(of: box.url.path + "/", with: "") } == ["Sample", "ClockRepo/PBsClock", "Real"])
        #expect(result.ambiguous == ["3"])
        #expect(AddonMatcher.find(in: box.url.appendingPathComponent("Sample"), titles: titles).found.map(\.contentID) == ["1"])
    }

    @Test func shortenedAuthorNamesMatchButOtherAuthorsDoNot() throws {
        let box = try Sandbox()
        func folder(_ name: String, _ title: String) throws -> AddonFolder {
            try box.write("\(name)/\(name).addon", "## Title: \(title)\n## Version: 2.4.0\n")
            return try AddonFolder(url: box.url.appendingPathComponent(name))
        }
        #expect(try AddonMatcher.matches(folder("A", "PB’s Mini Map 2.4.0"), title: "PinkB's MiniMap"))
        #expect(try AddonMatcher.matches(folder("PBsWarTable", "Other"), title: "PinkB's WarTable"))
        #expect(try AddonMatcher.matches(folder("D", "PB's F-MEGA"), title: " PinkB's F-MEGA(Beta)"))
        #expect(try !AddonMatcher.matches(folder("B", "Votan's Minimap"), title: "PinkB's MiniMap"))
        #expect(try !AddonMatcher.matches(folder("C", "PB's Clock"), title: "PinkB's MiniMap"))
        #expect(try !AddonMatcher.matches(folder("Minimap", "Minimap"), title: "PinkB's MiniMap"))
    }

    @Test func escapedTitlesAreDecoded() {
        #expect("PinkB&#39;s Ping &amp; &quot;Bag&quot; &#x27;x&#x27;".htmlDecoded == "PinkB's Ping & \"Bag\" 'x'")
        #expect("&amp;#39; &unknown; A & B".htmlDecoded == "&#39; &unknown; A & B")
    }

    @Test func nestedProjectIsFoundAndHiddenFilesAreLeftOut() throws {
        let box = try Sandbox()
        try box.write("Sample/Sample.addon", manifest)
        try box.write("Sample/Main.lua")
        try box.write("Sample/.DS_Store")
        try box.write("Sample/old.zip")
        try box.write("Sample/lang/jp.lua")
        try box.write("README.md")
        let found = AddonFolder.candidates(in: box.url)
        #expect(found.map(\.lastPathComponent) == ["Sample"])
        let folder = try AddonFolder(url: found[0])
        #expect(Set(folder.files.map(\.path)) == ["lang/jp.lua", "Main.lua", "Sample.addon"])
        #expect(folder.issues(excluding: []).isEmpty)
    }

    @Test func rootProjectSuggestsLeavingOutDevelopmentFiles() throws {
        let box = try Sandbox()
        for f in ["Main.lua", "README.md", "test/run.lua", "assets/a.dds", ".git/config", "tools/used.lua"] { try box.write(f) }
        try box.write("X.addon", manifest + "\ntools/used.lua")
        let folder = try AddonFolder(url: box.url)
        #expect(folder.suggestedExclusions() == ["README.md", "test"])
        #expect(!folder.files.contains { $0.path.hasPrefix(".git") })
    }

    @Test func officialRulesBlock() throws {
        let box = try Sandbox()
        try box.write("S/S.addon", manifest)
        try box.write("S/Second.addon", manifest)
        try box.write("S/empty.lua", "")
        try box.write("S/manifest.json")
        try box.write("S/bad name.lua")
        let issues = try AddonFolder(url: box.url.appendingPathComponent("S")).issues(excluding: [])
        #expect(issues.filter(\.blocking).count == 3)
        #expect(issues.contains { !$0.blocking && $0.message.contains("bad name.lua") })
        #expect(issues.contains { !$0.blocking && $0.message.contains("Main.lua") })
    }

    @Test func zipKeepsTheFolderName() async throws {
        let box = try Sandbox()
        try box.write("Sample/Sample.addon", manifest)
        try box.write("Sample/Main.lua")
        try box.write("Sample/test/a.lua")
        let folder = try AddonFolder(url: box.url.appendingPathComponent("Sample"))
        let zip = box.url.appendingPathComponent("o.zip")
        try await folder.zip(files: folder.included(excluding: ["test"]), to: zip)
        let list = try await Shell.run("/usr/bin/zipinfo", ["-1", zip.path])
        #expect(Set(list.text.split(separator: "\n")) == ["Sample/Main.lua", "Sample/Sample.addon"])
    }
}
