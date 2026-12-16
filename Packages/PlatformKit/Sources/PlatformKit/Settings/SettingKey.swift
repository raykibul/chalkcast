import Foundation

/// How one setting is stored. `decode` returns nil for anything unusable, which makes the store use `defaultValue`.
struct SettingKey<Value: Equatable & Sendable>: Sendable {
    let name: String
    let defaultValue: Value
    let decode: @Sendable (Any) -> Value?
    /// Nil removes the stored value. Throws for a value that cannot be stored, such as an infinite coordinate.
    let encode: @Sendable (Value) throws -> Any?
    /// Brings a value into its allowed range, on reading as well as on writing.
    let sanitize: @Sendable (Value) -> Value
}

extension SettingKey {
    /// Bool, Int, Double and String, stored as they are.
    static func plain(
        _ name: String,
        _ defaultValue: Value,
        sanitize: @escaping @Sendable (Value) -> Value = { $0 }
    ) -> Self {
        Self(name: name, defaultValue: defaultValue, decode: { $0 as? Value }, encode: { $0 }, sanitize: sanitize)
    }

    /// Nil means "not set" and is stored as a missing value.
    static func optional<Wrapped>(
        _ name: String,
        sanitize: @escaping @Sendable (Value) -> Value = { $0 }
    ) -> Self where Value == Wrapped? {
        Self(name: name, defaultValue: nil, decode: { $0 as? Wrapped }, encode: { $0 }, sanitize: sanitize)
    }

    static func raw(_ name: String, _ defaultValue: Value) -> Self
    where Value: RawRepresentable, Value.RawValue: Sendable {
        Self(
            name: name,
            defaultValue: defaultValue,
            decode: { ($0 as? Value.RawValue).flatMap(Value.init(rawValue:)) },
            encode: { $0.rawValue },
            sanitize: { $0 }
        )
    }

    /// Structured values, stored as JSON data.
    static func json(
        _ name: String,
        _ defaultValue: Value,
        sanitize: @escaping @Sendable (Value) -> Value = { $0 }
    ) -> Self where Value: Codable {
        Self(
            name: name,
            defaultValue: defaultValue,
            decode: { ($0 as? Data).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } },
            encode: { try JSONEncoder().encode($0) },
            sanitize: sanitize
        )
    }
}
