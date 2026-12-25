import Foundation

/// A tolerant JSON value: the API returns ids as strings in some places and numbers in others.
public enum JSON: Sendable, Equatable {
    case object([String: JSON]), array([JSON]), string(String), number(String), bool(Bool), null

    public init(data: Data) throws {
        self = JSON(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    init(any: Any) {
        switch any {
        case let v as [String: Any]: self = .object(v.mapValues(JSON.init(any:)))
        case let v as [Any]: self = .array(v.map(JSON.init(any:)))
        case let v as String: self = .string(v)
        case let v as NSNumber:
            self = CFGetTypeID(v) == CFBooleanGetTypeID() ? .bool(v.boolValue) : .number(v.stringValue)
        default: self = .null
        }
    }

    public subscript(key: String) -> JSON {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }

    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var double: Double? { string.flatMap(Double.init) }
    public var string: String? {
        switch self {
        case .string(let s), .number(let s): return s
        default: return nil
        }
    }
    /// A non-empty string, or nil.
    public var text: String? { string.flatMap { $0.isEmpty ? nil : $0 } }
}
