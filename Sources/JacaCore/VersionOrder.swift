/// Compares version names by their numbers: "1.9" < "1.10", "1.2" = "1.2.0" = "v1.2 beta".
public enum VersionOrder {
    static func numbers(_ version: String) -> [Int]? {
        guard let match = version.firstMatch(of: /[0-9]+(?:\.[0-9]+)*/) else { return nil }
        let parts = match.output.split(separator: ".").map { Int($0) }
        return parts.contains(nil) ? nil : parts.compactMap { $0 }
    }

    /// False when either name has no number to go by: Bethesda.net accepts any text as a version.
    public static func isOlder(_ version: String, than other: String) -> Bool {
        guard var a = numbers(version), var b = numbers(other) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return a.lexicographicallyPrecedes(b)
    }
}

extension [ReleaseNote] {
    /// The version shown as the public one; the list is sorted newest first.
    public var latestPublished: ReleaseNote? { first(where: \.published) }
}
