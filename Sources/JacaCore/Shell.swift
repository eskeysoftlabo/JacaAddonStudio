import Foundation

public enum Shell {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: String
        public var text: String { String(decoding: stdout, as: UTF8.self) }
        public var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// GUI apps get a minimal PATH, so Homebrew's tools are looked up explicitly.
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    public static func find(_ tool: String) -> String? {
        searchPaths.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func run(_ executable: String, _ arguments: [String], cwd: URL? = nil,
                           input: Data? = nil, environment: [String: String] = [:]) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try runBlocking(executable, arguments, cwd: cwd, input: input, environment: environment)
                })
            }
        }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    private static func runBlocking(_ executable: String, _ arguments: [String], cwd: URL?,
                                    input: Data?, environment: [String: String]) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPaths.joined(separator: ":")
        env.merge(environment) { $1 }
        process.environment = env

        // Input goes through a file, not a pipe: a child that exits early must not raise SIGPIPE here.
        var inputFile: URL?
        defer { if let inputFile { try? FileManager.default.removeItem(at: inputFile) } }
        if let input {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("jaca-\(UUID().uuidString)")
            try input.write(to: file)
            inputFile = file
            process.standardInput = try FileHandle(forReadingFrom: file)
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let errBox = Box()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: outData,
                      stderr: String(decoding: errBox.data, as: UTF8.self))
    }
}
